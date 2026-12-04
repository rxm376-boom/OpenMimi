defmodule Autogenesis.OpenDecisions do
  @moduledoc """
  WHAT NEEDS THE HOST, ACROSS THEIR EVENTS – the strip at the top of the bell
  (ASSISTANT-BLUEPRINT FINAL PLAN §7; owner, Sep 20 2026: "needs you across
  events" goes into the bell, which is already the cross-event feed, rather
  than a new surface).

  The bell is history – what reached me – so open decisions get their own
  strip above it: per event, how many things wait on the host and what Mimi
  is about to send by herself.

  A view over each event's OWN state – no event reads another's records:

    * what Mimi has queued (`Autogenesis.Intents`, one query across the
      host's events);
    * a per-event cache of the desk's Needs-you count and its first title
      (`"needs_cache"`), written whenever the desk is drawn and by the daily
      sweep – so the bell never runs anybody's watchers.
  """

  import Ecto.Query

  alias Autogenesis.{EventBrief, Jobs, OwnerClock, Plan, Repo, Running, Sandbox, Templates}
  alias Autogenesis.Intents.Intent

  @cache_key "needs_cache"
  @window_days 90

  # How many of an event's next sends the saved copy keeps. The home shows
  # three across ALL events (and "Show all"), so a handful per event is the
  # most any one event could ever put on it.
  @coming_kept 5

  # HOME-NEEDS: what the home never shows as a Needs you row.
  #   * the missing-setup row is the event's GAP – a fact about the event,
  #     drawn on the event's own card;
  #   * a page-part suggestion (the `shape` family: add a part, take one off)
  #     – the home cannot show the page it is about, so it stays on the desk;
  #   * "Nobody's been invited yet" – not on the home at all (owner, Sep 27
  #     2026): a host invites by handing the link round a group chat, which
  #     the platform never sees, so the home cannot say it. The card's own
  #     "No one yet" says what is known.
  @gap_ids ~w(details)
  @desk_only_ids ~w(share)
  @desk_only_families ~w(shape)

  # WHAT COUNTS AS NEEDING YOU ON THE HOME (Sep 29 2026). Every desk row with
  # a button used to come across, so a status line that happened to carry one
  # – "Meeting 3 · Change", "12 going · 3 spots left · Close RSVPs", "Nothing
  # logged yet · Message" – sat on the home as a thing to decide. The home
  # takes what asks: a row the desk marks urgent, anything Mimi's watchers
  # raised (the rows with a family), and checking people in, which is the
  # event happening right now (owner, Sep 29 2026).
  @always_home_ids ~w(check_in)

  @doc """
  Remember what an event's desk says needs the host: the count, and the first
  one's title and id – the id is what lets the strip open THAT decision in the
  quick popup instead of the whole desk.
  """
  def remember(build_id, count, top, top_id \\ nil, items \\ [], coming \\ [])

  def remember(build_id, count, top, top_id, items, coming) when is_integer(build_id) do
    Sandbox.Store.put_quiet(build_id, @cache_key, %{
      "count" => count,
      "top" => top,
      "top_id" => top_id,
      "items" => items,
      "coming" => home_lines(build_id, coming, DateTime.utc_now()),
      "rundown_filtered" => true,
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    })

    :ok
  rescue
    _ -> :ok
  end

  def remember(_, _, _, _, _, _), do: :ok

  @doc """
  HOME-NEEDS (owner, Sep 27 2026): the desk's Needs you rows and its Coming
  up, saved WHOLE for the home – one row per thing, so each can be tapped
  into or put down from the home, and the next few sends across events.

  An item keeps what the home draws and hands back: its id (what opens it and
  what "Not now" puts down), its words, its `family` (only a watcher's row
  has one, and only those wear the desk's ✕), and its severity (the level it
  is put down at). A Coming up line keeps its time and title; only lines that
  are still planned are kept, so a stopped send is not "coming".
  """
  def remember_desk(build_id, needs, coming) when is_integer(build_id) do
    decide = Enum.filter(needs, &is_map(&1["action"]))
    first = List.first(decide)

    items =
      Enum.map(decide, fn r ->
        %{"id" => to_string(r["id"]), "title" => r["title"], "family" => r["family"], "severity" => r["severity"], "urgent" => r["urgent"] == true}
      end)

    lines = (is_map(coming) && coming["dated"]) || []
    remember(build_id, length(decide), first && first["title"], first && to_string(first["id"]), items, lines)
  end

  def remember_desk(_, _, _), do: :ok

  # The event desk shows every scheduled send. Home shows a countdown only
  # when it carries a specific task or the host wrote the message.
  defp home_lines(_build_id, [], _now), do: []

  defp home_lines(build_id, lines, now) do
    words = Sandbox.Store.get_raw(build_id, "words", %{}) || %{}

    lines
    |> Stream.filter(&(later?(&1["at"], now) and &1["state"] in [nil, "planned"]))
    |> Stream.map(&home_line(&1, words))
    |> Stream.reject(&is_nil/1)
    |> Enum.take(@coming_kept)
    |> Enum.map(&Map.take(&1, ["key", "title", "at", "kind"]))
  end

  defp home_line(%{"key" => "arc:" <> stamped} = line, words) do
    [moment | _] = String.split(stamped, ":", parts: 2)
    id = "arc." <> moment

    cond do
      line["edited"] == true and is_binary(line["words"]) -> Map.put(line, "title", line["words"])
      is_binary(get_in(words, ["texts", id])) -> line
      title = Templates.rundown_reminder(id, get_in(words, ["voiced", id])) ->
        Map.put(line, "title", title)
      true -> nil
    end
  end

  defp home_line(line, _words), do: line

  @doc """
  Take one row off the saved list the moment the host puts it down from the
  home, so the home stops showing it before the desk is next drawn. The count
  goes down with it; the desk's next draw rewrites the whole entry anyway.
  """
  def drop(build_id, item_id) when is_integer(build_id) and is_binary(item_id) do
    case Sandbox.Store.get_raw(build_id, @cache_key, nil) do
      %{"items" => items} = cache when is_list(items) ->
        left = Enum.reject(items, &(&1["id"] == item_id))
        first = List.first(left)

        Sandbox.Store.put_quiet(
          build_id,
          @cache_key,
          Map.merge(cache, %{
            "items" => left,
            "count" => max((cache["count"] || 0) - (length(items) - length(left)), 0),
            "top" => first && first["title"],
            "top_id" => first && first["id"]
          })
        )

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def drop(_, _), do: :ok

  @doc "The Store key, for the sweeper's per-batch read."
  def cache_key, do: @cache_key

  @doc """
  Forget an event's count (UX-AUDIT-11 M2). Once its manager stands down –
  the closing days after it ends – nothing writes the count again, and the
  last one stayed on the home for up to 90 days. `LifecycleSweeper` calls
  this the first morning `Care.due?/2` says no.
  """
  def forget(build_id) when is_integer(build_id), do: Sandbox.Store.delete(build_id, @cache_key)
  def forget(_), do: :ok

  @doc """
  How many decisions the desk last said were waiting, or 0. PLAY-IT-THROUGH-
  PLAN §3.7 reads this for "Nothing else needs you" rather than running the
  watchers a second time.
  """
  def count(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @cache_key, nil) do
      %{"count" => n} when is_integer(n) -> n
      _ -> 0
    end
  rescue
    _ -> 0
  end

  def count(_), do: 0

  @doc """
  `[%{"build_id", "title", "needs", "top", "held" => [queued sends], "items",
  "gaps", "coming"}]` for the events this person hosts that have anything open
  or anything going out, most urgent first. `items` are the home's Waiting on
  you rows, `gaps` the event card's missing setup, `coming` its next planned
  sends (still ahead of now).
  """
  def for_user(user_id) when is_integer(user_id) do
    builds = hosted(user_id)
    ids = Enum.map(builds, & &1.id)

    if ids == [] do
      []
    else
      caches = Sandbox.Store.get_raw_many(ids, @cache_key)
      schedules = Sandbox.Store.prime_many(ids, "schedules")
      now = DateTime.utc_now()

      held =
        from(i in Intent,
          where: i.build_id in ^ids and i.state == "held" and i.kind == "held",
          order_by: [asc: i.due_at]
        )
        |> Repo.all()
        |> Enum.group_by(& &1.build_id)

      builds
      |> Enum.map(fn b ->
        cache = Map.get(caches, b.id) || %{}
        queued = Map.get(held, b.id, [])

        # CHECKING PEOPLE IN IS TODAY'S (walk, Journey 15): a list saved on the
        # night still said "Check people in" on the home the morning after,
        # until the morning sweep drew the desk again.
        stale? = saved_before_today?(cache["at"], now)
        # …and the other way round (walk, Journey 35): on the morning of a race
        # whose desk was last drawn the day before, the home had no Check
        # people in at all until somebody opened the desk. The door is open
        # today whatever the saved copy says.
        door? = b.check_in == true and door_today?(b.id)

        items =
          cache["items"]
          |> List.wrap()
          |> Enum.reject(&(&1["id"] in @desk_only_ids))
          |> Enum.reject(&(stale? and &1["id"] in @always_home_ids and not door?))

        added? = door? and not Enum.any?(items, &(&1["id"] == "check_in"))
        items = if added?, do: [%{"id" => "check_in", "title" => "Check people in", "urgent" => true} | items], else: items
        {gaps, rest} = Enum.split_with(items, &(&1["id"] in @gap_ids))

        %{
          "build_id" => b.id,
          "title" => b.title,
          "icon" => b.icon,
          "needs" => (cache["count"] || 0) + if(added?, do: 1, else: 0),
          "top" => cache["top"],
          "top_id" => cache["top_id"],
          "held" => queued |> Enum.take(2) |> Enum.map(&Autogenesis.Intents.json/1),
          "held_count" => length(queued),
          # HOME-NEEDS: one row each on the home, and the event card's gap.
          "items" => rest |> Enum.reject(&(&1["family"] in @desk_only_families)) |> Enum.filter(&home_need?/1),
          "gaps" => gaps,
          "coming" => coming_now(b.id, cache, schedules[b.id], now)
        }
      end)
      |> Enum.filter(&(&1["needs"] > 0 or &1["held_count"] > 0 or &1["coming"] != []))
      |> Enum.sort_by(&{-&1["needs"], -&1["held_count"]})
    end
  rescue
    _ -> []
  end

  def for_user(_), do: []

  defp coming_now(build_id, cache, schedules, now) do
    lines = List.wrap(cache["coming"])

    # An older desk snapshot could spend all five slots on countdowns. Read
    # the full plan in that case so the first real reminder is available now.
    lines =
      if cache["rundown_filtered"] != true and Enum.any?(lines, &match?(%{"key" => "arc:" <> _}, &1)) do
        Autogenesis.ReadScope.run(fn ->
          build = Sandbox.get_build!(build_id)
          owner = build.owner_id
          facts = EventBrief.build(build_id, today: OwnerClock.today(build, now), viewer: owner)
          jobs = Jobs.list(build, owner, Running.list_json(build, owner))
          plan = Plan.coming(build, facts, jobs, now: now, viewer: owner)
          home_lines(build_id, plan["dated"], now)
        end)
      else
        lines
      end

    saved = Enum.filter(lines, &later?(&1["at"], now))
    conditional? = Enum.any?(List.wrap(schedules["entries"]), &(is_binary(&1["only_if"])))

    if (conditional? and Map.has_key?(cache, "at")) or Enum.any?(saved, &(&1["kind"] == "page")) do
      live = for line <- Autogenesis.Plan.page_lines(build_id, now),
                 do: Map.take(line, ["key", "title", "at", "kind"])

      (Enum.reject(saved, &(&1["kind"] == "page")) ++ live)
      |> Enum.sort_by(& &1["at"])
      |> Enum.take(@coming_kept)
    else
      saved
    end
  end

  defp home_need?(item),
    do: item["urgent"] == true or is_binary(item["family"]) or item["id"] in @always_home_ids

  # A dated event on one of its own days, read the way its page reads it. Only
  # for the few hosted events with the door on.
  defp door_today?(build_id) do
    case Sandbox.get_build(build_id) do
      %{lifecycle: l, lifecycle_param: p} = build when l in ["dated", "multiple-day", "recurring"] and p not in [nil, ""] ->
        Autogenesis.PagePhase.for_build(build) == "during"

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp saved_before_today?(at, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> Date.compare(DateTime.to_date(dt), DateTime.to_date(now)) == :lt
      _ -> false
    end
  end

  defp saved_before_today?(_, _), do: false

  defp later?(at, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.compare(dt, now) == :gt
      _ -> false
    end
  end

  defp later?(_, _), do: false

  # The events this person hosts – owner or co-host – still live: not called
  # off and touched in the last quarter.
  defp hosted(user_id) do
    cohost = Sandbox.cohost_build_ids(user_id) |> MapSet.to_list()

    from(b in Sandbox.Build,
      where:
        (b.owner_id == ^user_id or b.id in ^cohost) and is_nil(b.cancelled_at) and
          b.updated_at > ago(@window_days, "day"),
      select: %{id: b.id, title: b.title, icon: b.icon, check_in: b.check_in}
    )
    |> Repo.all()
  end
end
