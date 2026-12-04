defmodule Autogenesis.ItemReports do
  @moduledoc """
  UX-AUDIT-6 M2 — "ASK TO TAKE THIS DOWN", for a photo, a guestbook entry or a
  review, and the hosts' answer.

  THE ONE PATH, whichever door. A guest reports a thing (`report/5`): it is
  gone for them at once (a photo – `Memories.items_for/2` leaves it out), the
  hosts get it on the review screen, the platform's inbox gets its copy, and
  with Mimi checking this event she reads it too – on "Handle it" she makes
  the call herself (`Screening.review_item_async/4`). A host decides
  (`decide/4`): "remove" takes it off the page, "keep" closes the report.

  The person who added it hears ONLY if it comes down, in the host's words
  ("screen.rejected"), never who asked – the same notice a flagged photo's
  author gets (owner, Sep 18 2026).
  """

  require Logger

  alias Autogenesis.{Collections, Memories, Moderation, Screening}

  @doc """
  Report `kind` ("photo" | "guestbook" | "review") `ref` on `build`.
  `reporter` is `{:account, id}` or `{:participant, token}`; `opts`:
  `:reason`, `:collection` and `:surface` (for an entry), `:host?` (a host's
  own thing reaches the platform only). Returns `{:ok, :new | :existing}` or
  `{:error, reason}`.
  """
  def report(build, kind, ref, reporter, opts \\ [])

  def report(build, kind, ref, reporter, opts) when kind in ["photo", "guestbook", "review"] and is_binary(ref) do
    with {:ok, item} <- lookup(build, kind, ref, opts),
         {:ok, report, fresh} <-
           Moderation.report_item(build.id, item, reporter,
             reason: Keyword.get(opts, :reason),
             host_authored: host_authored?(build, item)
           ) do
      if fresh == :new and is_nil(report.host_status) do
        Screening.review_item_async(build, item, report.reason, fn
          :remove -> take_down(build, item, "mimi")
          :keep -> Moderation.resolve_item(build.id, Moderation.item_target(item), "kept")
        end)

        broadcast_queue(build.id)
      end

      Autogenesis.Funnel.track("item_reported", %{
        user_id: reporter_id(reporter),
        build_id: build.id,
        props: %{"kind" => kind, "reason" => report.reason || "none", "repeat" => fresh == :existing}
      })

      {:ok, fresh}
    end
  end

  def report(_, _, _, _, _), do: {:error, :invalid}

  @doc """
  A host's decision on a reported thing: "remove" | "keep". `by` is the host's
  account id. Returns `{:ok, outcome}` or `{:error, :not_found}`.
  """
  def decide(build, target, decision, by) when decision in ["remove", "keep"] and is_binary(target) do
    item = Enum.find(Moderation.open_items_for_hosts(build.id), &(&1.target == target))

    cond do
      is_nil(item) ->
        # Already decided, or the thing is gone: nothing left to ask.
        Moderation.resolve_item(build.id, target, if(decision == "remove", do: "removed", else: "kept"))
        {:ok, if(decision == "remove", do: "removed", else: "kept")}

      decision == "remove" ->
        # Only say it came down when it did: a failed write leaves the report
        # open on the review screen, to try again.
        case take_down(build, item, to_string(by)) do
          :ok -> {:ok, "removed"}
          _ -> {:error, :failed}
        end

      true ->
        Moderation.resolve_item(build.id, target, "kept")
        broadcast_queue(build.id)
        {:ok, "kept"}
    end
    |> tap(fn
      {:ok, outcome} ->
        Autogenesis.Funnel.track("item_report_decided", %{
          user_id: if(is_integer(by), do: by),
          build_id: build.id,
          props: %{"kind" => item && item.kind, "decision" => outcome, "by" => if(by == "mimi", do: "mimi", else: "host")}
        })

      _ ->
        :ok
    end)
  end

  def decide(_, _, _, _), do: {:error, :invalid}

  # Off the page, the report closed, and its author told – in that order, so a
  # failed write never tells anybody their photo came down.
  defp take_down(build, item, by) do
    result =
      case item do
        %{kind: "photo", ref: ref} ->
          before = Collections.fetch_by_ids(build.id, Memories.platform_source(), [ref], "internal")
          r = Screening.take_down_row(build, Memories.platform_source(), "internal", ref)

          if before != [] do
            Autogenesis.Uploads.mark_removed(Autogenesis.Uploads.keys_in(before), build_id: build.id, reason: "memory_removed")
          end

          Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:memories_changed, build.id})
          r

        %{collection: coll, surface: surface, ref: ref} ->
          Screening.take_down_row(build, coll, surface, ref)
      end

    if result == :ok do
      Moderation.resolve_item(build.id, Moderation.item_target(item), "removed")

      Screening.tell_author(%Autogenesis.Screening.Check{
        build_id: build.id,
        subject: "item",
        author_key: item[:author_key],
        payload: %{"kind" => item.kind}
      })

      Logger.info("item report: #{item.kind} #{item.ref} taken down on build #{build.id} by #{by}")
    end

    broadcast_queue(build.id)
    result
  rescue
    e ->
      Logger.warning("ItemReports.take_down failed on build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  # What was reported, read from the event itself – never from the client: the
  # picture's address and who added it, or the entry's words and author.
  defp lookup(build, "photo", ref, _opts) do
    case Enum.find(Memories.items(build), &(to_string(Map.get(&1, "id")) == ref)) do
      %{} = m -> {:ok, %{kind: "photo", ref: ref, excerpt: m["url"], author_key: m["by"] && to_string(m["by"])}}
      _ -> {:error, :not_found}
    end
  end

  defp lookup(build, kind, ref, opts) do
    # The component's own default list name: a Reviews block stores in
    # "reviews", not "review".
    coll = Keyword.get(opts, :collection) || if(kind == "review", do: "reviews", else: kind)
    surface = Keyword.get(opts, :surface) || "internal"

    case Collections.fetch_by_ids(build.id, coll, [ref], surface) do
      [row | _] when is_map(row) ->
        text = row["text"] || row["body"] || row["message"] || row["review"] || ""

        {:ok,
         %{
           kind: kind,
           ref: ref,
           collection: coll,
           surface: surface,
           excerpt: String.slice(to_string(text), 0, 2_000),
           author_key: row["created_by"] && to_string(row["created_by"])
         }}

      _ ->
        {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  defp reporter_id({:account, id}) when is_integer(id), do: id
  defp reporter_id(_), do: nil

  defp host_authored?(build, %{author_key: key}) when is_binary(key) do
    case Integer.parse(key) do
      {id, ""} -> Autogenesis.Sandbox.host?(build, id)
      _ -> false
    end
  end

  defp host_authored?(_, _), do: false

  defp broadcast_queue(build_id),
    do: Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:review_queue_changed, build_id})
end
