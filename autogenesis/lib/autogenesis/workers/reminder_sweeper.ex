defmodule Autogenesis.Workers.ReminderSweeper do
  @moduledoc """
  Time-based, DATA-driven reminders — the piece that turns "due dates" into
  notifications. Triggers (the `triggers` block) are edge-based on data CHANGES;
  this worker handles the orthogonal case: a record's DATE field arriving.

  An app declares a `due` trigger:

      {"due": {"collection":"tasks","field":"due_date","within_minutes":1440},
       ...}
      {"due": {"source":"jobs","field":"due","within_minutes":1440},
       "do": [{"type":"notify","to":"$action_payload.assignee_id",
               "message":"\\"$action_payload.title\\" is due soon"}]}

  `Builds.sync_reminders` indexes those into the build's Store under "reminders".
  Every 5 min this worker loads each indexed build, scans the collection, and for
  each record whose date field is within `within_minutes` from now (and hasn't
  fired before — dedup keyed by trigger index + record id), runs the trigger's
  `do` actions server-side with the RECORD as the payload (so `$action_payload.*`
  resolves to its fields). Notifications reach the user even with nobody in app.

  Safety mirrors ScheduleRunner: per-build/per-entry rescue, owner caller
  context, $local writes discarded, triggers suppressed so the do-actions don't
  recursively fire other automations. Dedup persists in the Store so a record in
  the window doesn't re-notify every sweep.
  """

  use Oban.Worker, queue: :default, unique: [period: 240]

  import Ecto.Query
  require Logger

  alias Autogenesis.{ActionExecutor, Repo, Sandbox}

  # How many reminder-bearing builds are loaded per round trip. The rows carry
  # the AST, so the batch bounds memory as much as it saves queries.
  @batch 100

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()

    # A CALLED-OFF EVENT REMINDS NOBODY (UX-AUDIT-9 H2). Excluded in the query
    # rather than downstream, so a cancelled build costs no load and no scan.
    # This sweep is a DELIVERY and must not lean on the executor's data gate:
    # the moduledoc's own worked example is a guest-addressed notify, and "your
    # round is due tomorrow" about a quiz called off yesterday is the message
    # that makes a guest think the call-off was a mistake.
    from(s in Sandbox.Store,
      join: b in Sandbox.Build,
      on: b.id == s.build_id,
      where: s.key == "reminders" and is_nil(b.cancelled_at),
      select: {s.build_id, s.value}
    )
    |> Repo.all()
    |> Enum.flat_map(fn {build_id, value} ->
      case value do
        %{"entries" => [_ | _] = list} -> [{build_id, list}]
        _ -> []
      end
    end)
    |> Enum.chunk_every(@batch)
    |> Enum.each(&run_batch(&1, now))

    :ok
  end

  # TWO reads per batch, not two per build. The sweep used to load each
  # build's full row and its fired set one at a time — a cost that grows with
  # every event on the platform, every sweep, whether anyone is online or not.
  # The build is only ever asked for its id, owner and tree.
  defp run_batch(pairs, now) do
    ids = Enum.map(pairs, &elem(&1, 0))

    builds =
      from(b in Sandbox.Build,
        where: b.id in ^ids,
        select: {b.id, %{id: b.id, owner_id: b.owner_id, raw_code: b.raw_code}}
      )
      |> Repo.all()
      |> Map.new()

    fired = Sandbox.Store.get_raw_many(ids, "reminder_fired")

    # AND THE ROWS, for the whole batch. Each live entry used to read its
    # collection itself — the legacy blob, then the records — and each state
    # entry the build's app_state: two queries per reminder per build per
    # sweep. Primed here, every process_entry/5 below reads from the scope.
    # run_do/4 forgets a build's keys once its actions have run, since those
    # run in the StateServer, whose writes this scope cannot see.
    Autogenesis.ReadScope.run(fn ->
      live = for {id, entries} <- pairs, e <- entries, scan_entry?(e), do: {id, e}

      Autogenesis.Collections.prime_lists(
        for {id, %{"collection" => coll}} <- live, do: {id, coll}
      )

      live
      |> Enum.flat_map(fn
        {id, %{"source" => _}} -> [id]
        _ -> []
      end)
      |> Enum.uniq()
      |> Sandbox.Store.prime_many("app_state")

      Enum.each(pairs, fn {build_id, entries} ->
        case Map.get(builds, build_id) do
          nil -> :skip
          build -> run_build(build, entries, fired_set(Map.get(fired, build_id)), now)
        end
      end)
    end)
  end

  # The entries process_entry/5 actually reads rows for (paused ones skip).
  defp scan_entry?(%{"enabled" => false}), do: false
  defp scan_entry?(%{"idx" => _, "field" => _, "collection" => _}), do: true
  defp scan_entry?(%{"idx" => _, "field" => _, "source" => _}), do: true
  defp scan_entry?(_), do: false

  defp run_build(build, entries, fired, now) do
    with code when is_binary(code) and code not in ["", "bad_code"] <- build.raw_code,
         {:ok, ast} <- Jason.decode(code) do
      new_fired =
        Enum.reduce(entries, fired, fn entry, acc ->
          process_entry(build, ast, entry, now, acc)
        end)

      # Written ONLY when a reminder actually fired. This bookkeeping row used
      # to be rewritten for every reminder-bearing build on every sweep —
      # `{"keys" => []}` over `{"keys" => []}` — which is a write per event per
      # sweep for nothing. An absent row reads as the empty set, so skipping
      # the first write is the same answer too. put_quiet: no subscriber wants
      # a broadcast of it.
      if new_fired != fired do
        Sandbox.Store.put_quiet(build.id, "reminder_fired", %{
          "keys" => MapSet.to_list(new_fired)
        })
      end
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.error("ReminderSweeper: build #{build.id} failed: #{Exception.message(e)}")
  end

  # Paused reminders (toggled off in the Automations panel) are skipped.
  defp process_entry(_build, _ast, %{"enabled" => false}, _now, fired), do: fired

  defp process_entry(
         build,
         ast,
         %{"idx" => idx, "collection" => coll, "field" => field} = entry,
         now,
         fired
       ) do
    # A user-set lead time (Automations panel) overrides the AST default.
    within =
      case entry["within_minutes_override"] do
        n when is_integer(n) and n > 0 -> n
        _ -> entry["within_minutes"] || 1440
      end

    do_actions = entry["do"] || []

    build.id
    |> Autogenesis.Collections.list(to_string(coll))
    |> fire_due_rows(build, ast, idx, field, within, do_actions, now, fired)
  end

  # THE SAME TRIGGER OVER A $state ARRAY. A template clone does not seed
  # collections, so a template's rows are baked into $state — which meant a
  # template could never ship a working reminder, however plainly the doctrine
  # taught `due`. The rows are read from the INTERNAL surface: a reminder is
  # the platform speaking on the host's behalf, not a per-audience view.
  defp process_entry(
         build,
         ast,
         %{"idx" => idx, "source" => src, "field" => field} = entry,
         now,
         fired
       ) do
    within =
      case entry["within_minutes_override"] do
        n when is_integer(n) and n > 0 -> n
        _ -> entry["within_minutes"] || 1440
      end

    do_actions = entry["do"] || []

    build.id
    |> state_rows(to_string(src), ast)
    |> fire_due_rows(build, ast, idx, field, within, do_actions, now, fired)
  end

  defp process_entry(_build, _ast, _entry, _now, fired), do: fired

  # The rows of a bare top-level state key, or [] for anything that is not a
  # list of records.
  #
  # READ IT THE WAY THE PAGE READS IT, or the reminder is dead in exactly the
  # window that matters. Two traps, both hit on a fresh clone:
  #
  #   * There is NO app_state row until something writes one. A template clone
  #     inserts the build and never seeds the Store, so the stored value is
  #     absent and the rows live only in the AST's own `state` seed. Same
  #     fallback the page snapshot uses: stored || ast["state"] — through
  #     SeedDates, because a baked seed's dates are macros ("$today+3d@18:00")
  #     until a join expands them, and parse_dt reads none of that grammar.
  #   * A `due` may point at a DERIVED key ("the jobs still to do"), which is
  #     the correct spelling — nobody wants a nag for a job already done — and
  #     derived keys are computed, never stored. recompute_derived materializes
  #     them over whichever base we got.
  #
  # get_raw, not get: app state is arbitrary user data and String.to_atom on
  # its keys is an atom-table risk (the same reason StateServer reads it raw).
  # The base (internal) surface, to match what sync_reminders indexed.
  defp state_rows(build_id, key, ast) do
    base = Autogenesis.Audiences.base(ast)

    seed =
      case Sandbox.Store.get_raw(build_id, "app_state", nil) do
        stored when is_map(stored) -> stored
        # Same anchor the mount uses, or $event_date here would resolve to a
        # different day than the one the page is actually holding. This branch
        # only runs before a build has any stored state, so the read is rare.
        _ ->
          Autogenesis.SeedDates.expand(
            Map.get(base, "state", %{}),
            Autogenesis.Occurrence.next(Sandbox.get_build!(build_id))
          )
      end

    case Map.get(ActionExecutor.recompute_derived(seed, base), key) do
      rows when is_list(rows) -> rows
      _ -> []
    end
  rescue
    _ -> []
  end

  # ONE firing rule for both, so a reminder cannot behave differently depending
  # on where its rows are stored. A row with no "id" is skipped rather than
  # fired: without one there is nothing to dedup on, and a reminder that
  # re-sends every five minutes is worse than one that never sends.
  defp fire_due_rows(rows, build, ast, idx, field, within, do_actions, now, fired) do
    # The organizer's offset, read once for the rows (a zoneless time is their
    # clock – parse_dt/2), not once per row on every sweep.
    offset = if rows == [], do: 0, else: Autogenesis.EventFacts.owner_minutes(build.id)

    Enum.reduce(rows, fired, fn r, acc ->
      with true <- is_map(r),
           id when not is_nil(id) <- Map.get(r, "id"),
           key <- "#{idx}:#{id}",
           false <- MapSet.member?(acc, key),
           dt when not is_nil(dt) <- parse_dt(Map.get(r, field), offset),
           diff <- DateTime.diff(dt, now, :minute),
           true <- diff >= 0 and diff <= within do
        run_do(build, ast, do_actions, r)
        MapSet.put(acc, key)
      else
        _ -> acc
      end
    end)
  end

  # Run the trigger's do-actions as a sequence, with the record as payload, in
  # the per-build writer (so it can't clobber a concurrent user action).
  defp run_do(build, ast, do_actions, record) do
    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "ast" => ast,
      "source" => "reminder",
      # Don't recursively fire other triggers while delivering a reminder.
      "suppress_triggers" => true,
      # Trusted automation context — authorizes notify_all/notify_contact.
      "automation" => true
    }

    result =
      Autogenesis.Builds.StateServer.update(build.id, fn stored ->
        base = if map_size(stored) > 0, do: stored, else: %{}
        action = %{"type" => "sequence", "steps" => do_actions, "payload" => record}
        {ns, _effects} = ActionExecutor.execute(action, base, context)
        {ns, _locals} = ActionExecutor.split_local_writes(ns)
        {ns, ns}
      end)

    # The actions ran in the StateServer and may have changed this build's
    # state or rows; the next entry of this build must read them fresh.
    build_id = build.id
    Autogenesis.ReadScope.forget_where(&match?({_, ^build_id, _} , &1))
    Autogenesis.ReadScope.forget_where(&match?({:collection, ^build_id, _, _}, &1))

    case result do
      {:ok, new_state} ->
        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_#{build.id}",
          {:state_updated, new_state}
        )

        # History log when the reminder's effect didn't itself notify.
        notify? = Enum.any?(do_actions, &(is_map(&1) and &1["type"] == "notify"))

        unless notify? do
          first = Enum.find(do_actions, &is_map/1)
          desc = (first && Autogenesis.Automations.describe_action(first)) || "Reminder fired"
          Autogenesis.Notifications.log_automation(build.id, build.owner_id, "⚡ #{desc}")
        end

        Autogenesis.AutomationLog.record("reminder_fire", %{
          build_id: build.id,
          user_id: build.owner_id,
          detail: %{"record_id" => is_map(record) && record["id"]}
        })

      {:error, reason} ->
        Autogenesis.AutomationLog.record("reminder_fire", %{
          build_id: build.id,
          user_id: build.owner_id,
          ok: false,
          detail: %{"error" => inspect(reason) |> String.slice(0, 250)}
        })

        Logger.error("ReminderSweeper: do-actions failed for build #{build.id}: #{inspect(reason)}")
    end
  rescue
    e ->
      Logger.error("ReminderSweeper: do-actions crashed for build #{build.id}: #{Exception.message(e)}")
  end

  # The stored "reminder_fired" value (from the batch read) as a set.
  defp fired_set(%{"keys" => list}) when is_list(list), do: MapSet.new(list)
  defp fired_set(_), do: MapSet.new()

  # Accept full ISO-8601 datetimes, plain dates (assumed 9am UTC — a sensible
  # "morning of" for due dates), or epoch millis/seconds.
  # A TIME WITH NO ZONE IS THE ORGANIZER'S CLOCK (walk, Journey 35). A seed
  # date ("$today+3d@18:00") expands to "2026-10-07T18:00:00" – a wall-clock
  # time with no offset – and the Meal Train stores every cook's night that
  # way. This read only zoned times and bare dates, so every one of those rows
  # was "no date" and "Tomorrow is your night to cook" never went to anyone.
  # Read as local time on the organizer's last-seen offset ("owner_tz", the
  # one the schedule runner anchors on), else UTC.
  defp parse_dt(v, offset_min) when is_binary(v) do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _} ->
        dt

      _ ->
        case NaiveDateTime.from_iso8601(v) do
          {:ok, n} ->
            n |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(-offset_min * 60, :second)

          _ ->
            case Date.from_iso8601(v) do
              {:ok, d} -> DateTime.new!(d, ~T[09:00:00], "Etc/UTC")
              _ -> nil
            end
        end
    end
  end

  defp parse_dt(v, _offset_min) when is_integer(v) do
    # Heuristic: > 1e12 is millis, else seconds.
    if v > 1_000_000_000_000, do: DateTime.from_unix!(v, :millisecond), else: DateTime.from_unix!(v)
  end

  defp parse_dt(_, _), do: nil
end
