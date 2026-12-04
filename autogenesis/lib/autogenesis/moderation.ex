defmodule Autogenesis.Moderation do
  @moduledoc """
  User-generated-content moderation. Reports for in-app audio clips (which
  can't be text-scanned), the backstop for allowing voice messages on any app,
  and — since the chat's delete + report — reported event-chat messages and
  direct messages (see the MESSAGES section). A report flags the content for
  human review — `status` starts "pending"; platform review is a separate
  (admin) concern with no surface yet. An event's HOSTS moderate their own
  chat from the desk, through `host_status`, which never moves `status`.
  """

  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.Moderation.ContentReport
  require Logger

  @doc """
  Record a report. Best-effort — never raises into the channel caller (a failed
  insert must not crash someone's app session).
  """
  def report(build_id, reporter_id, kind, target_url) do
    %ContentReport{}
    |> ContentReport.changeset(%{
      build_id: coerce_int(build_id),
      reporter_id: coerce_int(reporter_id),
      kind: kind,
      target_url: target_url,
      status: "pending"
    })
    |> Repo.insert()
    |> case do
      {:ok, r} ->
        __MODULE__.ReportMail.notify(r)
        {:ok, r}

      {:error, cs} ->
        Logger.warning("content_report insert failed: #{inspect(cs.errors)}")
        :error
    end
  rescue
    e ->
      Logger.warning("content_report crashed: #{inspect(e)}")
      :error
  end

  # ==========================================================================
  # MESSAGES — the event chat and direct messages
  # ==========================================================================
  #
  # A report of a message does THREE things, and the row is all three:
  #
  #   1. it is the platform's evidence (`status` "pending", with `excerpt`
  #      holding the words as they read, so a later delete loses nothing);
  #   2. it is the reporter's HIDE — the chat's list leaves out every message
  #      the viewer has a report row for (`reported_ids_query/2`), so there is
  #      no second table of per-person hides to drift from the reports;
  #   3. for an event chat, it is the HOSTS' queue — `host_status` nil is an
  #      open row on their desk (`open_for_hosts/1`), unless the message was a
  #      host's own (or Mimi's), which goes to the platform only.
  #
  # There is no admin review surface (owner decision). The queue is this
  # table: `where status = 'pending' and message_id is not null`.

  @chat_kind "chat_message"
  @dm_kind "direct_message"

  # Closed, like every vocabulary a client picks from. nil (no reason given)
  # is allowed; anything else is refused rather than stored.
  # UX-AUDIT-6 M2: `in_it` – "I'm in it", the reason a photo's subject asks.
  @reasons ~w(spam harassment inappropriate other in_it)

  def chat_kind, do: @chat_kind
  def dm_kind, do: @dm_kind
  def reasons, do: @reasons

  @doc """
  The ids of the messages of `kind` this viewer has reported, as a query for
  a `not in subquery(...)`, or nil when there is no viewer to hide for.

  `not is_nil(r.message_id)` is load-bearing: SQL's NOT IN over a set that
  contains a NULL is never true, so without it one old audio-clip report by
  this person would empty their whole chat.
  """
  def reported_ids_query(kind, {:account, uid}) when is_integer(uid) do
    from(r in ContentReport,
      where: r.kind == ^kind and r.reporter_id == ^uid and not is_nil(r.message_id),
      select: r.message_id
    )
  end

  def reported_ids_query(kind, {:participant, token}) when is_binary(token) and token != "" do
    from(r in ContentReport,
      where: r.kind == ^kind and r.reporter_token == ^token and not is_nil(r.message_id),
      select: r.message_id
    )
  end

  def reported_ids_query(_kind, _viewer), do: nil

  @doc """
  Report a message in an event's chat.

  `reporter` is `{:account, user_id}` or `{:participant, token}`. Options:
  `:reason` (one of `reasons/0`, or nil) and `:host_authored` (the channel
  decides — true for the owner's, a co-host's or Mimi's own words, which then
  reach the platform queue and never the hosts' desk).

  Returns `{:ok, report, :new}`, `{:ok, report, :existing}` when this person
  already reported it (idempotent — no second row, no second push), or
  `{:error, :own_message | :invalid_reason | :failed}`.
  """
  def report_message(build_id, %Autogenesis.BuildMessages.Message{} = message, reporter, opts \\ []) do
    host_authored = Keyword.get(opts, :host_authored, false) == true
    sender_key = Autogenesis.BuildMessages.Message.sender_key(message)

    attrs = %{
      build_id: build_id,
      kind: @chat_kind,
      target_url: "build_message:#{message.id}",
      message_id: message.id,
      excerpt: message.body,
      reported_key: sender_key,
      host_status: if(host_authored, do: "platform_only", else: nil)
    }

    record_message_report(attrs, reporter, sender_key, Keyword.get(opts, :reason))
  end

  @doc """
  Report a direct message. Platform queue only — a DM has no hosts. The
  reporter must be the RECIPIENT: a sender reporting their own words, or a
  stranger reporting a thread they are not in, is refused as not found.
  """
  def report_direct_message(%Autogenesis.Messaging.DirectMessage{} = dm, reporter_id, reason)
      when is_integer(reporter_id) do
    if dm.recipient_id == reporter_id and is_nil(dm.deleted_at) do
      attrs = %{
        build_id: nil,
        kind: @dm_kind,
        target_url: "direct_message:#{dm.id}",
        message_id: dm.id,
        excerpt: dm.body,
        reported_key: to_string(dm.sender_id),
        host_status: "platform_only"
      }

      record_message_report(attrs, {:account, reporter_id}, to_string(dm.sender_id), reason)
    else
      {:error, :not_found}
    end
  end

  def report_direct_message(_, _, _), do: {:error, :not_found}

  defp record_message_report(attrs, reporter, sender_key, reason) do
    with {:ok, reason} <- normalize_reason(reason),
         {:ok, reporter_attrs, reporter_key} <- reporter_attrs(reporter),
         false <- reporter_key == sender_key do
      case existing_report(attrs.kind, attrs.message_id, reporter_attrs) do
        %ContentReport{} = r ->
          {:ok, r, :existing}

        nil ->
          insert_message_report(Map.merge(attrs, Map.merge(reporter_attrs, %{reason: reason, status: "pending"})))
      end
    else
      true -> {:error, :own_message}
      {:error, _} = e -> e
    end
  end

  defp insert_message_report(attrs) do
    %ContentReport{}
    |> ContentReport.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, r} ->
        # No admin surface exists, so the log line IS how a report is noticed
        # until one does. Never the reporter's identity in it beyond the kind
        # of reporter; the row has the rest for whoever reviews it.
        Logger.warning(
          "content_report #{r.id}: #{r.kind} #{r.message_id} on build #{inspect(r.build_id)} " <>
            "reason=#{r.reason || "none"} reporter=#{if(r.reporter_id, do: "account", else: "guest")} " <>
            "hosts_desk=#{is_nil(r.host_status)} status=pending"
        )

        # Emailed to the platform's reviewer (Moderation.ReportMail) — the
        # queue's only reader until a review surface exists. New rows only: a
        # repeat report by the same person is the same report.
        __MODULE__.ReportMail.notify(r)

        {:ok, r, :new}

      {:error, %Ecto.Changeset{} = cs} ->
        # Lost a race with the same person's other device: the unique index
        # held, and the row that won is the answer.
        case existing_report(attrs.kind, attrs.message_id, Map.take(attrs, [:reporter_id, :reporter_token])) do
          %ContentReport{} = r ->
            {:ok, r, :existing}

          nil ->
            Logger.warning("content_report insert failed: #{inspect(cs.errors)}")
            {:error, :failed}
        end
    end
  end

  defp normalize_reason(nil), do: {:ok, nil}
  defp normalize_reason(""), do: {:ok, nil}
  defp normalize_reason(r) when r in @reasons, do: {:ok, r}
  defp normalize_reason(_), do: {:error, :invalid_reason}

  defp reporter_attrs({:account, uid}) when is_integer(uid),
    do: {:ok, %{reporter_id: uid, reporter_token: nil}, Integer.to_string(uid)}

  defp reporter_attrs({:participant, token}) when is_binary(token) and token != "",
    do: {:ok, %{reporter_id: nil, reporter_token: token}, token}

  defp reporter_attrs(_), do: {:error, :forbidden}

  defp existing_report(kind, message_id, %{reporter_id: uid}) when is_integer(uid) do
    Repo.one(
      from(r in ContentReport,
        where: r.kind == ^kind and r.message_id == ^message_id and r.reporter_id == ^uid,
        limit: 1
      )
    )
  end

  defp existing_report(kind, message_id, %{reporter_token: token}) when is_binary(token) do
    Repo.one(
      from(r in ContentReport,
        where: r.kind == ^kind and r.message_id == ^message_id and r.reporter_token == ^token,
        limit: 1
      )
    )
  end

  defp existing_report(_, _, _), do: nil

  @doc """
  THE HOSTS' QUEUE for one event: every reported chat message a host has not
  decided on, whose message is still up, one entry per MESSAGE (three people
  reporting one line is one row saying three).

  What a host sees is the message and why — never who reported it. Newest
  report first. [] on any failure: a desk that cannot read this still has
  every other row.
  """
  def open_for_hosts(build_id) when is_integer(build_id) do
    rows =
      Repo.all(
        from(r in ContentReport,
          join: m in Autogenesis.BuildMessages.Message,
          on: m.id == r.message_id,
          where:
            r.kind == ^@chat_kind and r.build_id == ^build_id and is_nil(r.host_status) and
              m.build_id == ^build_id and is_nil(m.deleted_at),
          order_by: [desc: r.id],
          select: {r, m}
        )
      )

    users =
      rows
      |> Enum.map(fn {_r, m} -> m end)
      |> Enum.uniq_by(& &1.id)
      |> Autogenesis.BuildMessages.with_senders()
      |> Map.new(&{&1.id, &1})

    # SCREENING: Mimi's read of each reported message, when she checks this
    # event (one query for the whole queue).
    reads = Autogenesis.Screening.report_reads(build_id, Map.keys(users))

    rows
    |> Enum.group_by(fn {r, _m} -> r.message_id end)
    |> Enum.map(fn {message_id, group} ->
      {newest, _} = hd(group)
      {oldest, _} = List.last(group)
      message = Map.fetch!(users, message_id)

      %{
        message_id: message_id,
        sender_key: Autogenesis.BuildMessages.Message.sender_key(message),
        from: sender_name(message),
        # THE WORDS THAT WERE REPORTED. A sender may edit after a report, and a
        # host deciding on it must read what the reporter read – the first
        # report's excerpt – not the correction.
        body: if(message.edited_at && oldest.excerpt, do: oldest.excerpt, else: message.body),
        edited: not is_nil(message.edited_at),
        reasons: group |> Enum.map(fn {r, _} -> r.reason end) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        count: length(group),
        reported_at: newest.inserted_at,
        latest_report_id: newest.id,
        mimi: Map.get(reads, message_id)
      }
    end)
    |> Enum.sort_by(& &1.latest_report_id, :desc)
  rescue
    e ->
      Logger.warning("Moderation.open_for_hosts failed for build #{build_id}: #{Exception.message(e)}")
      []
  end

  def open_for_hosts(_), do: []

  @doc """
  A host decided about a reported message: "removed" or "kept". Marks every
  open report of it for the hosts' desk; the platform `status` is NOT touched
  — the platform queue stays pending whatever the host decided.
  Returns `{:ok, count}` | `{:error, :invalid}`.
  """
  def resolve_for_hosts(build_id, message_id, decision)
      when is_integer(build_id) and is_integer(message_id) and decision in ["kept", "removed"] do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {n, _} =
      Repo.update_all(
        from(r in ContentReport,
          where:
            r.kind == ^@chat_kind and r.build_id == ^build_id and r.message_id == ^message_id and
              is_nil(r.host_status)
        ),
        set: [host_status: decision, updated_at: now]
      )

    if n > 0, do: Logger.info("content_report: hosts #{decision} message #{message_id} on build #{build_id} (#{n} report(s))")
    {:ok, n}
  end

  def resolve_for_hosts(_, _, _), do: {:error, :invalid}

  # ==========================================================================
  # THINGS ON THE EVENT – a photo, a guestbook entry, a review (UX-AUDIT-6 M2)
  # ==========================================================================
  #
  # A photo had no Report at all: the person who added it could take it back
  # and a host could take anything down, and the person IN it – who cares most
  # – had no button. Guestbook entries and reviews could be reported, but the
  # report only went to the platform's inbox, never to the hosts who decide
  # what stays on their own event. Now all three are a HOSTS' queue exactly
  # like the chat's (`open_items_for_hosts/1`, the review screen), for any
  # reason (owner, Sep 19 2026: "for whatever reason"), and the platform copy
  # still goes out.
  #
  # The row is the report, the hosts' queue and – for a photo – the reporter's
  # hide, as a chat report is. `target_url` names the thing:
  #
  #     "photo:<ref>"
  #     "entry:<guestbook|review>:<surface>:<collection>:<id>"
  #
  # `excerpt` is what the reporter saw (the picture's URL, the entry's words),
  # `reported_key` who added it.

  @item_kinds ~w(photo guestbook review)

  def item_kinds, do: @item_kinds

  @doc """
  Report one thing on the event. `item`: `%{kind, ref, excerpt, author_key,
  surface, collection}` (the last two for an entry). `reporter` as for a
  message. `opts`: `:reason` (`reasons/0` or nil), `:host_authored` (a host's
  own photo or words reach the platform only, like a host's chat message).

  Idempotent per reporter. Returns `{:ok, report, :new | :existing}` or
  `{:error, :own | :invalid_reason | :forbidden | :failed}`.
  """
  def report_item(build_id, item, reporter, opts \\ [])

  def report_item(build_id, %{kind: kind, ref: ref} = item, reporter, opts)
      when kind in @item_kinds and is_binary(ref) and ref != "" do
    with {:ok, reason} <- normalize_reason(Keyword.get(opts, :reason)),
         {:ok, reporter_attrs, reporter_key} <- reporter_attrs(reporter),
         false <- reporter_key == to_string(item[:author_key] || "") do
      target = item_target(item)

      case existing_item_report(build_id, target, reporter_attrs) do
        %ContentReport{} = r ->
          {:ok, r, :existing}

        nil ->
          attrs =
            Map.merge(reporter_attrs, %{
              build_id: build_id,
              kind: "item_" <> kind,
              target_url: target,
              excerpt: item[:excerpt],
              reported_key: item[:author_key] && to_string(item[:author_key]),
              reason: reason,
              status: "pending",
              host_status: if(Keyword.get(opts, :host_authored) == true, do: "platform_only")
            })

          case %ContentReport{} |> ContentReport.changeset(attrs) |> Repo.insert() do
            {:ok, r} ->
              __MODULE__.ReportMail.notify(r)
              {:ok, r, :new}

            {:error, cs} ->
              Logger.warning("item report insert failed: #{inspect(cs.errors)}")
              {:error, :failed}
          end
      end
    else
      true -> {:error, :own}
      {:error, _} = e -> e
    end
  rescue
    e ->
      Logger.warning("Moderation.report_item crashed: #{inspect(e)}")
      {:error, :failed}
  end

  def report_item(_, _, _, _), do: {:error, :failed}

  @doc "The `target_url` an item's reports are keyed by."
  def item_target(%{kind: "photo", ref: ref}), do: "photo:" <> ref

  def item_target(%{kind: kind, ref: ref} = item),
    do: Enum.join(["entry", kind, item[:surface] || "internal", item[:collection] || kind, ref], ":")

  @doc "Read a `target_url` back: `%{kind, ref, surface, collection}` or nil."
  def parse_target("photo:" <> ref), do: %{kind: "photo", ref: ref}

  def parse_target("entry:" <> rest) do
    case String.split(rest, ":", parts: 4) do
      [kind, surface, collection, ref] when kind in @item_kinds -> %{kind: kind, ref: ref, surface: surface, collection: collection}
      _ -> nil
    end
  end

  def parse_target(_), do: nil

  defp existing_item_report(build_id, target, %{reporter_id: uid}) when is_integer(uid),
    do: Repo.one(from(r in ContentReport, where: r.build_id == ^build_id and r.target_url == ^target and r.reporter_id == ^uid, limit: 1))

  defp existing_item_report(build_id, target, %{reporter_token: token}) when is_binary(token),
    do: Repo.one(from(r in ContentReport, where: r.build_id == ^build_id and r.target_url == ^target and r.reporter_token == ^token, limit: 1))

  defp existing_item_report(_, _, _), do: nil

  @doc """
  The photos this viewer reported on this event – their hide, the moment they
  ask (the chat report's rule). `viewer` is `{:account, id}` or
  `{:participant, token}`; a set of refs.
  """
  def reported_photo_refs(build_id, viewer) when is_integer(build_id) do
    q =
      case viewer do
        {:account, uid} when is_integer(uid) -> from(r in ContentReport, where: r.reporter_id == ^uid)
        {:participant, t} when is_binary(t) and t != "" -> from(r in ContentReport, where: r.reporter_token == ^t)
        _ -> nil
      end

    if q do
      q
      |> where([r], r.build_id == ^build_id and r.kind == "item_photo")
      |> select([r], r.target_url)
      |> Repo.all()
      |> MapSet.new(fn "photo:" <> ref -> ref end)
    else
      MapSet.new()
    end
  rescue
    _ -> MapSet.new()
  end

  def reported_photo_refs(_, _), do: MapSet.new()

  @doc """
  Photos somebody reported that no host has decided on – kept out of the
  public memory until a host does (a stranger never sees a picture somebody in
  it asked about).
  """
  def open_photo_refs(build_id) when is_integer(build_id) do
    from(r in ContentReport,
      where: r.build_id == ^build_id and r.kind == "item_photo" and is_nil(r.host_status),
      select: r.target_url
    )
    |> Repo.all()
    |> MapSet.new(fn "photo:" <> ref -> ref end)
  rescue
    _ -> MapSet.new()
  end

  def open_photo_refs(_), do: MapSet.new()

  @doc """
  THE HOSTS' QUEUE of things on the event – one entry per THING, newest
  report first, never who reported it: `%{kind, ref, target, excerpt,
  author_key, reasons, count, latest_report_id, surface, collection}`. A thing
  that has since gone (its author took it back, a host took it down) is not a
  question any more and is closed here.
  """
  def open_items_for_hosts(build_id) when is_integer(build_id) do
    from(r in ContentReport,
      where: r.build_id == ^build_id and r.kind in ["item_photo", "item_guestbook", "item_review"] and is_nil(r.host_status),
      order_by: [desc: r.id]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.target_url)
    |> Enum.flat_map(fn {target, group} ->
      newest = hd(group)

      case parse_target(target) do
        nil ->
          []

        parsed ->
          [
            Map.merge(parsed, %{
              target: target,
              excerpt: newest.excerpt,
              author_key: newest.reported_key,
              reasons: group |> Enum.map(& &1.reason) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
              count: length(group),
              latest_report_id: newest.id
            })
          ]
      end
    end)
    |> Enum.filter(&item_live?(build_id, &1))
    |> Enum.sort_by(& &1.latest_report_id, :desc)
  rescue
    e ->
      Logger.warning("Moderation.open_items_for_hosts failed for build #{build_id}: #{Exception.message(e)}")
      []
  end

  def open_items_for_hosts(_), do: []

  defp item_live?(build_id, %{kind: "photo", ref: ref}) do
    Autogenesis.Memories.items(build_id) |> Enum.any?(&(to_string(Map.get(&1, "id")) == ref))
  rescue
    _ -> true
  end

  defp item_live?(build_id, %{collection: coll, surface: surface, ref: ref}) do
    Autogenesis.Collections.fetch_by_ids(build_id, coll, [ref], surface) != []
  rescue
    _ -> true
  end

  @doc """
  A host (or Mimi, on "Handle it") decided about a reported thing: "removed" or
  "kept". Closes every open report of it for the hosts; the platform `status`
  is untouched, as for a message. Taking it down is the CALLER's act – this
  only records the decision. `{:ok, count}`.
  """
  def resolve_item(build_id, target, decision)
      when is_integer(build_id) and is_binary(target) and decision in ["kept", "removed"] do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {n, _} =
      Repo.update_all(
        from(r in ContentReport, where: r.build_id == ^build_id and r.target_url == ^target and is_nil(r.host_status)),
        set: [host_status: decision, updated_at: now]
      )

    {:ok, n}
  end

  def resolve_item(_, _, _), do: {:error, :invalid}

  defp sender_name(%{user: %Autogenesis.Accounts.User{} = u}), do: Autogenesis.Accounts.User.signature_name(u)
  defp sender_name(%{actor_name: n}) when is_binary(n) and n != "", do: n
  defp sender_name(_), do: "Someone"

  defp coerce_int(v) when is_integer(v), do: v

  defp coerce_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp coerce_int(_), do: nil
end
