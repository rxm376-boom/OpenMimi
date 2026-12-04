defmodule Autogenesis.Accounts.Removal do
  @moduledoc """
  WHAT HAPPENS TO EVERYONE ELSE WHEN SOMEBODY DELETES THEIR ACCOUNT (Sep 2026).

  `Accounts.delete_user_account/1` used to delete the user row and let the
  foreign keys decide. `builds.owner_id` cascades, so a host who left took
  every event they had ever made with them — every other guest's photographs,
  answers, guestbook lines and check-ins — and nobody was told. Meanwhile the
  things the leaving person added to OTHER people's events stayed behind as
  rows pointing at a person who no longer exists: a broken picture in the
  album, a name that still counted as "going".

  Both halves are the wrong way round. This module is the right way round,
  and it runs INSIDE the deletion's transaction, before the user row goes:

  ## 1. Events they host (`settle_owned/2`)

  Per owned event, in order:

    * a CO-HOST takes it over (the earliest made);
    * else the EARLIEST-JOINED MEMBER does (a collaborator row — never a link
      visitor, when the membership `source` column exists to say so);
    * else, when other people took part anyway (link guests, people who were
      there and have since left, answers, photos, chat), it is KEPT AS A
      MEMORY: owned by the platform's steward account (`Accounts.steward!/0`),
      answers and chat closed, and — if it had not happened yet — called off,
      because nobody is hosting it. The page, the album and the attendance
      record all stay where they were. A steward row rather than a nullable
      `owner_id` because ~250 reads across the server assume an event has an
      owner; the steward cannot sign in, cannot be found, and is never mailed;
    * else nobody but them was ever on it, and it is deleted with the account.

  The new host is told through `HostNotify` after the commit.

  ## 2. What they added everywhere (`remove_contributions/2`)

  One rule: WHAT YOU ADDED AS A GUEST LEAVES WITH YOU, WHAT YOU BUILT AS THE
  HOST STAYS WITH THE EVENT YOU HANDED ON.

    * every collection row they created on an event they did not own —
      photographs, guestbook lines, claims, answers to a page's forms;
    * on an event they owned and handed on, only their MEDIA (the rows in the
      event's memories source); the page's own content is the event's;
    * the likes and approval rows on those pictures, and a pinned cover that
      pointed at one;
    * their answers, likes, mutes and check-ins, keyed by member key — which
      is why a person who left no longer counts as going;
    * participant rows folded into their account.

  Files are not deleted here: S3 and Stream are not transactional. The caller
  enqueues `Workers.AccountCleanup` after the commit with the video ids read
  by `video_uids/1` BEFORE the user row goes (the FK nilifies them).

  `preview/1` runs the same decisions without writing, for the warning.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.{Accounts, Memberships, Repo}
  alias Autogenesis.Sandbox.Build

  # ── the plan ─────────────────────────────────────────────────────────────

  @doc """
  What would happen to each event this person hosts: a list of
  `{build, outcome}` where outcome is `{:transfer, user_id, :cohost | :member}`,
  `:memory` or `:delete`. Reads only.
  """
  def plan(user_id) when is_integer(user_id) do
    from(b in Build, where: b.owner_id == ^user_id, order_by: [asc: b.id])
    |> Repo.all()
    |> Enum.map(fn build -> {build, outcome(build, user_id)} end)
  end

  defp outcome(build, owner_id) do
    case successor(build.id, owner_id) do
      {uid, true} -> {:transfer, uid, :cohost}
      {uid, _} -> {:transfer, uid, :member}
      nil -> if others?(build.id, owner_id), do: :memory, else: :delete
    end
  end

  @doc """
  Who takes the event over: a co-host first, then whoever joined earliest —
  preferring members who joined as members over people who arrived by link,
  when the collaborators table records that. `{user_id, cohost?}` or nil.
  """
  def successor(build_id, owner_id) do
    steward = Accounts.steward_email()

    base =
      from(c in "collaborators",
        join: u in "users",
        on: u.id == c.user_id,
        where: c.build_id == ^build_id and c.user_id != ^owner_id and u.email != ^steward,
        select: {c.user_id, c.cohost},
        limit: 1
      )

    base = order_by(base, [c], desc: c.cohost)

    base =
      if collaborator_source?(),
        do: order_by(base, [c], asc: fragment("CASE WHEN ? = 'link' THEN 1 ELSE 0 END", field(c, :source))),
        else: base

    base
    |> order_by([c], asc: c.inserted_at, asc: c.id)
    |> Repo.one()
  end

  # The membership pass adds `collaborators.source` (how somebody joined). Asked
  # of the catalog rather than assumed, so this reads correctly on either side
  # of that migration.
  defp collaborator_source? do
    Repo.exists?(
      from(c in "columns",
        prefix: "information_schema",
        where: c.table_name == "collaborators" and c.column_name == "source"
      )
    )
  rescue
    _ -> false
  end

  @doc "Did anybody but the owner take part in this event?"
  def others?(build_id, owner_id) do
    key = to_string(owner_id)

    Repo.exists?(from(c in "collaborators", where: c.build_id == ^build_id and c.user_id != ^owner_id)) or
      Repo.exists?(from(a in "attendances", where: a.build_id == ^build_id and a.user_id != ^owner_id)) or
      Repo.exists?(from(p in "participants", where: p.build_id == ^build_id and is_nil(p.absorbed_at))) or
      Repo.exists?(from(r in "rsvps", where: r.build_id == ^build_id and r.member_key != ^key)) or
      Repo.exists?(
        from(r in "collection_records",
          where: r.build_id == ^build_id and not is_nil(r.created_by) and r.created_by != ^owner_id
        )
      ) or
      Repo.exists?(
        from(m in "build_messages",
          where:
            m.build_id == ^build_id and
              (not is_nil(m.actor_token) or (not is_nil(m.user_id) and m.user_id != ^owner_id))
        )
      )
  end

  # ── 1. events they host ──────────────────────────────────────────────────

  @doc """
  Carry out `plan/1`. Must run inside a transaction, before the user row is
  deleted. Returns `%{transferred: [{build, new_owner_id, :cohost | :member}],
  memories: [build], deleted: [build_id]}`.
  """
  def settle_owned(%{id: user_id}, plan) when is_list(plan) do
    Enum.reduce(plan, %{transferred: [], memories: [], deleted: []}, fn
      {build, {:transfer, uid, how}}, acc ->
        transfer!(build, uid, user_id)
        %{acc | transferred: [{build, uid, how} | acc.transferred]}

      {build, :memory}, acc ->
        keep_as_memory!(build, user_id)
        %{acc | memories: [build | acc.memories]}

      {build, :delete}, acc ->
        %{acc | deleted: [build.id | acc.deleted]}
    end)
    |> Map.new(fn {k, v} -> {k, Enum.reverse(v)} end)
  end

  defp transfer!(build, new_owner_id, old_owner_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(b in Build, where: b.id == ^build.id)
    |> Repo.update_all(
      set: [owner_id: new_owner_id, address: nil, updated_at: now]
    )

    # The owner is never also a collaborator — every membership read asks
    # `owner_id == id or collaborator row`, and two rows would count them twice.
    from(c in "collaborators", where: c.build_id == ^build.id and c.user_id == ^new_owner_id)
    |> Repo.delete_all()

    # "Runs by itself" rules belong to whoever hosts. Hand them on, except one
    # the new host already has (the unique index would refuse the whole
    # deletion); what is left is deleted with the account.
    Repo.query!(
      """
      UPDATE notification_rules r SET user_id = $1
      WHERE r.build_id = $2 AND r.user_id = $3
        AND NOT EXISTS (
          SELECT 1 FROM notification_rules x
          WHERE x.user_id = $1 AND x.build_id = $2 AND x.dedup_key = r.dedup_key
        )
      """,
      [new_owner_id, build.id, old_owner_id]
    )

    :ok
  end

  @doc """
  UX-AUDIT-3 H3 (Sep 19 2026) — THE HOST DELETES AN EVENT OTHER PEOPLE ARE ON.

  Deleting used to drop the row: guests who had said yes turned up at a door
  nobody told them was shut, link guests' calendar entries stayed put, and a
  past event vanished from every attendee's memories with their own photos in
  it. Account deletion already did this right (`keep_as_memory!/2`), so the
  event delete takes the same road: the event leaves the HOST – their events,
  their memories – and stays for everyone else. One that had not happened yet
  is called off first, and everyone on it is TOLD (`tell_called_off/1`), with
  the cancelled calendar entry, while the page is still there to read.

  Only when nobody else was ever on it (`others?/2`) is a delete a delete.
  Returns `:kept` | `{:error, reason}`.
  """
  def let_go(%Build{} = build, owner_id) when is_integer(owner_id) do
    case Repo.transaction(fn -> keep_as_memory!(build, owner_id) end) do
      {:ok, _} ->
        # Theirs no longer: off the host's own memories wall too.
        from(a in "attendances", where: a.build_id == ^build.id and a.user_id == ^owner_id) |> Repo.delete_all()
        tell_called_off(build)
        :kept

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e ->
      Logger.warning("Removal.let_go failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc """
  AFTER THE COMMIT: `keep_as_memory!/2` calls off an event that had not
  happened yet, because nobody is hosting it. A call-off nobody hears about is
  a no-show, so the ordinary call-off notice goes out – the same words, the
  same cancelled calendar entry, the same reach past a guest's mute – as when a
  host taps "Call it off". `build` is the event as it was BEFORE.
  """
  def tell_called_off(%Build{} = before) do
    if is_nil(before.cancelled_at) and not Memberships.memory?(before) do
      case Autogenesis.Sandbox.get_build(before.id) do
        %Build{cancelled_at: %DateTime{}} = off -> Autogenesis.Announce.send_cancelled(off, nil)
        _ -> :ok
      end
    end

    :ok
  rescue
    e ->
      Logger.warning("Removal.tell_called_off failed for build #{before.id}: #{Exception.message(e)}")
      :ok
  end

  defp keep_as_memory!(build, _old_owner_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    steward = Accounts.steward!()

    # Not happened yet and nobody hosting it: it is not going to happen. Calling
    # it off is the truthful state, and the page says so. One that DID happen
    # stays exactly as it was — a cancelled event is not a memory
    # (`Attendances.builds/1`).
    cancel =
      if Memberships.memory?(build) or not is_nil(build.cancelled_at),
        do: [],
        else: [cancelled_at: now, revision: (build.revision || 0) + 1]

    from(b in Build, where: b.id == ^build.id)
    |> Repo.update_all(
      set:
        [owner_id: steward.id, address: nil, rsvp_closed: true, chat_closed: true, updated_at: now] ++
          cancel
    )

    # Nobody runs automations on a memory.
    from(r in "notification_rules", where: r.build_id == ^build.id) |> Repo.delete_all()
    :ok
  end

  # THE PAGE STAYS WITH THE EVENT, FILES INCLUDED (Sep 2026). The cover used to
  # be cleared here whenever it was one of the leaving host's uploads, because
  # the cleanup job then deleted their whole upload prefix — which also took
  # every picture they had placed IN the page of an event they handed on. The
  # page's pictures and its cover are the event's now: `Workers.AccountCleanup`
  # keeps the keys the handed-on pages use (`Uploads.page_keys/2`). The one
  # exception is a cover that IS one of their drop photos, which leaves with
  # them like the photo does (`remove_contributions/2`).
  defp drop_media_covers(_build_ids, []), do: :ok

  defp drop_media_covers(build_ids, media_keys) do
    keys = MapSet.new(media_keys)

    from(b in Build, where: b.id in ^build_ids and not is_nil(b.cover_image), select: {b.id, b.cover_image})
    |> Repo.all()
    |> Enum.filter(fn {_id, url} -> Enum.any?(Autogenesis.Uploads.keys_in(url), &MapSet.member?(keys, &1)) end)
    |> case do
      [] -> :ok
      hits -> from(b in Build, where: b.id in ^Enum.map(hits, &elem(&1, 0))) |> Repo.update_all(set: [cover_image: nil])
    end

    :ok
  end

  # ── 2. what they added everywhere ────────────────────────────────────────

  @doc """
  Remove the leaving person's own additions from every event that survives
  them. `settled` is `settle_owned/2`'s result (the handed-on events keep
  their host-built content). Inside the transaction, after `settle_owned/2`.
  Returns counts and the ids of events whose answers changed.
  """
  def remove_contributions(user_id, settled) when is_integer(user_id) do
    key = to_string(user_id)
    deleted = MapSet.new(settled.deleted)

    rows = removable_rows(user_id, settled)
    row_ids = Enum.map(rows, & &1.id)

    if row_ids != [] do
      from(r in "collection_records", where: r.id in ^row_ids) |> Repo.delete_all()
    end

    rows
    |> Enum.group_by(& &1.build_id, & &1.record_id)
    |> Enum.each(fn {build_id, refs} ->
      from(l in "memory_likes", where: l.build_id == ^build_id and l.media_ref in ^refs) |> Repo.delete_all()
      from(a in "memory_approvals", where: a.build_id == ^build_id and a.media_ref in ^refs) |> Repo.delete_all()

      from(b in Build, where: b.id == ^build_id and b.memory_pin in ^refs)
      |> Repo.update_all(set: [memory_pin: nil])
    end)

    # Their photographs leave with them, files included, even where the same
    # file also sits in a page (`Workers.AccountCleanup` never keeps these).
    media_rows = Enum.filter(rows, & &1.media?)
    prefix = "prompt-uploads/#{user_id}/"

    media_keys =
      media_rows
      |> Enum.flat_map(&Autogenesis.Uploads.keys_in(&1.data))
      |> Enum.filter(&String.starts_with?(&1, prefix))
      |> Enum.uniq()

    drop_media_covers(media_rows |> Enum.map(& &1.build_id) |> Enum.uniq(), media_keys)

    rsvp_builds =
      from(r in "rsvps", where: r.member_key == ^key, distinct: true, select: r.build_id)
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(deleted, &1))

    {rsvps, _} = from(r in "rsvps", where: r.member_key == ^key) |> Repo.delete_all()
    {likes, _} = from(l in "memory_likes", where: l.member_key == ^key) |> Repo.delete_all()
    {mutes, _} = from(m in "event_mutes", where: m.member_key == ^key) |> Repo.delete_all()
    {check_ins, _} = from(c in "check_ins", where: c.member_key == ^key) |> Repo.delete_all()
    {participants, _} = from(p in "participants", where: p.user_id == ^user_id) |> Repo.delete_all()

    %{
      rows: length(rows),
      media: Enum.count(rows, & &1.media?),
      rsvps: rsvps,
      likes: likes,
      mutes: mutes,
      check_ins: check_ins,
      participants: participants,
      rsvp_build_ids: rsvp_builds,
      media_keys: media_keys
    }
  end

  @doc """
  The events whose PAGES may hold this person's uploads and outlive them:
  every event they handed on, and every surviving event they co-host. Read
  inside the transaction, before the user row (and its collaborator rows) go.
  `Workers.AccountCleanup` keeps the upload keys those pages use.
  """
  def page_build_ids(user_id, settled) when is_integer(user_id) do
    handed_on = Enum.map(settled.transferred, fn {b, _, _} -> b.id end) ++ Enum.map(settled.memories, & &1.id)

    cohosted =
      from(c in "collaborators", where: c.user_id == ^user_id and c.cohost == true, select: c.build_id)
      |> Repo.all()

    (handed_on ++ cohosted) |> Enum.reject(&(&1 in settled.deleted)) |> Enum.uniq()
  end

  # Rows to remove, each `%{id, build_id, record_id, media?}`. Rows on events
  # being deleted are left to the cascade; rows on events they handed on are
  # removed only when they are media.
  defp removable_rows(user_id, settled) do
    deleted = MapSet.new(settled.deleted)
    handed_on = Enum.map(settled.transferred, &elem(&1, 0)) ++ settled.memories
    handed_on_ids = MapSet.new(handed_on, & &1.id)

    rows =
      from(r in "collection_records",
        where: r.created_by == ^user_id,
        select: %{id: r.id, build_id: r.build_id, collection: r.collection, record_id: r.record_id, data: r.data}
      )
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(deleted, &1.build_id))

    sources = media_sources(Enum.uniq(Enum.map(rows, & &1.build_id)), handed_on)

    rows
    |> Enum.map(fn r -> Map.put(r, :media?, Map.get(sources, r.build_id) == r.collection) end)
    |> Enum.filter(fn r -> r.media? or not MapSet.member?(handed_on_ids, r.build_id) end)
  end

  # build_id => the collection its memories live in (nil when it has none).
  defp media_sources([], _loaded), do: %{}

  defp media_sources(build_ids, loaded) do
    have = Map.new(loaded, &{&1.id, &1})
    missing = Enum.reject(build_ids, &Map.has_key?(have, &1))

    fetched =
      if missing == [],
        do: [],
        else: Repo.all(from(b in Build, where: b.id in ^missing))

    (Map.values(have) ++ fetched)
    |> Map.new(fn build ->
      source =
        case Autogenesis.Memories.spec_for(decode(build.raw_code), build) do
          %{source: s} -> s
          _ -> nil
        end

      {build.id, source}
    end)
  rescue
    e ->
      Logger.warning("Removal.media_sources failed: #{Exception.message(e)}")
      %{}
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  @doc """
  The Cloudflare Stream ids this person minted. Read BEFORE the user row is
  deleted: `video_uploads.user_id` is nilified by the foreign key, after which
  nothing says whose they were.
  """
  def video_uids(user_id) when is_integer(user_id) do
    from(v in "video_uploads", where: v.user_id == ^user_id, select: v.uid) |> Repo.all()
  end

  # ── the warning ──────────────────────────────────────────────────────────

  @doc """
  The toll, before anything is touched: what happens to each event they host
  and what leaves other people's events with them. Reads only — the same
  `plan/1` the deletion carries out, so the warning cannot say something the
  deletion does not do.
  """
  def preview(%{id: user_id}) do
    plan = plan(user_id)
    owned_ids = MapSet.new(plan, fn {b, _} -> b.id end)
    handed_on = for {b, o} <- plan, o != :delete, do: b
    deleted = for {b, :delete} <- plan, do: b.id

    rows = removable_rows(user_id, %{deleted: deleted, transferred: Enum.map(handed_on, &{&1, nil, nil}), memories: []})
    elsewhere = Enum.reject(rows, &MapSet.member?(owned_ids, &1.build_id))
    key = to_string(user_id)

    answered =
      from(r in "rsvps",
        join: b in Build,
        on: b.id == r.build_id,
        where: r.member_key == ^key and b.owner_id != ^user_id,
        select: count(r.build_id, :distinct)
      )
      |> Repo.one()

    names = successor_names(plan)

    %{
      "hosting" => length(plan),
      "to_cohost" => Enum.count(plan, &match?({_, {:transfer, _, :cohost}}, &1)),
      "to_member" => Enum.count(plan, &match?({_, {:transfer, _, :member}}, &1)),
      "memories" => Enum.count(plan, &match?({_, :memory}, &1)),
      "deleted" => length(deleted),
      "events" =>
        plan
        |> Enum.take(20)
        |> Enum.map(fn {b, o} -> event_line(b, o, names) end),
      "media_elsewhere" => Enum.count(elsewhere, & &1.media?),
      "other_additions_elsewhere" => Enum.count(elsewhere, &(not &1.media?)),
      "media_in_own_events" => Enum.count(rows, &(&1.media? and MapSet.member?(owned_ids, &1.build_id))),
      "answers_elsewhere" => answered || 0,
      "events_elsewhere" => elsewhere |> Enum.map(& &1.build_id) |> Enum.uniq() |> length()
    }
  end

  defp successor_names(plan) do
    ids = for {_b, {:transfer, uid, _}} <- plan, uid, do: uid

    if ids == [],
      do: %{},
      else: ids |> Accounts.get_users_map() |> Map.new(fn {id, u} -> {id, Accounts.User.signature_name(u)} end)
  end

  defp event_line(build, outcome, names) do
    {kind, to} =
      case outcome do
        {:transfer, uid, :cohost} -> {"to_cohost", Map.get(names, uid)}
        {:transfer, uid, :member} -> {"to_member", Map.get(names, uid)}
        # The same test keep_as_memory!/2 makes: one that has not happened is
        # called off, and the warning says so.
        :memory ->
          if Memberships.memory?(build) or not is_nil(build.cancelled_at),
            do: {"memory", nil},
            else: {"called_off", nil}
        :delete -> {"deleted", nil}
      end

    %{"id" => build.id, "title" => build.title, "outcome" => kind, "to" => to}
  end
end
