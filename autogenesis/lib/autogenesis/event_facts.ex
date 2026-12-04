defmodule Autogenesis.EventFacts do
  @moduledoc """
  RUNNING-PLAN §2 — the event's own facts, flat, for the alerts pipeline.

  ## The hole this closes

  `notification_rules` can only watch a topic the PAGE already fetches
  (`do_verify_or_infer_params` returns `:not_in_app` otherwise), plus
  `user_activity` — and `user_activity` reads `dispatch_events`, which is
  written in exactly one place: `dispatch_action`, the generated-AST path.

  So every reserved platform channel event was invisible to it: `rsvp_set`,
  `rsvp_answer`, `claim_assign`, waitlist join and leave, a DatePoll lock-in,
  `set_when`, `set_event_details`. Which means the single most obvious thing a
  host would ever ask for — "tell me when twenty people have said yes" — was
  not expressible, and neither was anything about asks, transport, capacity,
  the outcome or the date. Every fact the pivot introduced sat on the far side
  of that line, because the rules pipeline predates the pivot by a product.

  This is the one topic that puts them on the near side, after which the whole
  existing machine — the one-time NL translation, dedup, clause evaluation,
  per-rule channels, health, pause and effects — applies to events unchanged.

  ## Flat on purpose

  A trigger clause is a scalar comparison (`%{"op" => "gte", "left" =>
  "$state.event.going", "right" => 20}`). A nested shape would push a host into
  paths they cannot see and cannot be told about, so everything here is a
  number, a boolean or nil, one level deep, and every key is a noun a host
  would recognise from their own page.

  `nil` means "not knowable yet", never zero — a forecast eight days out and a
  forecast of no rain must not compare equal, or "tell me if rain goes over
  40%" silently reads as false for the week it matters.

  ## Host-gated, and not by accident

  These are `EventBrief`'s facts, which are host-only by design: they include
  who has not answered and what people need. Custom alerts are host-only by
  decision — a guest's relationship with an event is too short to amortize any
  authoring surface, and their one standing question (is it still happening,
  did anything change) is ANNOUNCE's job and is automatic. So this refuses a
  non-host outright rather than shipping a gate nobody has designed yet.
  """

  require Logger

  alias Autogenesis.{EventBrief, Sandbox}

  @doc """
  The flat fact map for a build, as seen by `viewer_id`. `{:error, reason}`
  for a viewer who is not a host of it.
  """
  def fetch(build_id, viewer_id) when is_integer(build_id) do
    case Sandbox.get_build(build_id) do
      nil ->
        {:error, "event not found"}

      build ->
        if host?(build, viewer_id) do
          {:ok, facts_for(build)}
        else
          {:error, "only a host can watch an event's own facts"}
        end
    end
  rescue
    e ->
      Logger.warning("EventFacts.fetch #{build_id} failed: #{Exception.message(e)}")
      {:error, "couldn't read the event"}
  end

  def fetch(_, _), do: {:error, "event requires build_id (integer)"}

  @doc """
  The DataResolver topic name these facts are published under.

  One constant so the sweeper's push path, the poll and the translator cannot
  disagree about which rules are event rules.
  """
  def topic, do: "event"

  @doc """
  Tell the alerts pipeline that an event's own facts have moved.

  RUNNING-PLAN §2 asked for these to ride the event's change broadcast rather
  than a per-rule poll, and this is that path — debounced, so a burst of
  RSVPs is one evaluation rather than twenty.

  IT DOES NOT REPLACE THE POLL, and that is not a shortcut. Several of these
  facts change with no write at all: `days_to_go` crosses midnight,
  `rain_chance` moves when the forecast does, `outcome_met` flips when a
  deadline passes. A pure push design would never fire on any of them. So the
  push is what makes a WRITE-driven fact land in seconds instead of minutes,
  and the poll remains the backstop for the TIME-driven ones.
  """
  def changed(build_id) when is_integer(build_id) do
    Autogenesis.Workers.EventRules.signal(build_id)
  end

  def changed(_), do: :ok

  @doc "The keys a host may write a clause against, for the translator's prompt."
  def keys do
    ~w(going maybe no responded not_responded headcount capacity spots_left
       waiting pending days_to_go open_claims claimed_items asks_owing
       transport_need transport_seats transport_short dietary_needs access_needs
       in_room on_link cohort_unsaid rain_chance high_temp
       low_temp outcome_pct outcome_met round announced_pending cancelled
       rsvp_open) ++ time_keys() ++ list_keys()
  end

  @doc """
  EVENT-ALERTS-PLAN §3.2 / §7 R2–R5 — the facts that make time around the event
  a number a clause can compare. All in HOURS (float) in the owner's day:

    * `hours_to_start` / `hours_to_end` — until the next occurrence starts /
      ends; negative once passed, until a recurring event rolls to the next.
    * `hours_to_day` — until the next occurrence's DAY begins (owner midnight).
      "The night before at 6 PM" is `hours_to_day ≤ 6`, whatever time it starts.
    * `hours_since_end` / `hours_since_day` — since the most recent occurrence
      that has passed ended / since its day ended. "The morning after" on a
      recurring event, which the rolling facts above cannot reach.
    * `local_day` — days since 1970-01-01 in the owner's time, FRACTIONAL, so
      "by Friday at 9 AM" is one numeric comparison.

  nil whenever the event has no date to count from.
  """
  def time_keys, do: ~w(hours_to_start hours_to_end hours_to_day hours_since_end hours_since_day local_day)

  @doc """
  The list facts, for the `has` operator — never compared as numbers. Names
  are host-gated like every fact here and nothing else reads these lists.
  """
  def list_keys, do: ~w(answered_names going_names open_item_names claimed_item_names need_names)

  defp host?(build, viewer_id) when is_integer(viewer_id) do
    Map.get(build, :owner_id) == viewer_id or
      viewer_id in Sandbox.cohost_user_ids(Map.get(build, :id))
  rescue
    _ -> false
  end

  defp host?(_, _), do: false

  @doc """
  What a watch PREVIEW checks a shape against (`Autogenesis.EventAlert`): the
  flat facts, plus the people and items a name may resolve to and the event's
  timing. Host-only, like `fetch/2`, and for the same reason.
  """
  def preview_context(build_id, viewer_id, now \\ DateTime.utc_now()) when is_integer(build_id) do
    case Sandbox.get_build(build_id) do
      nil ->
        {:error, "event not found"}

      build ->
        if host?(build, viewer_id) do
          f = EventBrief.build(build.id, today: owner_today(build, now))
          facts = facts_for(build, now, f)
          local = local_now(build, now)

          {:ok,
           %{
             facts: facts,
             people:
               (Map.get(facts, "answered_names", []) ++
                  Enum.map(Map.get(f, :outstanding, []), &Map.get(&1, :name)))
               |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
               |> Enum.uniq(),
             items: Map.get(facts, "open_item_names", []) ++ Map.get(facts, "claimed_item_names", []),
             # Each list by source → its name, to tell several apart.
             lists: Map.new(Map.get(facts, "lists", %{}), fn {src, l} -> {src, l["name"]} end),
             lifecycle: build.lifecycle,
             next_date: Autogenesis.Occurrence.next(build, NaiveDateTime.to_date(local)),
             # MULTIDAY-PLAN §2: an "end" alert anchors on the last day.
             last_day: Autogenesis.Occurrence.last_day(build),
             start_time: build.start_time,
             end_time: build.end_time,
             now: local,
             title: build.title
           }}
        else
          {:error, "only a host can watch an event's own facts"}
        end
    end
  rescue
    e ->
      Logger.warning("EventFacts.preview_context #{build_id} failed: #{Exception.message(e)}")
      {:error, "couldn't read the event"}
  end

  defp facts_for(build, now \\ DateTime.utc_now()) do
    facts_for(build, now, EventBrief.build(build.id, today: owner_today(build, now)))
  end

  defp facts_for(build, now, f) do
    counts = Map.get(f, :counts) || %{}
    claims = Map.get(f, :claims) || []
    transport = Map.get(f, :transport) || %{}
    cohort = Map.get(f, :cohort) || %{}
    weather = span_weather(Map.get(f, :conditions)) || get_in(f, [:conditions, "weather"]) || %{}
    outcome =Map.get(f, :outcome) || Autogenesis.Outcome.progress(build, f)

    %{
      # WHO — the half of this a host asks about most.
      "going" => Map.get(counts, :going, 0),
      "maybe" => Map.get(counts, :maybe, 0),
      "no" => Map.get(counts, :no, 0),
      "responded" => Map.get(counts, :responded, 0),
      "not_responded" => Map.get(f, :not_responded, 0),
      "headcount" => Map.get(counts, :headcount, 0),
      "capacity" => Map.get(f, :capacity),
      "spots_left" => Map.get(f, :spots_left),
      "waiting" => Map.get(f, :waiting, 0),
      "pending" => Map.get(f, :pending, 0),
      "rsvp_open" => Map.get(f, :rsvp_open) == true,

      # WHEN.
      "days_to_go" => Map.get(f, :days_to_go),
      "round" => Map.get(f, :round),

      # WHAT IS STILL OPEN.
      "open_claims" => Autogenesis.Claims.open_count(claims),
      "claimed_items" => Enum.count(claims, & &1.claimed?),
      # SEVERAL LISTS (owner, Sep 30 2026): the same two counts per list,
      # by source, with the name the host knows it by – what an alert on
      # one list watches ("lists.<source>.open_claims").
      "lists" => per_list(claims),
      "asks_owing" => asks_owing(f),
      "transport_need" => Map.get(transport, :need, 0),
      "transport_seats" => Map.get(transport, :seats, 0),
      "transport_short" => Map.get(transport, :short, 0),

      # WHAT PEOPLE NEED (AUTOMATIONS, Sep 25 2026): the RSVP's fixed choices,
      # counted – how many coming have a food need, how many an access need,
      # and which needs are on the event (`need_names`, labels, never people).
      # A choice on a form is a fact; a need typed into a note is not, and is
      # left out on purpose – reading it would take a judgment every look.
      "dietary_needs" => needs_count(f, :dietary),
      "access_needs" => needs_count(f, :access),
      "need_names" => need_names(Map.get(f, :needs)),

      # VIRTUAL-PLAN §M4: the hybrid split, so a host can write an alert
      # clause against the number they are actually booking a room for
      # ("tell me when 20 are coming in person"). Zero on every event that is
      # not hybrid, which is the same answer `Cohort.summary/1` gives when
      # nobody has said — a clause on a non-hybrid event simply never fires.
      "in_room" => Map.get(cohort, :in_person, 0),
      "on_link" => Map.get(cohort, :online, 0),
      "cohort_unsaid" => Map.get(cohort, :unsaid, 0),

      # THE WORLD. nil when it is not knowable yet, never zero — a forecast
      # eight days out is not a forecast of no rain.
      "rain_chance" => Map.get(weather, "precip_chance"),
      "high_temp" => Map.get(weather, "high"),
      "low_temp" => Map.get(weather, "low"),

      # WHETHER IT IS WORKING.
      "outcome_pct" => outcome && Map.get(outcome, :pct),
      # THE KEY IS `:met?`, WITH THE QUESTION MARK (UX-AUDIT-9 H1). This read
      # said `:met` for as long as the field has existed, so "When the goal is
      # met" — an alert the catalogue offers in those words — compiled to a
      # clause that was false on every event in every state. It sat in "Runs by
      # itself" reporting enabled, no error, fired 0, for ever. A host who
      # writes an alert and hears nothing reads that as "it hasn't happened
      # yet", which is the exact opposite of what they asked for.
      #
      # `outcome_facts_test` now holds every key forwarded from here to the one
      # `Outcome.progress/2` actually returns: `outcome_pct` was right only by
      # luck of spelling, and the next field added would have been a coin toss.
      "outcome_met" => outcome && Map.get(outcome, :met?) == true,

      # STATE OF THE EVENT ITSELF.
      "announced_pending" => is_map(Map.get(f, :announce)),
      "cancelled" => Map.get(f, :cancelled) == true,

      # Every fetched topic carries one: the sweeper's `changed` operator
      # compares it, and without a stable hash "tell me whenever anything
      # changes" would fire on every poll.
      "content_hash" => nil
    }
    |> Map.merge(list_facts(build, claims))
    |> stamp_hash()
    # The clock facts go on AFTER the hash: they move every minute, and a
    # "whenever anything changes" alert must not fire because time passed.
    |> Map.merge(time_facts(build, local_now(build, now)))
  end

  # ── names and items (EVENT-ALERTS-PLAN §3.2, §7 R9) ─────────────────────────

  defp list_facts(build, claims) do
    rows = Autogenesis.Rsvps.list(build.id) |> Enum.filter(&Autogenesis.Rsvps.admitted?/1)
    names = Autogenesis.Rsvps.member_names(build.id, Enum.map(rows, & &1.member_key))
    name = fn r -> Map.get(names, to_string(r.member_key)) end

    %{
      "answered_names" => rows |> Enum.map(name) |> clean(),
      "going_names" => rows |> Enum.filter(&(&1.status == "going")) |> Enum.map(name) |> clean(),
      # Room left — an item needing three with one holder is still open.
      "open_item_names" => claims |> Enum.filter(&(&1.have < &1.needed)) |> Enum.map(& &1.item) |> clean(),
      # ANY holder: "someone takes the ice" is the first one, not the third.
      "claimed_item_names" => claims |> Enum.filter(&(&1.have > 0)) |> Enum.map(& &1.item) |> clean()
    }
  rescue
    # `need_names` is read from the brief, not the roster, so it is not this
    # reader's to blank.
    _ -> Map.new(list_keys() -- ["need_names"], &{&1, []})
  end

  defp clean(list), do: list |> Enum.filter(&(is_binary(&1) and String.trim(&1) != "")) |> Enum.uniq()

  # People coming with at least one need in the group – a person with two
  # food needs is one person with a food need.
  defp needs_count(f, group) do
    f
    |> Map.get(:needs_people, [])
    |> List.wrap()
    |> Enum.count(&(is_map(&1) and List.wrap(Map.get(&1, group)) != []))
  end

  # The needs on the event, as the RSVP names them ("Nut allergy"). "Other"
  # says nothing a host could watch for, so it is not one.
  @doc false
  def need_names(counts) when is_map(counts) do
    (Autogenesis.Needs.dietary() ++ Autogenesis.Needs.access())
    |> Enum.uniq()
    |> Enum.reject(&(&1 == "other"))
    |> Enum.filter(&((Map.get(counts, &1) || 0) > 0))
    |> Enum.map(&Autogenesis.Needs.label/1)
  end

  def need_names(_), do: []

  # MULTIDAY-PLAN §2 — "tell me if rain goes over 40%" on a weekend means ANY
  # of its days: the worst rain chance, the hottest high and the coldest low
  # across the event's days the forecast reaches. nil on a one-day event (no
  # `span`), which keeps reading its one day's forecast.
  defp span_weather(%{"span" => [_ | _] = span}) do
    ws = for %{"weather" => %{} = w} <- span, do: w

    if ws == [] do
      nil
    else
      pick = fn key, fun ->
        case for(w <- ws, is_number(w[key]), do: w[key]) do
          [] -> nil
          vals -> fun.(vals)
        end
      end

      %{
        "precip_chance" => pick.("precip_chance", &Enum.max/1),
        "high" => pick.("high", &Enum.max/1),
        "low" => pick.("low", &Enum.min/1)
      }
    end
  end

  defp span_weather(_), do: nil

  # ── time (EVENT-ALERTS-PLAN §3.2, §7 R2–R5) ─────────────────────────────────

  @doc """
  The clock facts for a build at a LOCAL (owner-day) NaiveDateTime. Pure apart
  from the cadence arithmetic; tested directly.
  """
  def time_facts(build, %NaiveDateTime{} = now) do
    today = NaiveDateTime.to_date(now)
    next = Autogenesis.Occurrence.next(build, today)
    last = last_passed(build, today, now)

    %{
      "hours_to_start" => next && hours(start_moment(build, next), now),
      # MULTIDAY-PLAN §2: "when it ends" is the LAST day at its end time, so
      # "2 hours after it ends" on a Fri–Sun weekend is Sunday night.
      "hours_to_end" => next && hours(end_moment(build, end_day(build, next)), now),
      "hours_to_day" => next && hours(NaiveDateTime.new!(next, ~T[00:00:00]), now),
      "hours_since_end" => last && hours(now, end_moment(build, last)),
      "hours_since_day" => last && hours(now, NaiveDateTime.new!(Date.add(last, 1), ~T[00:00:00])),
      "local_day" =>
        Float.round(Date.diff(today, ~D[1970-01-01]) + seconds_of_day(now) / 86_400, 4)
    }
  rescue
    _ -> Map.new(time_keys(), &{&1, nil})
  end

  @doc "The moment an occurrence on `day` starts: its start time, or the start of the day."
  def start_moment(build, %Date{} = day), do: NaiveDateTime.new!(day, clock(Map.get(build, :start_time)) || ~T[00:00:00])

  @doc """
  The moment it ends: its end time (the next day when the end is before the
  start, an evening that runs past midnight), else the end of the day.
  """
  def end_moment(build, %Date{} = day) do
    start = clock(Map.get(build, :start_time))

    case clock(Map.get(build, :end_time)) do
      nil ->
        NaiveDateTime.new!(Date.add(day, 1), ~T[00:00:00])

      t ->
        at = NaiveDateTime.new!(day, t)
        if start && Time.compare(t, start) != :gt, do: NaiveDateTime.add(at, 86_400), else: at
    end
  end

  @doc """
  The day an occurrence starting on `day` ENDS: the declared last day of a
  dated event that runs several days, else `day` itself.
  """
  def end_day(build, %Date{} = day) do
    case Autogenesis.Occurrence.last_day(build) do
      %Date{} = last -> last
      _ -> day
    end
  end

  # The most recent occurrence that has ENDED by `now`, as the day it ended
  # on. A dated event has one date – its LAST day when it runs several
  # (MULTIDAY-PLAN §2), so "the morning after" is the morning after Sunday; a
  # recurring one is today (if it met today and is over) or the newest past
  # meeting inside a year.
  defp last_passed(build, today, now) do
    candidates =
      case Map.get(build, :lifecycle) do
        "dated" ->
          case Autogenesis.Occurrence.date_of(Map.get(build, :lifecycle_param)) do
            %Date{} = d -> [end_day(build, d)]
            _ -> []
          end

        "recurring" ->
          todays = if Autogenesis.Occurrence.next(build, today) == today, do: [today], else: []
          todays ++ Autogenesis.Occurrence.past_occurrences(build, today, nil, 370)

        _ ->
          []
      end

    Enum.find(candidates, &(NaiveDateTime.compare(end_moment(build, &1), now) != :gt))
  end

  defp hours(a, b), do: Float.round(NaiveDateTime.diff(a, b, :second) / 3600, 2)

  defp seconds_of_day(%NaiveDateTime{} = n) do
    {s, _} = Time.to_seconds_after_midnight(NaiveDateTime.to_time(n))
    s
  end

  # "HH:MM" as stored; "H:MM" tolerated.
  defp clock(t) when is_binary(t) do
    with [_, h, m] <- Regex.run(~r/^\s*(\d{1,2}):(\d{2})/, t),
         {:ok, time} <- Time.new(String.to_integer(h), String.to_integer(m), 0) do
      time
    else
      _ -> nil
    end
  end

  defp clock(_), do: nil

  @doc "The owner's minute offset from UTC (Store `owner_tz`); 0 when unknown."
  def owner_minutes(build_id) do
    case Sandbox.Store.get_raw(build_id, "owner_tz", %{}) do
      %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
      _ -> 0
    end
  rescue
    _ -> 0
  end

  @doc "Now in the owner's day, as a NaiveDateTime."
  def local_now(build, now \\ DateTime.utc_now()) do
    now |> DateTime.add(owner_minutes(build.id) * 60, :second) |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
  end

  # §2.2's note: `days_to_go` used to be counted in UTC days while the desk
  # counts in the owner's — so the same event could be "tomorrow" on the desk
  # and "today" to an alert.
  defp owner_today(build, now), do: build |> local_now(now) |> NaiveDateTime.to_date()

  defp per_list(claims) do
    claims
    |> Enum.group_by(&(Map.get(&1, :list) || "list"))
    |> Map.new(fn {src, items} ->
      {src,
       %{
         "name" => Map.get(hd(items), :list_name) || src,
         "open_claims" => Autogenesis.Claims.open_count(items),
         "claimed_items" => Enum.count(items, & &1.claimed?)
       }}
    end)
  end

  defp asks_owing(f) do
    f
    |> Map.get(:asks_owing, [])
    |> Enum.map(&Map.get(&1, :count, 0))
    |> case do
      [] -> 0
      counts -> Enum.max(counts)
    end
  end

  # The hash covers the facts themselves and nothing else, so an unchanged
  # event polled twice is one value.
  defp stamp_hash(map) do
    hash =
      map
      |> Map.delete("content_hash")
      |> :erlang.phash2()
      |> Integer.to_string(36)

    Map.put(map, "content_hash", hash)
  end
end
