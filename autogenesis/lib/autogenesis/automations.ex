defmodule Autogenesis.Automations do
  @moduledoc """
  User-facing management of an app's IN-APP automations — the `scheduled_actions`
  (cadence-based) and date-based `due` triggers (reminders) that the LLM bakes
  into an AST at BUILD time and that the ScheduleRunner / ReminderSweeper run
  server-side thereafter.

  Those automations are authored once, in natural language, by the build model;
  but a user living in the app needs to PAUSE one or RETIME it without re-prompting
  ("stop the daily nudge", "remind me weekly, not daily"). This module is that
  structured control surface. It is deliberately NOT LLM-backed: in-app automation
  management is a form, not a conversation.

  Persistence rides on the same Store rows the workers already read:

    * "schedules" → %{"entries" => [%{id, action_id, every_minutes, last_run_at,
                       "enabled" => bool, "every_minutes_override" => int|nil}]}
    * "reminders" → %{"entries" => [%{idx, collection, field, within_minutes, do,
                       "enabled" => bool, "within_minutes_override" => int|nil}]}

  `Builds.sync_*` preserves `enabled` and the `*_override` keys across re-syncs
  (evolve / version switch / template clone), so a user's pause/retime survives an
  app change the same way `last_run_at` does. The effective cadence the workers act
  on is `override || ast_value`.
  """

  alias Autogenesis.Sandbox

  # Cadence bounds mirror ScheduleValidator: 15 min .. 1 week.
  @min_minutes 15
  @max_minutes 10_080

  @doc """
  Return the app's automations, enriched with human-readable summaries for the
  management UI. Shape: %{"scheduled" => [...], "reminders" => [...]}.
  """
  def list(build_id) do
    ast = load_ast(build_id)

    %{
      "scheduled" => list_scheduled(build_id, ast),
      "reminders" => list_reminders(build_id, ast),
      "conditions" => list_conditions(build_id, ast),
      "once" => list_once(build_id, ast)
    }
  end

  # Pending one-shot reminders (schedule_once / "remind me in 2h"). They live in
  # the Store's "deferred" key and the ScheduleRunner drops them after firing —
  # so listing them shows the user "yes, it's queued" without them wondering.
  defp list_once(build_id, ast) do
    build_id
    |> stored_entries("deferred")
    |> Enum.map(fn e ->
      node = once_node(e, ast)
      first = node |> List.wrap() |> Enum.find(&is_map/1)

      %{
        "kind" => "once",
        "id" => e["id"],
        # A deferred run's caller is the owner (ScheduleRunner sets it), so an
        # unaddressed notify in one is the host's own mail.
        "audience" => Atom.to_string(audience_of(node, :you)),
        "summary" => (first && describe_action(first)) || "Reminder",
        "fire_at" => e["fire_at"],
        "fires_label" => fires_label(e["fire_at"]),
        # When it was SET, for feed ordering.
        "created_at" => e["created_at"],
        # For the "refresh" (re-arm) affordance on the Notifications screen.
        "delay_minutes" => e["delay_minutes"],
        "message" => first && first["message"],
        "channels" => (first && first["channels"]) || ["in_app"]
      }
      |> Map.merge(authorship(e))
    end)
  end

  # AUTOMATIONS: who made it. The automation router stamps what it writes
  # because the host asked ("by" => "host", and their sentence as "asked");
  # everything else on the page came with it when it was built.
  defp authorship(src) when is_map(src) do
    %{
      "by" => if(src["by"] == "host", do: "host", else: "page"),
      "asked" => src["asked"]
    }
  end

  defp authorship(_), do: %{"by" => "page", "asked" => nil}

  # What a queued one-off will actually run: its inline steps, or the action it
  # named. Resolved against the tree so the row can say who hears it.
  defp once_node(%{"do" => steps}, _ast) when is_list(steps) and steps != [], do: steps

  defp once_node(%{"action_id" => id}, ast) when is_binary(id) do
    case get_in(ast, ["actions", id]) do
      %{} = action -> action
      _ -> nil
    end
  end

  defp once_node(_, _), do: nil

  defp fires_label(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} ->
        mins = DateTime.diff(dt, DateTime.utc_now(), :minute)
        if mins <= 0, do: "any moment now", else: "in " <> once_eta(mins)

      _ ->
        ""
    end
  end

  defp fires_label(_), do: ""

  defp once_eta(m) do
    cond do
      m >= 1440 -> plural(div(m, 1440), "day")
      m >= 60 -> plural(div(m, 60), "hour")
      true -> plural(max(m, 1), "minute")
    end
  end

  @doc "Cancel a pending one-shot reminder (remove its deferred entry)."
  def cancel_once(build_id, id) do
    entries = stored_entries(build_id, "deferred")
    {kept, removed} = Enum.split_with(entries, fn e -> to_string(e["id"]) != to_string(id) end)

    if removed == [] do
      {:error, :not_found}
    else
      Sandbox.Store.put(build_id, "deferred", %{"entries" => kept})
      {:ok, list(build_id)}
    end
  end

  # A soft-deleted automation carries "removed" => true. It's disabled so it
  # never fires, and hidden here so it disappears from the management UI — yet
  # the flag survives AST re-syncs, so it stays gone.
  defp removed?(e), do: Map.get(e, "removed", false) == true

  defp list_scheduled(build_id, ast) do
    build_id
    |> stored_entries("schedules")
    |> Enum.reject(&removed?/1)
    |> Enum.map(fn e ->
      base = e["every_minutes"]
      eff = e["every_minutes_override"] || base
      at = e["at_minute"]
      time_mode? = is_integer(at)

      %{
        "kind" => "scheduled",
        "id" => e["id"],
        "action_id" => e["action_id"],
        "enabled" => Map.get(e, "enabled", true),
        # Mode tells the UI which control to show.
        "mode" => if(time_mode?, do: "time", else: "interval"),
        "every_minutes" => eff,
        "default_minutes" => base,
        "at_minute" => at,
        "tz_offset" => e["tz_offset"] || 0,
        "days" => e["days"],
        "summary" => scheduled_summary(ast, e["action_id"]),
        # A worker runs this as the owner, so an unaddressed notify is the
        # host's own mail rather than a guest's.
        "audience" => Atom.to_string(audience_of(get_in(ast, ["actions", to_string(e["action_id"])]), :you)),
        "cadence_label" =>
          if(time_mode?, do: time_label(at, e["days"]), else: cadence_label(eff)),
        "last_run_at" => e["last_run_at"],
        "created_at" => e["created_at"]
      }
      |> Map.merge(authorship(Enum.find(List.wrap(ast["scheduled_actions"]), &(is_map(&1) and to_string(&1["id"]) == to_string(e["id"])))))
    end)
  end

  defp list_reminders(build_id, ast) do
    build_id
    |> stored_entries("reminders")
    |> Enum.reject(&removed?/1)
    |> Enum.map(fn e ->
      base = e["within_minutes"] || 1440
      eff = e["within_minutes_override"] || base

      %{
        "kind" => "reminder",
        "id" => to_string(e["idx"]),
        "collection" => e["collection"],
        "field" => e["field"],
        "enabled" => Map.get(e, "enabled", true),
        "within_minutes" => eff,
        "default_minutes" => base,
        "summary" => reminder_summary(e),
        "audience" => Atom.to_string(audience_of(e["do"], :you)),
        "lead_label" => lead_label(eff),
        "created_at" => e["created_at"]
      }
      |> Map.merge(authorship(trigger_at(ast, e["idx"])))
    end)
  end

  defp trigger_at(ast, idx) when is_integer(idx) do
    case Map.get(ast, "triggers") do
      list when is_list(list) -> Enum.at(list, idx)
      _ -> nil
    end
  end

  defp trigger_at(_, _), do: nil

  @doc """
  PLAY-IT-THROUGH-PLAN §3.2.6 — WHEN THE PAGE'S OWN SCHEDULES WILL FIRE between
  two moments, read off the same Store rows and the same clock rule the
  ScheduleRunner uses (`due?/2`: local = UTC + the entry's `tz_offset`, the
  owner's last-seen offset when the entry has none, `days` as ISO weekdays).

  `[%{id:, at: DateTime, summary:, audience:, message:}]`. Clock-aligned
  entries fire once a day on their days; an interval entry is listed only at a
  day or more apart – anything tighter is a timer, not a message a host plans
  around, and a replay drawing forty dots for it would be noise. Paused or
  removed entries are left out, the same reasons the runner skips them.
  One-offs (`schedule_once`) are listed at their `fire_at`.
  """
  def fires_between(build_id, %DateTime{} = from, %DateTime{} = to) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    ast = load_ast(build)

    owner_offset =
      case Sandbox.Store.get_raw(build_id, "owner_tz", nil) do
        %{"minutes" => n} when is_integer(n) and n >= -840 and n <= 840 -> n
        _ -> 0
      end

    scheduled =
      build_id
      |> stored_entries("schedules")
      |> Enum.reject(&(removed?(&1) or &1["enabled"] == false))
      |> Enum.group_by(&(&1["surface"] || "internal"))
      |> Enum.flat_map(fn {surface, entries} ->
        tree = Autogenesis.Audiences.tree_for_namespace(ast, surface)
        key = if surface == "internal", do: "app_state", else: "app_state:" <> surface
        state = Sandbox.Store.get_raw(build_id, key, %{})
        state = if map_size(state) > 0, do: state, else: tree["state"] || %{}
        context = Autogenesis.Workers.ScheduleRunner.schedule_context(build, tree, surface, owner_offset)

        for e <- entries, at <- schedule_times(e, from, to, owner_offset),
            fire = projected_fire(e, tree, state, context, at, e["tz_offset"] || owner_offset),
            fire != nil, do: fire
      end)

    live = live_state(build_id, ast)

    once =
      build_id
      |> list_once(ast)
      |> Enum.flat_map(fn e ->
        case e["fire_at"] && DateTime.from_iso8601(e["fire_at"]) do
          {:ok, at, _} ->
            if DateTime.compare(at, from) != :lt and DateTime.compare(at, to) != :gt,
              do: [once_fire(e, at, live)],
              else: []

          _ ->
            []
        end
      end)

    Enum.sort_by(scheduled ++ once, & &1.at, DateTime)
  rescue
    _ -> []
  end

  def fires_between(_, _, _), do: []

  defp projected_fire(entry, tree, state, context, at, offset) do
    Autogenesis.ActionExecutor.Dates.at(at, fn ->
      context = Map.put(context, "caller_tz_offset", offset)
      live = state |> Map.put("$context", context) |> Autogenesis.ActionExecutor.recompute_derived(tree)

      if Autogenesis.ActionExecutor.condition_matches?(entry["only_if"], live) do
        action = get_in(tree, ["actions", to_string(entry["action_id"])])
        message = filled(notify_message(action, live), live)
        summary = if is_binary(message), do: humanize_message(message), else: scheduled_summary(tree, entry["action_id"])
        %{id: "auto:scheduled:#{entry["id"]}", at: at, summary: summary,
          audience: Atom.to_string(audience_of(action, :you)), message: message}
      end
    end)
  end

  defp schedule_times(%{"at_minute" => at} = e, from, to, owner_offset) when is_integer(at) do
    offset = if is_integer(e["tz_offset"]), do: e["tz_offset"], else: owner_offset
    first = from |> DateTime.add(offset * 60, :second) |> DateTime.to_date()
    last = to |> DateTime.add(offset * 60, :second) |> DateTime.to_date()

    for d <- Date.range(first, last),
        match?(list when not is_list(list) or list == [], e["days"]) or Date.day_of_week(d) in e["days"],
        utc = DateTime.new!(d, Time.new!(div(at, 60), rem(at, 60), 0)) |> DateTime.add(-offset * 60, :second),
        DateTime.compare(utc, from) != :lt and DateTime.compare(utc, to) != :gt,
        do: utc
  end

  defp schedule_times(%{"every_minutes" => mins} = e, from, to, _owner_offset) when is_integer(mins) do
    every = if is_integer(e["every_minutes_override"]) and e["every_minutes_override"] > 0, do: e["every_minutes_override"], else: mins

    if every < 1440 do
      []
    else
      start =
        case e["last_run_at"] && DateTime.from_iso8601(to_string(e["last_run_at"])) do
          {:ok, last, _} -> DateTime.add(last, every * 60, :second)
          _ -> from
        end

      start = if DateTime.compare(start, from) == :lt, do: from, else: start

      start
      |> Stream.iterate(&DateTime.add(&1, every * 60, :second))
      |> Enum.take_while(&(DateTime.compare(&1, to) != :gt))
      |> Enum.take(60)
      |> Enum.map(&DateTime.truncate(&1, :second))
    end
  end

  defp schedule_times(_, _, _, _), do: []

  # The words a scheduled action sends, when it sends any.
  defp notify_message(%{"type" => t, "message" => m}, _) when t in ["notify", "notify_all"] and is_binary(m), do: m

  defp notify_message(%{"type" => "sequence", "steps" => steps}, state),
    do: Enum.find_value(steps, &notify_message(&1, state))

  defp notify_message(%{"type" => "conditional", "condition" => expr} = node, state) do
    branch = if Autogenesis.ActionExecutor.condition_matches?(expr, state), do: "on_true", else: "on_false"
    Enum.find_value(List.wrap(node[branch]), &notify_message(&1, state))
  end

  defp notify_message(_, _), do: nil

  defp live_state(build_id, ast) do
    state = Sandbox.Store.get_raw(build_id, "app_state", nil) || Map.get(ast, "state") || %{}
    Autogenesis.ActionExecutor.Values.recompute_derived_keys(state, ast)
  rescue
    _ -> %{}
  end

  defp filled(m, live) when is_binary(m) do
    if String.contains?(m, "$"), do: Autogenesis.ActionExecutor.inject_text(m, live), else: m
  rescue
    _ -> m
  end

  defp filled(m, _live), do: m

  # A one-off ("remind me Friday …") is filled the same way as a schedule, and
  # its line follows the filled words (the review of Journey 35).
  defp once_fire(e, at, live) do
    message = filled(e["message"], live)
    summary = if is_binary(message) and message != e["message"], do: humanize_message(message), else: e["summary"]
    %{id: "auto:once:#{e["id"]}", at: DateTime.truncate(at, :second), summary: summary, audience: e["audience"], message: message}
  end

  @doc "Pause/resume a single automation."
  def set_enabled(build_id, kind, id, enabled) when is_boolean(enabled) do
    if kind == "condition" do
      set_condition_enabled(build_id, id, enabled)
    else
      update_entry(build_id, kind, id, fn e -> Map.put(e, "enabled", enabled) end)
    end
  end

  @doc """
  Delete a single automation.

  Scheduled actions, date reminders, and conditions are derived from the app's
  AST and re-synced on every build/evolve, so they are SOFT-deleted: we mark the
  entry `"removed" => true` and disable it. That makes it stop firing (the
  runners skip disabled entries) and hides it from the management lists, while
  surviving AST re-syncs (sync preserves the flag). One-off reminders live only
  at runtime ("deferred" store) and are hard-removed via cancel_once.
  """
  def delete(build_id, kind, id) do
    # A page change it carried is filed apart (AutomationEdit); it goes too,
    # or the desk would go on naming an edit nothing can make any more.
    edits = edit_ids(build_id, to_string(kind), to_string(id))

    result =
      case to_string(kind) do
        "once" -> cancel_once(build_id, id)
        "condition" -> remove_condition(build_id, id)
        k when k in ["scheduled", "reminder"] -> soft_delete_entry(build_id, k, id)
        _ -> {:error, "Unknown automation type"}
      end

    if match?({:ok, _}, result), do: Enum.each(edits, &Autogenesis.AutomationEdit.forget(build_id, &1))
    result
  end

  defp edit_ids(build_id, kind, id) do
    case test_actions(build_id, kind, id) do
      {:ok, actions} -> for %{"type" => "page_edit", "edit_id" => e} <- List.wrap(actions), is_binary(e), do: e
      _ -> []
    end
  rescue
    _ -> []
  end

  defp soft_delete_entry(build_id, kind, id) do
    update_entry(build_id, kind, id, fn e ->
      e |> Map.put("removed", true) |> Map.put("enabled", false)
    end)
  end

  @doc """
  Retime an automation. For scheduled actions this sets `every_minutes_override`
  (how often it runs); for reminders it sets `within_minutes_override` (how far
  ahead of the date it fires). Clamped to [15 min, 1 week].
  """
  def set_cadence(build_id, kind, id, minutes) when is_integer(minutes) do
    clamped = minutes |> max(@min_minutes) |> min(@max_minutes)

    if kind == "reminder" do
      update_entry(build_id, kind, id, fn e ->
        Map.put(e, "within_minutes_override", clamped)
      end)
    else
      # Switching a scheduled action to interval mode clears any time-of-day.
      update_entry(build_id, kind, id, fn e ->
        e
        |> Map.put("every_minutes_override", clamped)
        |> Map.drop(["at_minute", "tz_offset", "days"])
      end)
    end
  end

  @doc """
  Put a scheduled action on a clock-aligned daily time. `at_minute` is minutes
  since LOCAL midnight (0..1439); `tz_offset` is the client's UTC offset in
  minutes; `days` is an optional list of ISO weekdays (1=Mon..7=Sun, nil=every
  day). Switches the entry to time mode (clears interval override).
  """
  def set_time_of_day(build_id, id, at_minute, tz_offset, days)
      when is_integer(at_minute) and is_integer(tz_offset) do
    at = at_minute |> max(0) |> min(1439)
    clean_days = sanitize_days(days)

    update_entry(build_id, "scheduled", id, fn e ->
      e
      |> Map.put("at_minute", at)
      |> Map.put("tz_offset", tz_offset)
      |> Map.put("days", clean_days)
      |> Map.delete("every_minutes_override")
    end)
  end

  defp sanitize_days(days) when is_list(days) do
    valid = days |> Enum.filter(&(is_integer(&1) and &1 >= 1 and &1 <= 7)) |> Enum.uniq()
    if valid == [], do: nil, else: valid
  end

  defp sanitize_days(_), do: nil

  # --- internals ----------------------------------------------------------

  defp update_entry(build_id, kind, id, fun) do
    store_key = store_key(kind)
    entries = stored_entries(build_id, store_key)
    id_key = id_key(kind)

    {updated, found?} =
      Enum.map_reduce(entries, false, fn e, acc ->
        if to_string(e[id_key]) == to_string(id) do
          {fun.(e), true}
        else
          {e, acc}
        end
      end)

    if found? do
      Sandbox.Store.put(build_id, store_key, %{"entries" => updated})
      {:ok, list(build_id)}
    else
      {:error, :not_found}
    end
  end

  defp store_key("reminder"), do: "reminders"
  defp store_key("condition"), do: "conditions"
  defp store_key(_), do: "schedules"

  defp id_key("reminder"), do: "idx"
  defp id_key("condition"), do: "idx"
  defp id_key(_), do: "id"

  # Conditions are defined in the app's AST ("triggers"). The "conditions" store
  # holds per-trigger overrides (keyed by trigger index): enabled state and the
  # soft-delete "removed" flag. We merge AST + overrides here, dropping any that
  # were removed.
  defp list_conditions(build_id, ast) do
    overrides = condition_overrides(build_id)

    triggers =
      case Map.get(ast, "triggers") do
        list when is_list(list) -> list
        _ -> []
      end

    triggers
    |> Enum.with_index()
    |> Enum.flat_map(fn {trig, idx} -> list_condition_entry(trig, idx, overrides) end)
  end

  # A trigger fires on a threshold ("when"), on any change to a value
  # ("on_change"), or when a record field hits a target ("becomes"). ALL of them
  # run, so all must appear in the config list — previously only "when" triggers
  # were surfaced, so on_change / becomes automations fired invisibly.
  defp list_condition_entry(trig, idx, overrides) when is_map(trig) do
    prev = Map.get(overrides, to_string(idx), %{})
    do_actions = trig["do"]
    first = if is_list(do_actions), do: Enum.find(do_actions, &is_map/1), else: nil

    base = %{
      "kind" => "condition",
      "id" => to_string(idx),
      "idx" => idx,
      "enabled" => Map.get(prev, "enabled", true),
      # A trigger whose ONLY effect is a notify is an ALERT; one that changes
      # the app is an AUTOMATION. Same AST primitive, told apart by the effect.
      "is_alert" => alert_trigger?(do_actions),
      # A trigger fires on whoever's tap moved the data, who may be a guest —
      # so an unaddressed notify here can speak to one.
      "audience" => Atom.to_string(audience_of(do_actions, :guests)),
      # Per-trigger delivery. Lives in the override (not the AST) because it is
      # a per-owner preference, not app structure — so it survives re-generation
      # the same way enabled/removed do. in_app is always implied.
      "channels" => normalize_channels(Map.get(prev, "channels")),
      # Evidence it works. An automation you can't see running is one you
      # don't believe in — and until now a trigger left no trace at all
      # between firing and the notification landing somewhere else.
      "last_fired_at" => prev["last_fired_at"],
      "fire_count" => prev["fire_count"] || 0,
      # Every effect in plain language, not just the first — the edit sheet
      # shows the user what this alert actually does today.
      "effects" => describe_actions(do_actions),
      "created_at" => trig["created_at"]
    }
    |> Map.merge(authorship(trig))

    cond do
      removed?(prev) ->
        []

      not (is_list(do_actions) and do_actions != []) ->
        []

      is_binary(trig["when"]) ->
        # An edited threshold lives in the override's "when"; fall back to the
        # AST's original expression.
        effective_expr =
          case prev["when"] do
            w when is_binary(w) and w != "" -> w
            _ -> trig["when"]
          end

        parsed = parse_condition(effective_expr)

        [
          Map.merge(base, %{
            "condition_label" => humanize_condition(effective_expr),
            "summary" => (first && describe_action(first)) || "Condition automation",
            "condition_field" => parsed && parsed.field,
            "condition_op" => parsed && parsed.op,
            "condition_value" => parsed && parsed.value,
            "editable" => parsed != nil
          })
        ]

      is_binary(trig["on_change"]) ->
        key = trig["on_change"] |> to_string() |> String.replace_prefix("$state.", "")

        [
          Map.merge(base, %{
            "condition_label" => "#{plain(key)} changes",
            "summary" => (first && describe_action(first)) || "When it changes",
            "editable" => false
          })
        ]

      Map.has_key?(trig, "becomes") ->
        coll = trig["collection"] || "a record"
        fld = trig["field"] || "a field"

        [
          Map.merge(base, %{
            # PLAIN WORDS, not the tree's path. This line is read by a host on
            # the desk ("when orders status becomes ready"), and "orders.status"
            # is the shape of the data rather than a sentence about their event.
            "condition_label" => "#{plain(coll)} #{plain(fld)} becomes #{plain(to_string(trig["becomes"]))}",
            "summary" => (first && describe_action(first)) || "When a record changes",
            "editable" => false
          })
        ]

      true ->
        []
    end
  end

  defp list_condition_entry(_trig, _idx, _overrides), do: []

  # True when every action a trigger runs is just a notification (no app change).
  defp alert_trigger?(do_actions) when is_list(do_actions) do
    acts = Enum.filter(do_actions, &is_map/1)
    acts != [] and
      Enum.all?(acts, &(&1["type"] in ["notify", "notify_all", "notify_contact"]))
  end

  defp alert_trigger?(_), do: false

  @doc """
  Stamp a trigger's fire onto its override entry (time + running count).

  Best-effort and never raises: observability must not be able to break the
  automation it observes. Unlike `set_channels/4` this does NOT go through
  `upsert_condition_override/3`'s AST check — the trigger demonstrably exists,
  it just fired.
  """
  def note_condition_fired(build_id, idx) when is_integer(build_id) do
    key = to_string(idx)
    overrides = condition_overrides(build_id)
    prev = Map.get(overrides, key, %{"idx" => ensure_int(idx)})

    updated =
      prev
      |> Map.put("idx", ensure_int(idx))
      |> Map.put("last_fired_at", DateTime.utc_now() |> DateTime.to_iso8601())
      |> Map.put("fire_count", (prev["fire_count"] || 0) + 1)

    put_condition_overrides(build_id, Map.put(overrides, key, updated))
    :ok
  rescue
    _ -> :ok
  end

  def note_condition_fired(_build_id, _idx), do: :ok

  @doc """
  Test-fire an automation: deliver its NOTIFICATION to the person asking, and
  nothing else.

  Deliberately not a real run. A trigger's `do` list can insert rows, spend
  balances, or message customers — "let me check this works" must never be the
  thing that emails a customer at 2am. So we pull the notify actions out, render
  their messages against current state, and send those to the tester alone.
  Automations with no notification report that honestly rather than pretending
  to have done something.
  """
  def test_fire(build_id, kind, id, user_id)
      when is_integer(build_id) and is_integer(user_id) do
    with {:ok, actions} <- test_actions(build_id, to_string(kind), to_string(id)),
         messages when messages != [] <- notify_messages(actions) do
      Enum.each(messages, fn message ->
        Autogenesis.Notifications.deliver(
          %{
            id: nil,
            user_id: user_id,
            build_id: build_id,
            channels: ["in_app"],
            display_text: message
          },
          %{
            rule_id: nil,
            origin: :mine,
            user_id: user_id,
            build_id: build_id,
            topic: "app",
            message: message,
            data: %{"test" => true}
          }
        )
      end)

      Autogenesis.AutomationLog.record("run_now", %{
        build_id: build_id,
        user_id: user_id,
        detail: %{"kind" => to_string(kind), "id" => to_string(id), "test" => true}
      })

      {:ok, length(messages)}
    else
      {:error, reason} -> {:error, reason}
      [] -> {:error, "This one doesn't send a notification, so there's nothing to preview."}
      _ -> {:error, "Couldn't test that one."}
    end
  end

  def test_fire(_build_id, _kind, _id, _user_id), do: {:error, "Couldn't test that one."}

  # ── WORDS-PLAN: the words an automation sends ──────────────────────────────
  #
  # An automation the model baked into the page carries its message IN THE
  # TREE (an action's "message", or a trigger's `do`), and nothing could change
  # it short of evolving the page. These two let the host read and rewrite that
  # one string, and nothing else about the automation.
  #
  # Page bindings in a message ("$state.count", "$action_payload.name") are
  # shown to the host as `{count}` / `{name}` and turned back into the binding
  # on save, so a host can move or drop one without ever typing a `$` — which
  # `Words.binding?/1` refuses outright, because a binding is a read.

  @doc """
  The notify messages one automation sends, in the order its actions run:
  `%{n, text, preview, bindings, via, editable, reason}`.
  """
  def messages(build_id, kind, id) when is_integer(build_id) do
    with {:ok, ast} <- decoded_ast(build_id),
         {:ok, path, editable, reason} <- message_root(build_id, ast, to_string(kind), to_string(id)) do
      ast
      |> get_path(path)
      |> notify_locations(path)
      |> Enum.with_index()
      |> Enum.map(fn {{_loc, action}, n} ->
        {text, bindings} = displayable(action["message"])

        %{
          n: n,
          text: text,
          preview: humanize_message(action["message"]),
          bindings: bindings,
          via: if(action["type"] == "notify_all", do: "notify", else: action["type"]),
          editable: editable,
          reason: reason
        }
      end)
    else
      _ -> []
    end
  end

  def messages(_, _, _), do: []

  @doc "Rewrite the `n`th message of one automation. `text` uses `{name}` for its bindings."
  def set_message(build_id, kind, id, n, text) when is_integer(build_id) and is_integer(n) and is_binary(text) do
    build = Sandbox.get_build!(build_id)

    with false <- Autogenesis.Words.binding?(text),
         {:ok, ast} <- decoded_ast(build_id),
         {:ok, path, true, _} <- message_root(build_id, ast, to_string(kind), to_string(id)),
         {loc, action} <- ast |> get_path(path) |> notify_locations(path) |> Enum.at(n) || {:error, :gone},
         {_shown, bindings} = displayable(action["message"]),
         :ok <- Autogenesis.Words.check_braces(text, Enum.map(bindings, &elem(&1, 0))) do
      raw_text = Enum.reduce(bindings, text, fn {name, raw}, acc -> String.replace(acc, "{#{name}}", raw) end)
      next = put_path(ast, loc ++ ["message"], raw_text)
      raw = Jason.encode!(next)

      {:ok, _} = Sandbox.update_build(build, %{raw_code: raw})
      Autogenesis.Builds.sync_schedules(build_id, raw)
      carry_message_into_draft(build_id, loc, action["message"], raw_text)
      :ok
    else
      true -> {:error, Autogenesis.Words.binding_error()}
      {:ok, _path, false, reason} -> {:error, reason}
      {:error, :gone} -> {:error, "That message is no longer part of this event."}
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Couldn't change that message."}
    end
  rescue
    e ->
      require Logger
      Logger.warning("Automations.set_message failed for build #{build_id}: #{Exception.message(e)}")
      {:error, "Couldn't change that message."}
  end

  def set_message(_, _, _, _, _), do: {:error, "Couldn't change that message."}

  defp decoded_ast(build_id) do
    case Sandbox.get_build!(build_id) do
      %{raw_code: raw} when is_binary(raw) and raw not in ["", "bad_code"] -> Jason.decode(raw)
      _ -> {:error, :no_page}
    end
  end

  # Where an automation's actions live in the tree, and whether the host may
  # rewrite them there. A schedule declared on a forked audience surface lives
  # inside that fork; it is listed and tested, but its words are changed by
  # editing that surface, not from here.
  defp message_root(build_id, _ast, "scheduled", id) do
    case Enum.find(stored_entries(build_id, "schedules"), &(to_string(&1["id"]) == id)) do
      %{"action_id" => aid} = e ->
        if (e["surface"] || "internal") == "internal",
          do: {:ok, ["actions", to_string(aid)], true, nil},
          else: {:ok, ["actions", to_string(aid)], false, "This one belongs to another view of the page – change it there."}

      _ ->
        {:error, :gone}
    end
  end

  defp message_root(_build_id, _ast, kind, id) when kind in ["reminder", "condition"] do
    case Integer.parse(id) do
      {idx, ""} -> {:ok, ["triggers", idx, "do"], true, nil}
      _ -> {:error, :gone}
    end
  end

  # UX-AUDIT-10 M1: a notify hanging off an ordinary control. It belongs to no
  # automation — a person's tap causes it — so its home is the action itself,
  # which is where `page_sends/1` found it.
  defp message_root(_build_id, ast, "action", action_id) do
    case split_surface(action_id) do
      {aid, nil} ->
        case get_in(ast, ["actions", aid]) do
          %{} -> {:ok, ["actions", aid], true, nil}
          _ -> {:error, :gone}
        end

      # A FORKED AUDIENCE SURFACE. Read here – a guest on that view receives
      # these, so the host must be able to see them – but changed where that
      # view is edited, the same answer a forked schedule already gives.
      {aid, surface} ->
        case get_in(ast, ["audiences", surface, "actions", aid]) do
          %{} ->
            {:ok, ["audiences", surface, "actions", aid], false,
             "This one belongs to another view of the page – change it there."}

          _ ->
            {:error, :gone}
        end
    end
  end

  defp message_root(_, _, _, _), do: {:error, :gone}

  # Every notify action under a node, with its path. A node is an action map,
  # a list of actions, or a sequence.
  defp notify_locations(%{"type" => t, "message" => m} = action, path)
       when t in ["notify", "notify_all", "notify_contact"] and is_binary(m),
       do: [{path, action}]

  defp notify_locations(%{"type" => "sequence", "steps" => steps}, path) when is_list(steps),
    do: notify_locations(steps, path ++ ["steps"])

  # A CONDITIONAL'S BRANCHES. `on_true` / `on_false` hold inline actions (the
  # corpus has them nested three deep on silent-auction), so a message sent from
  # inside one was in no sheet: `Words` could not find it, and the addressee
  # read as "reaches nobody". The path stays exact – these are real keys – so a
  # rewrite still lands on the right string. The corpus has exactly one such
  # notify today and it goes to the host, which is why nothing had surfaced it;
  # a generated page is where this would have bitten.
  defp notify_locations(%{"type" => "conditional"} = node, path) do
    Enum.flat_map(["on_true", "on_false"], fn branch ->
      case Map.get(node, branch) do
        list when is_list(list) -> notify_locations(list, path ++ [branch])
        %{} = one -> notify_locations(one, path ++ [branch])
        _ -> []
      end
    end)
  end

  defp notify_locations(list, path) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn {a, i} -> notify_locations(a, path ++ [i]) end)
  end

  defp notify_locations(_, _), do: []

  # ── who hears it, and the page's own sends ─────────────────────────────────
  #
  # UX-AUDIT-10 L1: audience was guessed by looking for "remind" / "notify" /
  # "tell" in the row's summary — and for a notify the summary IS the message,
  # so "Bring your swimsuit tomorrow!" read as reaching nobody. The addressee
  # is a fact in the tree; read that instead. One rule, used by every row in
  # "Runs by itself" and by the guest's own list.

  @doc """
  Who hears the notifies under `node` — `:guests`, `:you` or `:nobody`.

  `default` is who an UNADDRESSED notify reaches, which depends on what runs
  it: a worker acts as the owner (`:you`), while a trigger or a control fires
  as whoever tapped, who may be a guest (`:guests`). Widest answer wins — one
  guest-facing line in a sequence makes the whole row guest-facing.
  """
  def audience_of(node, default \\ :you) when default in [:you, :guests] do
    who = node |> notify_locations([]) |> Enum.map(fn {_p, a} -> recipient_of(a, default) end)

    cond do
      :guests in who -> :guests
      :you in who -> :you
      true -> :nobody
    end
  end

  # `notify_all` fans out to the event and `notify_contact` emails somebody off
  # it, so both reach guests by construction. A plain notify reaches whoever
  # `to` names: "$owner" is the host's own mail, anything else is a person on
  # the event, and an unaddressed one goes to whoever acted.
  defp recipient_of(%{"type" => t}, _default) when t in ["notify_all", "notify_contact"], do: :guests
  defp recipient_of(%{"type" => "notify", "to" => "$owner"}, _default), do: :you
  defp recipient_of(%{"type" => "notify", "to" => to}, _default) when is_binary(to) and to != "", do: :guests
  defp recipient_of(%{"type" => "notify"}, default), do: default
  defp recipient_of(_, _), do: :nobody

  @doc """
  The actions on this page that message somebody other than the host, as rows
  for the words sheet: `%{"id", "action_id", "title", "detail", "count"}`.

  UX-AUDIT-10 M1. These sentences are the model's, they go out under the
  host's event's name, and until they were listed here nothing in the product
  drew them — not the page, not edit mode, not "Runs by itself" — so the first
  person to read one was the guest it arrived on.

  Two exclusions, both so the list means something. A message to `$owner` is
  the host's own mail. An action a SCHEDULE already runs is listed as
  `auto:scheduled:<id>`, and the same sentence under two ids is two places to
  change it and one of them wrong.
  """
  def page_sends(build_id) when is_integer(build_id) do
    with {:ok, ast} <- decoded_ast(build_id) do
      scheduled =
        build_id
        |> stored_entries("schedules")
        |> Enum.reject(&removed?/1)
        |> MapSet.new(&to_string(&1["action_id"]))

      # The base tree, then each forked audience surface. A fork is a complete
      # AST of its own, so its actions are its own – and it is the view LINK
      # GUESTS see, which makes its sends the last ones that should be missing
      # from a list of what guests receive.
      trees =
        [{nil, Autogenesis.Audiences.base(ast)}] ++
          (ast |> Autogenesis.Audiences.forks() |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(fn {s, t} -> {s, t} end))

      Enum.flat_map(trees, fn {surface, tree} -> sends_in(tree, surface, scheduled) end)
    else
      _ -> []
    end
  rescue
    e ->
      require Logger
      Logger.warning("Automations.page_sends failed for build #{build_id}: #{Exception.message(e)}")
      []
  end

  def page_sends(_), do: []

  # One surface's tap-sends. `surface` is nil for the base tree; on a fork it
  # rides the row id after an "@" – a separator an action id never contains,
  # and one `Words`' own `id:kind:auto_id:n` split cannot trip over the way a
  # second colon would.
  defp sends_in(tree, surface, scheduled) do
    case Map.get(tree, "actions") do
      %{} = actions ->
        labels = control_labels(tree)
        root = if surface, do: ["audiences", surface, "actions"], else: ["actions"]

        actions
        |> Enum.sort_by(fn {id, _} -> id end)
        |> Enum.flat_map(fn {action_id, node} ->
          sends =
            node
            |> notify_locations(root ++ [action_id])
            |> Enum.reject(fn {_p, a} -> recipient_of(a, :guests) == :you end)

          # A schedule's action is `auto:scheduled:<id>` already. Schedules
          # declared ON a fork carry their own surface, so this only skips the
          # base tree's.
          dup? = is_nil(surface) and MapSet.member?(scheduled, to_string(action_id))

          if sends == [] or dup? do
            []
          else
            label = Map.get(labels, to_string(action_id))
            id = if surface, do: "#{action_id}@#{surface}", else: to_string(action_id)

            [
              %{
                "id" => "auto:action:" <> id,
                "action_id" => to_string(action_id),
                "surface" => surface,
                "title" => label || humanize_id(action_id),
                "detail" => send_detail(sends, label, surface),
                "count" => length(sends)
              }
            ]
          end
        end)

      _ ->
        []
    end
  end

  # `<action_id>@<surface>`, or a bare action id on the base tree.
  defp split_surface(id) do
    case String.split(to_string(id), "@", parts: 2) do
      [aid, surface] when surface != "" -> {aid, surface}
      _ -> {to_string(id), nil}
    end
  end

  # The control's own words, so the host reads "When somebody taps Put it up"
  # rather than an action id. ONE walk for the whole tree — a walk per action
  # is the shape that starts costing something on a big page.
  defp control_labels(ast), do: collect_controls(ast, %{})

  defp collect_controls(%{"action_id" => id} = node, acc) when is_binary(id) do
    label =
      [node["label"], node["text"], node["title"], get_in(node, ["props", "label"]), get_in(node, ["props", "text"])]
      |> Enum.find(&(is_binary(&1) and String.trim(&1) != "" and not String.contains?(&1, "$")))

    acc = if label && not Map.has_key?(acc, id), do: Map.put(acc, id, String.trim(label)), else: acc
    Enum.reduce(Map.values(node), acc, &collect_controls/2)
  end

  defp collect_controls(node, acc) when is_map(node), do: Enum.reduce(Map.values(node), acc, &collect_controls/2)
  defp collect_controls(node, acc) when is_list(node), do: Enum.reduce(node, acc, &collect_controls/2)
  defp collect_controls(_, acc), do: acc

  @doc """
  Can anything on this page message a guest at all? The guest's own "what will
  reach me" asks this (UX-AUDIT-10 M2).

  AST ONLY – no store reads, no override merge, no per-row work. It runs on
  every guest's join, and the question it answers is about the page's shape,
  which the tree already holds. A paused trigger still counts: the host can
  resume it, and a list that flickers with a switch the reader cannot see is
  worse than a list that is steady and true.
  """
  def page_speaks_to_guests?(build_id) when is_integer(build_id) do
    case decoded_ast(build_id) do
      {:ok, ast} ->
        # The base tree AND every forked surface – a link guest is often
        # reading the fork, so asking only the base would answer this for a
        # page they are not looking at.
        [Autogenesis.Audiences.base(ast) | Map.values(Autogenesis.Audiences.forks(ast))]
        |> Enum.filter(&is_map/1)
        |> Enum.flat_map(fn tree ->
          actions = tree |> Map.get("actions", %{}) |> then(&if(is_map(&1), do: Map.values(&1), else: []))
          triggers = tree |> Map.get("triggers", []) |> List.wrap() |> Enum.map(&Map.get(&1, "do"))
          actions ++ triggers
        end)
        |> Enum.any?(&(audience_of(&1, :guests) == :guests))

      _ ->
        false
    end
  rescue
    _ -> false
  end

  def page_speaks_to_guests?(_), do: false

  defp send_detail(sends, label, surface \\ nil) do
    email? = Enum.any?(sends, fn {_p, a} -> a["type"] == "notify_contact" end)
    who = if label, do: tapped(label), else: "when somebody uses it"
    count = if length(sends) == 1, do: "One message", else: "#{length(sends)} messages"

    [
      "#{count}, #{who}",
      if(email?, do: " – including one by email", else: ""),
      ".",
      # WHERE IT LIVES. A fork is the view link guests see, and a host who taps
      # into one should not find a sheet they cannot type in with no reason on
      # the row for it.
      if(surface, do: " On the #{surface} view of your page.", else: "")
    ]
    |> Enum.join()
  end

  # A control's words inside a sentence, in the house's quotes – without them
  # "when somebody taps Turn it down" reads as one run-on clause.
  defp tapped(label), do: "when somebody taps “#{label}”"

  # An id as words, lowercase, for the middle of a sentence. `humanize_id/1`
  # capitalizes because it is usually a title; this is the same name inside a
  # line a host reads as prose.
  defp plain(id) when is_binary(id), do: id |> humanize_id() |> String.downcase()
  defp plain(other), do: to_string(other)

  # `{name}` for each binding, named by its last segment and made unique.
  @doc false
  def displayable(message) when is_binary(message) do
    ~r/\$[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z0-9_$]+)*/
    |> Regex.scan(message)
    |> List.flatten()
    |> Enum.uniq()
    |> Enum.reduce({message, []}, fn raw, {text, acc} ->
      base = raw |> String.split(".") |> List.last() |> String.trim_leading("$")
      taken = Enum.map(acc, &elem(&1, 0))
      name = unique_name(base, taken, 1)
      {String.replace(text, raw, "{#{name}}"), acc ++ [{name, raw}]}
    end)
  end

  def displayable(_), do: {"", []}

  defp unique_name(base, taken, 1), do: if(base in taken, do: unique_name(base, taken, 2), else: base)
  defp unique_name(base, taken, k), do: if("#{base}#{k}" in taken, do: unique_name(base, taken, k + 1), else: "#{base}#{k}")

  defp get_path(node, []), do: node
  defp get_path(node, [k | rest]) when is_map(node), do: get_path(Map.get(node, k), rest)
  defp get_path(node, [i | rest]) when is_list(node) and is_integer(i), do: get_path(Enum.at(node, i), rest)
  defp get_path(_, _), do: nil

  defp put_path(_node, [], value), do: value
  defp put_path(node, [k | rest], value) when is_map(node), do: Map.put(node, k, put_path(Map.get(node, k), rest, value))
  defp put_path(node, [i | rest], value) when is_list(node) and is_integer(i), do: List.update_at(node, i, &put_path(&1, rest, value))

  # An open draft carries its own copy of the tree, and publishing it would
  # put the old words back. Carried only where the draft still holds the SAME
  # message at the same place — a draft that has rearranged it is the host's
  # work in progress and is left alone.
  defp carry_message_into_draft(build_id, loc, old, new) do
    alias Autogenesis.Builds.Draft

    with true <- Draft.active?(build_id),
         json when is_binary(json) <- Draft.ast_json(Draft.get(build_id)),
         {:ok, draft} <- Jason.decode(json),
         ^old <- get_path(draft, loc ++ ["message"]) do
      Draft.put_ast(build_id, Jason.encode!(put_path(draft, loc ++ ["message"], new)), "words")
    end

    :ok
  rescue
    _ -> :ok
  end

  defp test_actions(build_id, "condition", id) do
    ast = load_ast(build_id)

    case Map.get(ast, "triggers") do
      list when is_list(list) ->
        case Enum.at(list, ensure_int(id)) do
          %{"do" => do_actions} when is_list(do_actions) -> {:ok, do_actions}
          _ -> {:error, "That alert is no longer part of this event."}
        end

      _ ->
        {:error, "That alert is no longer part of this event."}
    end
  end

  defp test_actions(build_id, "once", id) do
    case Enum.find(stored_entries(build_id, "deferred"), &(to_string(&1["id"]) == id)) do
      %{"do" => do_actions} when is_list(do_actions) -> {:ok, do_actions}
      _ -> {:error, "That reminder is no longer queued."}
    end
  end

  defp test_actions(build_id, "scheduled", id) do
    ast = load_ast(build_id)

    with %{"action_id" => action_id} <-
           Enum.find(stored_entries(build_id, "schedules"), &(to_string(&1["id"]) == id)),
         %{} = action <- get_in(ast, ["actions", to_string(action_id)]) do
      {:ok, [action]}
    else
      _ -> {:error, "That scheduled action is no longer part of this event."}
    end
  end

  defp test_actions(_build_id, _kind, _id),
    do: {:error, "This one can't be tested from here."}

  # Every notify message a set of actions would send, including inside a
  # sequence. Bindings are stripped rather than resolved: a preview shouldn't
  # claim a value it hasn't actually computed.
  defp notify_messages(actions) when is_list(actions) do
    Enum.flat_map(actions, fn
      %{"type" => t, "message" => m} when t in ["notify", "notify_all", "notify_contact"] and is_binary(m) ->
        [humanize_message(m)]

      %{"type" => "sequence", "steps" => steps} when is_list(steps) ->
        notify_messages(steps)

      _ ->
        []
    end)
    |> Enum.filter(&(&1 != ""))
  end

  defp notify_messages(_), do: []

  defp set_condition_enabled(build_id, id, enabled) do
    upsert_condition_override(build_id, id, %{"enabled" => enabled})
  end

  @doc """
  Choose where an automation's notifications go: `["in_app"]`, plus any of
  `"email"` / `"push"`. in_app is always included — it is the History row, and
  dropping it would make a fired alert leave no trace.

  Conditions store this as a per-trigger override (survives AST re-syncs, like
  enable/delete); scheduled actions and reminders keep it on the entry itself,
  where their runner already reads it.
  """
  def set_channels(build_id, kind, id, channels) when is_list(channels) do
    clean = normalize_channels(channels)

    if to_string(kind) == "condition" do
      upsert_condition_override(build_id, id, %{"channels" => clean})
    else
      update_entry(build_id, to_string(kind), id, &Map.put(&1, "channels", clean))
    end
  end

  # in_app first and always; email/push opt-in. Anything else is dropped rather
  # than trusted — this list is handed to the delivery fan-out.
  defp normalize_channels(list) when is_list(list) do
    extra =
      list
      |> Enum.map(&to_string/1)
      |> Enum.filter(&(&1 in ["email", "push"]))
      |> Enum.uniq()

    ["in_app" | extra]
  end

  defp normalize_channels(_), do: ["in_app"]

  # Plain-language list of everything a trigger does, in order. Actions we have
  # no phrasing for are dropped rather than shown as raw type names.
  defp describe_actions(do_actions) when is_list(do_actions) do
    do_actions
    |> Enum.filter(&is_map/1)
    |> Enum.map(&describe_action/1)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  defp describe_actions(_), do: []

  # Soft-delete a condition: disable it (so it stops firing) and mark it removed
  # (so it's hidden from the list). The override persists across AST re-syncs.
  defp remove_condition(build_id, id) do
    upsert_condition_override(build_id, id, %{"enabled" => false, "removed" => true})
  end

  # Merge `attrs` into the override for trigger `id`, preserving any existing
  # override fields. Only valid AST triggers can be overridden.
  defp upsert_condition_override(build_id, id, attrs) do
    ast = load_ast(build_id)

    if condition_in_ast?(ast, id) do
      idx = ensure_int(id)
      overrides = condition_overrides(build_id)
      prev = Map.get(overrides, to_string(idx), %{"idx" => idx})
      updated = prev |> Map.put("idx", idx) |> Map.merge(attrs)
      put_condition_overrides(build_id, Map.put(overrides, to_string(idx), updated))
      {:ok, list(build_id)}
    else
      {:error, :not_found}
    end
  end

  # Parse "$state.points >= 50" → %{field: "$state.points", op: ">=", value: 50}.
  def parse_condition(expr) when is_binary(expr) do
    case Regex.run(~r/^\s*(.+?)\s*(>=|<=|==|!=|>|<)\s*(.+?)\s*$/, expr) do
      [_, left, op, val] ->
        %{field: String.trim(left), op: op, value: parse_cond_value(String.trim(val))}

      _ ->
        nil
    end
  end

  def parse_condition(_), do: nil

  defp parse_cond_value(v) do
    cond do
      match?({_, ""}, Integer.parse(v)) -> v |> Integer.parse() |> elem(0)
      match?({_, ""}, Float.parse(v)) -> v |> Float.parse() |> elem(0)
      true -> String.replace(v, "\"", "")
    end
  end


  defp condition_overrides(build_id) do
    build_id
    |> stored_entries("conditions")
    |> Map.new(fn e -> {to_string(e["idx"]), e} end)
  end

  defp put_condition_overrides(build_id, overrides) do
    Sandbox.Store.put(build_id, "conditions", %{"entries" => Map.values(overrides)})
  end

  defp condition_in_ast?(ast, id) do
    ensure_int(id) in valid_condition_indices(ast)
  end

  # Which trigger indices may carry an override. This MUST stay in step with
  # list_condition_entry/3: anything the management list shows, the user can
  # pause, retime the delivery of, and delete. It previously accepted only
  # `when` triggers while the list had been widened to `on_change` / `becomes`,
  # so those rows rendered with a toggle that always failed with "Automation
  # not found". Threshold editing stays narrower on purpose — see
  # update_condition/4, which independently requires a parseable `when`.
  defp valid_condition_indices(ast) do
    case Map.get(ast, "triggers") do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.flat_map(fn {trig, idx} ->
          if is_map(trig) and overridable_trigger?(trig), do: [idx], else: []
        end)

      _ ->
        []
    end
  end

  # A trigger is overridable when it actually does something (non-empty `do`)
  # and uses one of the three selectors the runtime understands.
  defp overridable_trigger?(trig) do
    do_actions = trig["do"]

    is_list(do_actions) and do_actions != [] and
      (is_binary(trig["when"]) or is_binary(trig["on_change"]) or
         Map.has_key?(trig, "becomes"))
  end

  defp ensure_int(v) when is_integer(v), do: v

  defp ensure_int(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> -1
    end
  end

  defp stored_entries(build_id, key) do
    case Sandbox.Store.get_raw(build_id, key, %{"entries" => []}) do
      %{"entries" => list} when is_list(list) -> list
      _ -> []
    end
  end

  defp load_ast(build_id) when is_integer(build_id), do: load_ast(Sandbox.get_build(build_id))

  defp load_ast(%{raw_code: code}) when is_binary(code) do
    case Jason.decode(code) do
      {:ok, ast} when is_map(ast) -> ast
      _ -> %{}
    end
  end

  defp load_ast(_), do: %{}

  # Describe a scheduled action in plain language. Prefer the notify message it
  # sends; otherwise fall back to the action id.
  defp scheduled_summary(ast, action_id) do
    case get_in(ast, ["actions", action_id]) do
      %{} = action -> describe_action(action) || humanize_id(action_id)
      _ -> humanize_id(action_id)
    end
  end

  # Plain-language description of what an action does, for the panel + history.
  # Prefers a notify message; otherwise names the effect by type.
  # `notify_all` too (WALK-LOG journey 4): a weekly message to everyone – the
  # automation hosts ask for most – was listed as "Auto act 918", its id.
  def describe_action(%{"type" => type, "message" => m}) when type in ["notify", "notify_all"] and is_binary(m),
    do: humanize_message(m)

  def describe_action(%{"type" => "sequence", "steps" => steps}) when is_list(steps) do
    notify = Enum.find(steps, &(is_map(&1) and &1["type"] in ["notify", "notify_all"] and is_binary(&1["message"])))

    case notify do
      %{"message" => m} ->
        humanize_message(m)

      _ ->
        case Enum.find(steps, &is_map/1) do
          %{} = s -> describe_action(s)
          _ -> nil
        end
    end
  end

  # AUTOMATIONS: the change Mimi worked out when the host set it up, in the
  # words the edit lane summarised it with ("Header now reads We're full").
  def describe_action(%{"type" => "page_edit"} = a) do
    case a["summary"] do
      s when is_binary(s) and s != "" -> s
      _ -> "Change the page"
    end
  end

  def describe_action(%{"type" => "collection_clear", "collection" => c}), do: "Clear all #{humanize_id(c)}"
  def describe_action(%{"type" => "collection_delete", "collection" => c}), do: "Remove matching #{humanize_id(c)}"
  def describe_action(%{"type" => "increment_number", "target" => t} = a), do: "Add #{a["amount"] || 1} to #{humanize_id(t)}"
  def describe_action(%{"type" => "decrement_number", "target" => t} = a), do: "Subtract #{a["amount"] || 1} from #{humanize_id(t)}"
  def describe_action(%{"type" => "spend", "target" => t} = a), do: "Spend #{a["cost"] || a["amount"] || 1} from #{humanize_id(t)} (if affordable)"
  def describe_action(%{"type" => "update_state", "target" => t}), do: "Set #{humanize_id(t)}"
  def describe_action(%{"type" => "toggle_boolean", "target" => t}), do: "Toggle #{humanize_id(t)}"
  def describe_action(%{"type" => "array_clear", "target" => t}), do: "Clear #{humanize_id(t)}"
  def describe_action(%{"type" => "clear_state", "target" => t}), do: "Clear #{humanize_id(t)}"
  def describe_action(_), do: nil

  # Strip engine bindings out of any message shown to a person. A baked notify
  # like `"$action_payload.name" is running low` would otherwise leak the raw
  # placeholder into the management list.
  defp humanize_message(msg) when is_binary(msg) do
    msg
    # "$action_payload.x" (with or without quotes) → a generic noun
    |> String.replace(~r/"?\$action_payload\.[A-Za-z_][\w.]*"?/, "this item")
    # "$state.x" / "$x.y" → drop the binding, keep it readable
    |> String.replace(~r/\$state\.[A-Za-z_][\w.]*/, "this")
    |> String.replace(~r/\$[A-Za-z_][\w.]*/, "this")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp humanize_message(_), do: ""

  defp reminder_summary(%{"collection" => coll, "do" => do_actions}) do
    notify =
      do_actions
      |> List.wrap()
      |> Enum.find(&(is_map(&1) and &1["type"] == "notify" and is_binary(&1["message"])))

    case notify do
      %{"message" => msg} -> humanize_message(msg)
      _ -> "Reminder from your #{humanize_id(coll)}"
    end
  end

  defp reminder_summary(_), do: "Date reminder"

  defp humanize_id(id) when is_binary(id) do
    id |> String.replace(["_", "-"], " ") |> String.trim() |> String.capitalize()
  end

  defp humanize_id(_), do: "Automation"

  defp humanize_condition(expr) when is_binary(expr) do
    expr
    |> String.replace("$state.", "")
    |> String.replace("_", " ")
    |> String.trim()
  end

  defp humanize_condition(_), do: "Condition"

  # Cadence (every N minutes) → "every day", "every 6 hours", etc.
  defp cadence_label(m) when is_integer(m) do
    cond do
      m >= 10_080 and rem(m, 10_080) == 0 -> "every #{plural(div(m, 10_080), "week")}"
      m >= 1_440 and rem(m, 1_440) == 0 -> "every #{plural(div(m, 1_440), "day")}"
      m >= 60 and rem(m, 60) == 0 -> "every #{plural(div(m, 60), "hour")}"
      true -> "every #{plural(m, "minute")}"
    end
  end

  defp cadence_label(_), do: "—"

  # Lead time (fire within N minutes before the date) → "1 day before", etc.
  defp lead_label(m) when is_integer(m) do
    cond do
      m >= 10_080 and rem(m, 10_080) == 0 -> "#{plural(div(m, 10_080), "week")} before"
      m >= 1_440 and rem(m, 1_440) == 0 -> "#{plural(div(m, 1_440), "day")} before"
      m >= 60 and rem(m, 60) == 0 -> "#{plural(div(m, 60), "hour")} before"
      true -> "#{plural(m, "minute")} before"
    end
  end

  defp lead_label(_), do: "—"

  # Clock-aligned label, e.g. "every day at 8:00 AM", "weekdays at 9:30 AM".
  @doc false
  # Public so AutomationRouter's preview says the day the way this list does
  # (WALK-LOG journey 4: it said "selected days" for "every Monday").
  def time_label(at, days) when is_integer(at) do
    h24 = div(at, 60)
    m = rem(at, 60)
    suffix = if h24 >= 12, do: "PM", else: "AM"
    h12 = case rem(h24, 12) do
      0 -> 12
      n -> n
    end

    clock = "#{h12}:#{String.pad_leading(Integer.to_string(m), 2, "0")} #{suffix}"
    "#{day_phrase(days)} at #{clock}"
  end

  def time_label(_, _), do: "—"

  defp day_phrase(days) when is_list(days) do
    sorted = Enum.sort(days)

    cond do
      sorted == [1, 2, 3, 4, 5] -> "weekdays"
      sorted == [6, 7] -> "weekends"
      length(sorted) == 1 -> day_name(hd(sorted)) <> "s"
      true -> sorted |> Enum.map(&day_abbr/1) |> Enum.join(", ")
    end
  end

  defp day_phrase(_), do: "every day"

  defp day_name(1), do: "Monday"
  defp day_name(2), do: "Tuesday"
  defp day_name(3), do: "Wednesday"
  defp day_name(4), do: "Thursday"
  defp day_name(5), do: "Friday"
  defp day_name(6), do: "Saturday"
  defp day_name(7), do: "Sunday"
  defp day_name(_), do: "Day"

  defp day_abbr(n), do: String.slice(day_name(n), 0, 3)

  defp plural(1, unit), do: "1 #{unit}"
  defp plural(n, unit), do: "#{n} #{unit}s"
end
