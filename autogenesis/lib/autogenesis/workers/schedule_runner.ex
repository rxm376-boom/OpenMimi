defmodule Autogenesis.Workers.ScheduleRunner do
  @moduledoc """
  Executes apps' "scheduled_actions" — declared, validated actions that run
  SERVER-side on a cadence, whether or not anyone has the app open. This is
  what turns miniapps from reactive views into autonomous agents: "log the
  price every morning", "append schedule changes to a collection hourly",
  "auto-archive done tasks weekly".

  Runs every 5 minutes via Oban cron. Due entries (now - last_run_at >=
  every_minutes) execute through the SAME ActionExecutor as user dispatches —
  same validation surface, same effects-as-data, same derived recompute —
  with the build OWNER as the caller context. $local writes are discarded
  (there is no client), client-only effects are dropped, results persist to
  app_state and broadcast to any open clients.

  Safety: per-entry rescue (one bad app can't stall the sweep), cadence
  bounds enforced at validation (15 min – 1 week, ≤5 per app), and last_run_at
  updates even on failure so a crashing action retries at its cadence rather
  than every sweep.

  A CALLED-OFF EVENT RUNS NOTHING (UX-AUDIT-9 H2). Both sweeps exclude it in
  the QUERY rather than leaning on the executor's data gate: what runs here is
  a DELIVERY, not a read, and "a cadence automation whose action notifies
  everyone is one of the commonest things AutomationRouter emits" (see the
  `"automation" => true` flag below). A guest told on Wednesday that Friday is
  off, who gets Thursday's automated post about it, reasonably concludes the
  call-off was a mistake. Put the event back on and the cadence entries resume
  by themselves; the one-shots do not (see `run_deferred/1`).
  """

  use Oban.Worker, queue: :default, unique: [period: 240]

  import Ecto.Query
  require Logger

  alias Autogenesis.{ActionExecutor, Audiences, Repo, Sandbox}

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()

    rows =
      from(s in Sandbox.Store,
        join: b in Sandbox.Build,
        on: b.id == s.build_id,
        where: s.key == "schedules" and is_nil(b.cancelled_at),
        select: {s.build_id, s.value}
      )
      |> Repo.all()
      |> Enum.map(fn {build_id, value} ->
        case value do
          %{"entries" => list} when is_list(list) -> {build_id, list}
          _ -> {build_id, []}
        end
      end)

    # ONE read of every owner_tz the sweep needs, instead of one per build per
    # sweep (see with_owner_tz/2 for which builds need it at all).
    owner_tz =
      case for({id, entries} <- rows, needs_owner_tz?(entries), do: id) do
        [] -> %{}
        ids -> Sandbox.Store.get_raw_many(ids, "owner_tz")
      end

    Enum.each(rows, fn {build_id, entries} ->
      # Clock-aligned entries declared in the AST carry no tz_offset (the
      # model can't know the owner's zone). Enrich with the owner's last-seen
      # device offset — captured at channel join into the "owner_tz" Store key
      # — so "at 4pm" means the OWNER's 4pm, not UTC's. Enrichment is
      # per-sweep, never persisted: `entries` (unenriched) is what gets
      # stamped back by run_build_schedules, so a zone change or DST shift is
      # picked up on the owner's next join instead of being pinned forever.
      # A panel retime stamps tz_offset on the entry itself and wins (put_new).
      enriched = with_owner_tz(entries, Map.get(owner_tz, build_id))
      due = Enum.filter(enriched, &due?(&1, now))

      if due != [] do
        run_build_schedules(build_id, entries, due, now)
      end
    end)

    run_deferred(now)
    Autogenesis.Workers.PageAI.recover(now)
    Autogenesis.AgentAutomations.Reminder.sweep(now)

    :ok
  end

  # One-shot deferred actions (schedule_once): fire any whose fire_at has passed,
  # then drop them. Snooze, "remind me in 2h", auto-close, delayed follow-ups.
  defp run_deferred(now) do
    from(s in Sandbox.Store,
      join: b in Sandbox.Build,
      on: b.id == s.build_id,
      where: s.key == "deferred",
      select: {s.build_id, s.value, not is_nil(b.cancelled_at)}
    )
    |> Repo.all()
    |> Enum.each(fn {build_id, value, called_off?} ->
      entries =
        case value do
          %{"entries" => list} when is_list(list) -> list
          _ -> []
        end

      {due, pending} = Enum.split_with(entries, &deferred_due?(&1, now))

      if due != [] do
        # UX-AUDIT-9 H2 — A CALLED-OFF EVENT'S ONE-SHOTS ARE DROPPED, not run
        # and not kept. Running them is the bug this fixes. Keeping them would
        # be its own: a fortnight of overdue "remind me in 2h" entries would
        # sit behind the restore door and all fire the moment the host put the
        # event back on. The moment each one named has passed, so it is spent.
        # Unlike the cadence entries above, which simply resume.
        unless called_off?, do: run_build_deferred(build_id, due)
        Sandbox.Store.put(build_id, "deferred", %{"entries" => pending})
      end
    end)
  end

  defp deferred_due?(%{"fire_at" => iso}, now) when is_binary(iso) do
    case parse_dt(iso) do
      nil -> true
      dt -> DateTime.compare(now, dt) != :lt
    end
  end

  defp deferred_due?(_, _), do: true

  defp run_build_deferred(build_id, due) do
    build = Sandbox.get_build!(build_id)

    with code when is_binary(code) and code not in ["", "bad_code"] <- build.raw_code,
         {:ok, ast} <- Jason.decode(code) do
      Enum.each(due, fn entry -> run_deferred_entry(build, ast, entry) end)
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.error("ScheduleRunner: deferred sweep failed for build #{build_id}: #{Exception.message(e)}")
  end

  defp run_deferred_entry(build, ast, entry) do
    # PER-SURFACE (Phase 3b): a schedule_once fires against the SURFACE that
    # created it (stamped at set time; legacy entries default to "internal").
    # Its action, seed state, and derived/trigger declarations all come from
    # that surface's tree — a deferred run into a fork must never read or
    # write the base surface's state row.
    surface = entry["surface"] || "internal"
    tree = Audiences.tree_for_namespace(ast, surface)

    action =
      cond do
        is_binary(entry["action_id"]) -> get_in(tree, ["actions", entry["action_id"]])
        is_list(entry["do"]) -> %{"type" => "sequence", "steps" => entry["do"]}
        true -> nil
      end

    if is_map(action) do
      context = %{
        "caller_id" => build.owner_id,
        "build_id" => build.id,
        "ast" => tree,
        "surface" => surface,
        "source" => "schedule_once",
        # CALLER-LOCAL DATES: the entry's captured UTC offset (minutes, from
        # the client that set it) anchors date windows/streaks/only_if during
        # this run. Absent → 0 (UTC), the previous behavior.
        "caller_tz_offset" => entry_tz_offset(entry),
        # LIVE-DATA-PLAN §1/§3: the event's facts as its owner sees them, so a
        # scheduled fetch of the venue's weather reads the event's day like the
        # page does, and a past event's reads stay settled.
        "event" => Autogenesis.EventContext.for_build(build, build.owner_id),
        "data_frozen" => Autogenesis.DataWindow.stood_down?(build),
        # Trusted automation context — this is what authorizes notify_all /
        # notify_contact (privileged_notify_allowed?/1 accepts is_owner OR
        # automation). Every other automation worker sets it; this one did not,
        # so a deferred "announce X to everyone" was created, listed in the
        # automations UI, logged as run — and delivered nothing.
        "automation" => true
      }

      case Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
             base =
               if map_size(stored) > 0,
                 do: stored,
                 else: stringify_keys(Map.get(tree, "state", %{}))

             {ns, effects} = ActionExecutor.execute(action, base, context)
             {ns, _locals} = ActionExecutor.split_local_writes(ns)
             Autogenesis.LlmResult.stage(build.id, surface, ns, effects, fn saved, _ -> saved end)
           end) do
        {:ok, new_state} when is_map(new_state) ->
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{build.id}",
            {:app_state_changed, surface, new_state}
          )

          Autogenesis.AutomationLog.record("scheduled_run", %{
            build_id: build.id,
            user_id: build.owner_id,
            detail: %{
              "kind" => "deferred_once",
              "surface" => surface,
              "entry_id" => entry["id"],
              "action_id" => entry["action_id"]
            }
          })

        {:error, reason} ->
          Autogenesis.AutomationLog.record("scheduled_run", %{
            build_id: build.id,
            user_id: build.owner_id,
            ok: false,
            detail: %{
              "kind" => "deferred_once",
              "entry_id" => entry["id"],
              "error" => inspect(reason) |> String.slice(0, 250)
            }
          })

          Logger.error("ScheduleRunner: deferred state update failed for build #{build.id}: #{inspect(reason)}")
      end
    end
  rescue
    e ->
      Logger.error("ScheduleRunner: deferred entry crashed for build #{build.id}: #{Exception.message(e)}")
  end

  @doc "Test an approved reminder against the same wall clock and grace window as page schedules."
  def reminder_clock(entry, last_run_at, build, now) do
    # The event's named zone carries DST. An event without one follows the
    # host's captured offset, including when a daily condition needs "today".
    local = Autogenesis.OwnerClock.now_local(build, now)
    offset = NaiveDateTime.diff(local, DateTime.to_naive(now), :minute)
    entry = Map.put(entry, "tz_offset", offset)
    entry = if last_run_at, do: Map.put(entry, "last_run_at", DateTime.to_iso8601(last_run_at)), else: entry
    {due?(entry, now), offset}
  end

  # Paused automations (toggled off in the Automations panel) never run.
  defp due?(%{"enabled" => false}, _now), do: false

  # Clock-aligned (time-of-day) schedule: fire once per local day at/after a
  # wall-clock time. We have no tz database, so the client captures its UTC
  # offset (minutes) at set time; shifting `now` by it lets us read the local
  # wall clock directly. (DST shifts the fire time ±1h until set again — a known
  # tradeoff vs. pulling in tzdata.)
  defp due?(%{"at_minute" => at} = entry, now) when is_integer(at) do
    offset =
      case entry["tz_offset"] do
        n when is_integer(n) -> n
        _ -> 0
      end

    local_now = DateTime.add(now, offset * 60, :second)
    local_minutes = local_now.hour * 60 + local_now.minute
    local_date = DateTime.to_date(local_now)

    day_ok? =
      case entry["days"] do
        list when is_list(list) and list != [] -> Date.day_of_week(local_date) in list
        _ -> true
      end

    already_today? =
      case parse_dt(entry["last_run_at"]) do
        nil -> false
        last -> DateTime.to_date(DateTime.add(last, offset * 60, :second)) == local_date
      end

    past = local_minutes - at
    # 60-min grace so a brief sweep backlog still fires, but a long outage
    # doesn't deliver a morning reminder at midnight.
    day_ok? and not already_today? and past >= 0 and past <= 60
  end

  defp due?(%{"every_minutes" => mins} = entry, now) when is_integer(mins) do
    # The user can retime an automation without re-prompting; the override wins.
    effective =
      case entry["every_minutes_override"] do
        n when is_integer(n) and n > 0 -> n
        _ -> mins
      end

    case parse_dt(entry["last_run_at"]) do
      nil -> true
      last -> DateTime.diff(now, last, :minute) >= effective
    end
  end

  defp due?(_, _), do: false

  defp run_build_schedules(build_id, all_entries, due, now) do
    build = Sandbox.get_build!(build_id)

    with code when is_binary(code) and code not in ["", "bad_code"] <- build.raw_code,
         {:ok, ast} <- Jason.decode(code) do
      Enum.each(due, fn entry ->
        run_entry(build, ast, entry)
      end)
    else
      _ -> :skip
    end

    # Stamp last_run_at for the due entries (success or failure — a crashing
    # action retries at its cadence, not every sweep). Keyed by {surface, id}:
    # a fork can carry a schedule with the same id as the base (a fork is a copy
    # of that tree), and the two run independently per surface, so only the
    # surface that was due gets its cadence stamped.
    due_keys = MapSet.new(due, &entry_key/1)

    stamped =
      Enum.map(all_entries, fn e ->
        if MapSet.member?(due_keys, entry_key(e)) do
          Map.put(e, "last_run_at", DateTime.to_iso8601(now))
        else
          e
        end
      end)

    Sandbox.Store.put(build_id, "schedules", %{"entries" => stamped})
  rescue
    e ->
      Logger.error("ScheduleRunner: build #{build_id} sweep failed: #{Exception.message(e)}")
  end

  defp run_entry(build, ast, %{"id" => sid, "action_id" => action_id} = entry) do
    # PER-SURFACE (Phase 3b): a scheduled_action runs against the SURFACE that
    # declared it (stamped by sync_schedules; legacy entries default to
    # "internal"). The action, seed state, only_if gate, and derived/trigger
    # recompute all resolve against that surface's tree, and the run writes
    # only that surface's state row.
    surface = entry["surface"] || "internal"
    tree = Audiences.tree_for_namespace(ast, surface)

    case get_in(tree, ["actions", action_id]) do
      action when is_map(action) ->
        context = schedule_context(build, tree, surface, entry_tz_offset(entry))

        # Serialized through the per-build writer — a scheduled run can't
        # clobber a user action that lands in the same instant.
        case Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
               base =
                 if map_size(stored) > 0,
                   do: stored,
                   else: stringify_keys(Map.get(tree, "state", %{}))

               # "only_if" gate: evaluated against LIVE state (derived keys
               # recomputed) right before the run — the "remind me IF I
               # forgot" primitive. False ⇒ skip silently, state untouched.
               base =
                 if is_binary(entry["only_if"]) do
                   base |> Map.put("$context", context) |> ActionExecutor.recompute_derived(tree)
                 else
                   base
                 end

               if not ActionExecutor.condition_matches?(entry["only_if"], base) do
                 {stored, :only_if_skipped}
               else
                 {ns, effects} = ActionExecutor.execute(action, base, context)

                 # No client on the other end: discard $local writes.
                 {ns, _locals} = ActionExecutor.split_local_writes(ns)
                 Autogenesis.LlmResult.stage(build.id, surface, ns, effects, fn saved, _ -> saved end)
               end
             end) do
          {:ok, :only_if_skipped} ->
            Autogenesis.AutomationLog.record("scheduled_run", %{
              build_id: build.id,
              user_id: build.owner_id,
              detail: %{
                "schedule_id" => sid,
                "surface" => surface,
                "action_id" => action_id,
                "skipped" => "only_if"
              }
            })

            Logger.info(
              "ScheduleRunner: '#{sid}' skipped by only_if for build #{build.id}"
            )

          {:ok, new_state} when is_map(new_state) ->
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "build_#{build.id}",
              {:app_state_changed, surface, new_state}
            )

            # Log to History. A notify effect already records its own message, so
            # only add a generic "ran" entry when the action didn't notify.
            unless contains_notify?(action) do
              desc = Autogenesis.Automations.describe_action(action) || "Automation ran"
              Autogenesis.Notifications.log_automation(build.id, build.owner_id, "⚡ #{desc}")
            end

            Autogenesis.AutomationLog.record("scheduled_run", %{
              build_id: build.id,
              user_id: build.owner_id,
              detail: %{"schedule_id" => sid, "surface" => surface, "action_id" => action_id, "by" => entry["by"]}
            })

            Logger.info("ScheduleRunner: ran '#{sid}' (#{action_id}) for build #{build.id}")

          {:error, reason} ->
            Autogenesis.AutomationLog.record("scheduled_run", %{
              build_id: build.id,
              user_id: build.owner_id,
              ok: false,
              detail: %{
                "schedule_id" => sid,
                "surface" => surface,
                "action_id" => action_id,
                "by" => entry["by"],
                "error" => inspect(reason) |> String.slice(0, 250)
              }
            })

            Logger.error(
              "ScheduleRunner: '#{sid}' state update failed for build #{build.id}: #{inspect(reason)}"
            )
        end

      _ ->
        Logger.warning(
          "ScheduleRunner: build #{build.id} schedule '#{sid}' references missing action '#{action_id}'"
        )
    end
  rescue
    e ->
      Logger.error(
        "ScheduleRunner: build #{build.id} schedule '#{sid}' crashed: #{Exception.message(e)}"
      )
  end

  # The entry's captured UTC offset (minutes), 0 when never captured.
  @doc "Owner and event context shared by a scheduled run and its forecast."
  def schedule_context(build, tree, surface, offset) do
    %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "ast" => tree,
      "surface" => surface,
      "source" => "schedule",
      "caller_tz_offset" => offset,
      "event" => Autogenesis.EventContext.for_build(build, build.owner_id),
      "data_frozen" => Autogenesis.DataWindow.stood_down?(build),
      "automation" => true
    }
  end

  defp entry_tz_offset(%{"tz_offset" => n}) when is_integer(n) and n >= -840 and n <= 840,
    do: n

  defp entry_tz_offset(_), do: 0

  # Fill tz_offset on clock-aligned entries that don't carry one, from the
  # owner's last-seen device offset ("owner_tz" Store key, written at channel
  # join). `stored` is that key's value from the sweep's one batched read,
  # which only asks for builds that actually have an offset-less at_minute
  # entry (needs_owner_tz?/1) — every other build skips the lookup.
  defp with_owner_tz(entries, stored) do
    case needs_owner_tz?(entries) && stored do
      %{"minutes" => n} when is_integer(n) and n >= -840 and n <= 840 ->
        Enum.map(entries, fn
          %{"at_minute" => am} = e when is_integer(am) -> Map.put_new(e, "tz_offset", n)
          e -> e
        end)

      _ ->
        entries
    end
  end

  defp needs_owner_tz?(entries) do
    Enum.any?(entries, fn e ->
      is_map(e) and is_integer(e["at_minute"]) and not is_integer(e["tz_offset"])
    end)
  end

  defp contains_notify?(%{"type" => "notify"}), do: true

  defp contains_notify?(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.any?(steps, &contains_notify?/1)

  defp contains_notify?(%{"type" => "conditional"} = action),
    do: Enum.any?(List.wrap(action["on_true"]) ++ List.wrap(action["on_false"]), &contains_notify?/1)

  defp contains_notify?(_), do: false

  # Identity of a schedule entry within the shared "schedules" row: the surface
  # it runs on plus its id. Legacy entries (pre-Phase-3b) have no surface and
  # are internal.
  defp entry_key(e), do: {e["surface"] || "internal", e["id"]}

  defp parse_dt(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp parse_dt(_), do: nil

  defp stringify_keys(m) when is_map(m) do
    Map.new(m, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  defp stringify_keys(l) when is_list(l), do: Enum.map(l, &stringify_keys/1)
  defp stringify_keys(v), do: v
end
