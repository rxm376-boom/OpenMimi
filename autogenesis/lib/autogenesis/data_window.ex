defmodule Autogenesis.DataWindow do
  @moduledoc """
  LIVE-DATA-PLAN §3 — THE DATA WINDOW. A past event's live data freezes, on
  its own, about a day after the event is over.

  THE PROBLEM. Nothing in the data layer knew there was an event. A page kept
  re-reading the world on every open for ever; an alert's evaluator kept its
  upstream polled round the clock; a scheduled fetch ran every five minutes on
  an event that ended in spring. And what the page SHOWED was worse than what
  it cost: last month's picnic showing this afternoon's weather, a watch party
  showing whatever the league plays today.

  THE ANSWER, and the calls behind it:

    * ONE predicate, `stood_down?/2`, asked by every door that reads the
      world: the executor (`fetch_data`, `fetch_bundle`, `collection_fetch`),
      the live bridge at join, and the alert sweep below. The schedule runner
      goes through the executor, carrying `$context.event` like every other
      caller. It is `frozen?/2` OR called off — two ways to reach the same
      answer, and every door wants both.

    * CALLED OFF IS NOT OVER (UX-AUDIT-9 H2). `frozen?/2` asks "has this
      happened yet", and a cancelled event next Friday has not — so for as
      long as this was the only question, a called-off event kept fetching
      its vendor, kept firing its host's weather alert and kept running the
      automations baked into its page. On a recurring or undated event it
      never became over, so a cancelled weekly quiz ran its automations for
      ever. The cancellation is the last thing anybody should hear about an
      event, and six other surfaces already stand down on it.

    * WHEN is `PagePhase.past?/2` read a day late. The page's own phase
      already knows what "over" means for every shape — a trip is not over on
      day one, a series is over when its clamp runs out, a log never is — and
      a second date comparison here would get all of those wrong. The day of
      grace is her "after about a day": the final whistle and the evening's
      weather both land before anything stops.

    * FROZEN IS NOT EMPTY. The executor keeps the value the page already
      holds when it is SETTLED — captured after the fact: the weather it was
      (`observed`), the final score — and otherwise reads ONCE more. An
      event-anchored read of a past day IS the historical value
      (LIVE-DATA-PLAN §1), so that one read is the truth, and after it
      nothing calls a vendor again. A past event renders the same for ever,
      whatever a vendor does to its API.

    * ALERTS about the world pause with a sentence — `@over` or `@called_off`,
      whichever is true — visible where every alert is listed. They are
      PAUSED, never deleted: the host wrote them, and the work is theirs.
      Alerts on the `event` topic keep running through both, and that is
      deliberate in each case: platform facts still move after an event
      (photos, settling up) and after a call-off (settling up again, and
      "tell me if it gets called off" is itself an event fact — an alert that
      the cancellation muted could never report the cancellation). Move the
      date forward, or put the event back on, and the paused ones come back
      by themselves.

  Recurring events never freeze as a whole: each read follows the next
  occurrence. Ongoing and tbd events have no after — which is exactly why
  cancellation cannot be expressed as a date, and has its own predicate.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.{PagePhase, Repo, Sandbox}
  alias Autogenesis.Notifications.Rule

  @over "This event is over, so this alert has stopped."
  @called_off "This event was called off, so this alert has stopped."

  @doc "The paused_reason an over event's alerts carry."
  def over_reason, do: @over

  @doc "The paused_reason a called-off event's alerts carry."
  def called_off_reason, do: @called_off

  @doc "Both reasons this module pauses for, for the sweep's own query."
  def pause_reasons, do: [@over, @called_off]

  @doc """
  Is this event's live data frozen? True from the day after the day the page
  first reads as over.

  MULTIDAY-PLAN §2: an event with a declared last day is over only after that
  day (`PagePhase` reads `Occurrence.over?/2` for it), so a Fri–Sun trip's
  data keeps flowing and its alerts keep running through Sunday, and freeze
  from Tuesday – the same day of grace a one-day event gets after its day.
  """
  def frozen?(build, today \\ nil)

  def frozen?(%{} = build, today) do
    today = today || Autogenesis.Occurrence.event_today(build)
    PagePhase.past?(build, Date.add(today, -1))
  rescue
    _ -> false
  end

  def frozen?(_, _), do: false

  @doc """
  Has this event stood down — is there any reason the page should stop
  reading the world and stop acting on its own?

  THE PREDICATE EVERY DATA DOOR ASKS (UX-AUDIT-9 H2). Two ways to reach it and
  they are not the same question: `frozen?/2` is "it happened, and a day has
  passed", `called_off?/1` is "it is not going to happen at all". The second
  one has no date arithmetic in it, which is the point — a cancelled event
  that is undated, recurring or six weeks out never satisfies the first.
  """
  def stood_down?(build, today \\ nil)

  def stood_down?(%{} = build, today), do: called_off?(build) or frozen?(build, today)

  def stood_down?(_, _), do: false

  @doc """
  Was this event called off? The host's own switch, not the calendar.

  `restore_event` clears it, and everything paused for this reason comes back
  by itself on the next sweep — which is what keeps a call-off as reversible
  as the restore door promises.
  """
  def called_off?(%{} = build), do: Autogenesis.Announce.cancelled?(build)
  def called_off?(_), do: false

  @doc """
  Is a value the page already holds SETTLED — captured after the event, so
  keeping it is keeping the truth?

  An event-anchored read (`__on` on its params) is settled only once it
  describes the day after the fact; before that it is a forecast or a fixture
  and gets one more read. Any other read is frozen at whatever it last was:
  there is no event day for it to be about.
  """
  def settled?(topic, params, value)

  def settled?("weather", %{"__on" => _}, %{"observed" => true}), do: true
  def settled?("weather", %{"__on" => _}, _), do: false

  def settled?("sports", %{"__on" => _}, %{"status" => status}), do: status in ["Final", "No game that day"]

  def settled?("sports", %{"__on" => _}, [_ | _] = games),
    do: Enum.all?(games, &(is_map(&1) and &1["status"] == "Final"))

  def settled?("sports", %{"__on" => _}, _), do: false

  def settled?(_topic, _params, value) when is_map(value), do: map_size(value) > 0
  def settled?(_topic, _params, [_ | _]), do: true
  def settled?(_topic, _params, _), do: false

  @doc """
  The alert pass, run by `LifecycleSweeper`. Pauses the world-reading alerts
  of events that are frozen and resumes the ones paused for that reason whose
  event is not (the date moved). Returns `{paused, resumed}`.
  """
  def sweep_rules(today \\ nil) do
    today = today || Date.utc_today()
    reasons = pause_reasons()

    rules =
      from(r in Rule,
        where:
          not is_nil(r.build_id) and r.topic != "event" and
            ((r.enabled == true and is_nil(r.paused_reason)) or r.paused_reason in ^reasons)
      )
      |> Repo.all()

    builds =
      case rules |> Enum.map(& &1.build_id) |> Enum.uniq() do
        [] -> %{}
        ids -> from(b in Sandbox.Build, where: b.id in ^ids) |> Repo.all() |> Map.new(&{&1.id, &1})
      end

    Enum.reduce(rules, {0, 0}, fn rule, acc ->
      apply_window(rule, Map.get(builds, rule.build_id), today, acc)
    end)
  rescue
    e ->
      Logger.error("DataWindow.sweep_rules failed: #{Exception.message(e)}")
      {0, 0}
  end

  @doc """
  The same pass for ONE event, run the moment its cancellation is written.

  The daily sweep would get there eventually, and "eventually" is the whole
  problem: an event called off on Wednesday would still fire its host's
  Thursday-morning weather alert about a Friday that is not happening. The
  host's own act is the trigger, so nothing waits on a clock. Reversible in
  the same breath — `set_cancelled(id, false)` runs this again and everything
  paused for the call-off comes back.
  """
  def sweep_rules_for(build)

  def sweep_rules_for(%{id: id} = build) when is_integer(id) do
    today = Date.utc_today()
    reasons = pause_reasons()

    from(r in Rule,
      where:
        r.build_id == ^id and r.topic != "event" and
          ((r.enabled == true and is_nil(r.paused_reason)) or r.paused_reason in ^reasons)
    )
    |> Repo.all()
    |> Enum.reduce({0, 0}, &apply_window(&1, build, today, &2))
  rescue
    e ->
      Logger.error("DataWindow.sweep_rules_for failed: #{Exception.message(e)}")
      {0, 0}
  end

  def sweep_rules_for(_), do: {0, 0}

  # THE REASON, NOT THE FLAG. An alert can stand down for either of two
  # reasons and its author is owed the right sentence, so this resolves to the
  # WORDS rather than to a boolean. Called off beats over: an event cancelled
  # before its day never reaches "over" at all, and one cancelled after it is
  # better described by the host's own act than by the calendar.
  defp apply_window(rule, build, today, {paused, resumed}) do
    want =
      cond do
        called_off?(build) -> @called_off
        frozen?(build, today) -> @over
        true -> nil
      end

    cond do
      rule.paused_reason == want ->
        {paused, resumed}

      # Off to on. Putting the event back on resumes these the same way a
      # moved date already does, with nothing for the host to find and undo.
      is_nil(want) ->
        set_paused(rule, true, nil)
        {paused, resumed + 1}

      # On to off, or one reason to the other (an over event then called off,
      # a cancelled event whose day has since passed).
      true ->
        set_paused(rule, false, want)
        {paused + 1, resumed}
    end
  end

  defp set_paused(rule, enabled, reason) do
    case rule |> Ecto.Changeset.change(enabled: enabled, paused_reason: reason) |> Repo.update() do
      {:ok, updated} ->
        Autogenesis.Topics.RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})

      {:error, cs} ->
        Logger.warning("DataWindow: could not update rule #{rule.id}: #{inspect(cs.errors)}")
    end
  rescue
    _ -> :ok
  end
end
