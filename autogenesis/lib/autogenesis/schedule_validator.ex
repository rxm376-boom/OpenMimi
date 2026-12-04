defmodule Autogenesis.ScheduleValidator do
  @moduledoc """
  Validates the AST's optional "scheduled_actions" block — server-side
  recurring runs of declared actions. TWO cadence shapes, one per entry:

      "scheduled_actions": [
        {"id": "daily_snapshot", "action_id": "log_price", "every_minutes": 1440},
        {"id": "dinner_nudge",  "action_id": "send_reminder", "at_minute": 960,
         "days": [1,2,3,4,5]}
      ]

  * "every_minutes" — a rolling cadence, anchored to the last run. For
    "refresh hourly" work where the wall-clock time doesn't matter.
  * "at_minute" — CLOCK-ALIGNED: fire once per day at a wall-clock minute
    (0–1439; 960 = 4:00 PM) in the OWNER's local time, optionally only on
    "days" (ISO weekday numbers, 1 = Monday). For anything a human reads as
    a time of day — "remind at 4pm", "morning digest". The ScheduleRunner
    already spoke this shape (the Automations panel's retime writes it); this
    validator refusing it was the drift that made a generated "4pm reminder"
    ship as every_minutes 1440 firing at publish-o'clock (build 434). The
    owner's tz offset is captured at channel join and applied by the runner —
    the AST never declares a timezone.

  Checks: well-formed entries, ids unique, action_id exists in "actions",
  cadence within bounds (#{15}–#{10_080} minutes / at_minute 0–1439), and at
  most #{5} schedules per app — these run unattended on the server, so the
  bounds are cost/abuse guards as much as correctness ones.
  """

  @min_minutes 15
  @max_minutes 10_080
  @max_schedules 5

  def validate(ast) when is_map(ast) do
    case Map.get(ast, "scheduled_actions") do
      nil ->
        :ok

      entries when is_list(entries) ->
        actions = Map.get(ast, "actions") || %{}

        errors =
          entry_errors(entries, actions) ++
            count_error(entries) ++
            duplicate_id_errors(entries) ++
            unconditional_notify_errors(entries, actions, ast) ++
            ghost_schedule_errors(entries, actions)

        if errors == [], do: :ok, else: {:error, errors}

      other ->
        {:error, ["\"scheduled_actions\" must be a LIST of schedule entries, got: #{inspect(other)}"]}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # REPAIR — unambiguous, safe fixes only: clamp out-of-range cadence into
  # the allowed window, drop duplicate-id entries (keep first), and truncate
  # to the max count. A schedule whose action_id doesn't exist is NOT
  # repaired (that needs intent) and still fails validation → fix_code.
  # ====================================================================
  def repair(ast) when is_map(ast) do
    case Map.get(ast, "scheduled_actions") do
      entries when is_list(entries) and entries != [] ->
        repaired =
          entries
          |> Enum.map(&clamp_cadence/1)
          |> dedup_by_id()
          |> Enum.take(@max_schedules)
          |> synthesize_toggle_gates(ast)

        Map.put(ast, "scheduled_actions", repaired)

      _ ->
        ast
    end
  end

  def repair(ast), do: ast

  # BOTH cadences on one entry: at_minute is the more specific intent ("at
  # 4pm" beats "every 24h" — the model usually emits both when it means the
  # clock time), so drop every_minutes. Runs before the clamps.
  defp clamp_cadence(%{"at_minute" => am, "every_minutes" => _} = entry)
       when is_integer(am) do
    entry |> Map.delete("every_minutes") |> clamp_cadence()
  end

  defp clamp_cadence(%{"every_minutes" => mins} = entry) when is_integer(mins) do
    clamped = mins |> max(@min_minutes) |> min(@max_minutes)
    Map.put(entry, "every_minutes", clamped)
  end

  # "at": "16:00" (or "at_time"/"time") — the spelling a model reaches for
  # before learning at_minute. Unambiguous, so it repairs: HH:MM → minutes
  # since local midnight.
  defp clamp_cadence(%{} = entry) do
    source = entry["at"] || entry["at_time"] || entry["time"]

    with false <- is_integer(entry["at_minute"]) or is_integer(entry["every_minutes"]),
         s when is_binary(s) <- source,
         [_, h, m] <- Regex.run(~r/^\s*(\d{1,2}):(\d{2})\s*$/, s),
         {h, _} <- Integer.parse(h),
         {m, _} <- Integer.parse(m),
         true <- h in 0..23 and m in 0..59 do
      entry
      |> Map.drop(~w(at at_time time))
      |> Map.put("at_minute", h * 60 + m)
    else
      _ -> entry
    end
  end

  defp clamp_cadence(entry), do: entry

  defp dedup_by_id(entries) do
    {kept, _seen} =
      Enum.reduce(entries, {[], MapSet.new()}, fn entry, {acc, seen} ->
        id = is_map(entry) && entry["id"]

        cond do
          not is_binary(id) -> {[entry | acc], seen}
          MapSet.member?(seen, id) -> {acc, seen}
          true -> {[entry | acc], MapSet.put(seen, id)}
        end
      end)

    Enum.reverse(kept)
  end

  defp entry_errors(entries, actions) do
    entries
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"id" => id, "action_id" => action_id} = entry, _i}
      when is_binary(id) and is_binary(action_id) ->
        cond do
          not Map.has_key?(actions, action_id) ->
            ["scheduled action '#{id}' references action_id '#{action_id}' which does not exist in \"actions\""]

          not (is_integer(entry["every_minutes"]) or is_integer(entry["at_minute"])) ->
            [
              "scheduled action '#{id}' has no cadence — declare EITHER \"every_minutes\" " <>
                "(rolling interval, for refresh work) OR \"at_minute\" (clock-aligned: fire once " <>
                "per day at a wall-clock minute in the owner's local time — 960 = 4:00 PM; " <>
                "optional \"days\" [1-7, 1=Monday]). Anything a human reads as a time of day " <>
                "(\"remind at 4pm\", \"morning digest\") is at_minute, NOT every_minutes 1440 — " <>
                "a rolling 1440 fires at whatever time the app was published, forever."
            ]

          is_integer(entry["every_minutes"]) and
              (entry["every_minutes"] < @min_minutes or entry["every_minutes"] > @max_minutes) ->
            [
              "scheduled action '#{id}': every_minutes must be between #{@min_minutes} (15 min) and #{@max_minutes} (1 week), got #{entry["every_minutes"]}"
            ]

          is_integer(entry["at_minute"]) and entry["at_minute"] not in 0..1439 ->
            [
              "scheduled action '#{id}': at_minute is minutes since local midnight, 0–1439 (960 = 4:00 PM), got #{entry["at_minute"]}"
            ]

          not valid_days?(entry["days"]) ->
            [
              "scheduled action '#{id}': \"days\" must be a list of ISO weekday numbers 1–7 (1 = Monday), got #{inspect(entry["days"])}"
            ]

          true ->
            []
        end

      {other, i} ->
        [
          "scheduled_actions[#{i}] must be {\"id\": string, \"action_id\": string, and EITHER " <>
            "\"every_minutes\": integer (rolling) OR \"at_minute\": integer 0-1439 (clock-aligned, " <>
            "owner-local; optional \"days\": [1-7])}, got: #{inspect(other)}"
        ]
    end)
  end

  defp valid_days?(nil), do: true

  # Empty list = every day (the runner's reading) — harmless, not an error.
  defp valid_days?(days) when is_list(days),
    do: Enum.all?(days, &(is_integer(&1) and &1 in 1..7))

  defp valid_days?(_), do: false

  defp count_error(entries) when length(entries) > @max_schedules,
    do: ["at most #{@max_schedules} scheduled_actions per app (got #{length(entries)})"]

  defp count_error(_), do: []

  # ====================================================================
  # UNCONDITIONAL SCHEDULED NOTIFY — the nagging-reminder bug.
  #
  # A scheduled action whose leaves notify someone and that carries no
  # "only_if" fires FOREVER, regardless of anything the user does: "Don't
  # break the streak!" arrives daily even on days the streak is alive, and
  # any Settings toggle the app renders next to it is decorative (shipped:
  # build 115). The doctrine already says "never an unconditional reminder —
  # pair it with only_if" (ai.ex SCHEDULED ACTIONS); prose compliance failed,
  # so this is the mechanical gate. Not repairable — WHICH condition silences
  # the reminder needs intent — the message carries the recipe instead. When
  # the app declares a plausible enable flag (a boolean state key like
  # reminder_enabled), it is named in the message so fix_code wires the
  # toggle the user can already see.
  # ====================================================================

  @notify_types ~w(notify notify_all notify_contact)

  # ====================================================================
  # THE GHOST SCHEDULE — a scheduled run nobody can observe.
  #
  # A scheduled action executes SERVER-SIDE with no client attached. Client
  # effects (toast, haptic, celebrate, navigate…) evaporate: at best they
  # reach whoever happens to have the app open at that exact minute; the
  # person the reminder was FOR gets nothing. Shipped, build 435: "reminds
  # whoever's up at 4pm" became a scheduled show_toast — at_minute correct,
  # only_if not required (not a notify), every validator green, and the
  # reminder reached nobody, ever. The unconditional-notify gate above can't
  # see it because there is no notify to gate.
  #
  # An entry is flagged when its action tree contains NO observable step: no
  # notify, no state/collection mutation, no fetch — only control flow and
  # client effects. A string step (a dispatch case naming another action)
  # makes the tree partially opaque and the entry is NOT flagged (under-flag).
  # ====================================================================

  @client_only_types ~w(show_toast trigger_haptic scroll_to_top scroll_to celebrate
                        copy_to_clipboard share_sheet open_url navigate start_timer stop_timer)
  @container_types ~w(sequence conditional dispatch)

  # ====================================================================
  # SYNTHESIZE TOGGLE GATES — the unambiguous half of the reminder repair.
  #
  # The archetype (shipped twice, builds 115 and 413): the model renders a
  # "Daily Reminder" Toggle bound to a $state boolean AND declares the
  # scheduled notify — but never connects them. When the app has EXACTLY ONE
  # enable-flag-shaped toggle ($state-bound Toggle/Checkbox boolean whose name
  # matches enabled/reminder/notif/alert) and a scheduled notify carries no
  # only_if, gating the schedule on that flag is the only reading of intent —
  # the control literally names the behavior. Synthesizing it here resolves
  # BOTH validator errors (unconditional notify + decorative toggle) with
  # zero fix_code roundtrips. Anything richer ("…&& logged_today == 0") still
  # needs model intent and stays with the validator + doctrine. Zero or
  # several candidate flags → do nothing (ambiguous), let the error route it.
  # ====================================================================

  defp synthesize_toggle_gates(entries, ast) do
    actions = Map.get(ast, "actions") || %{}

    case toggle_flag_candidates(ast) do
      [flag] ->
        Enum.map(entries, fn entry ->
          with true <- is_map(entry),
               false <- is_binary(entry["only_if"]),
               action_id when is_binary(action_id) <- entry["action_id"],
               action when is_map(action) <- Map.get(actions, action_id),
               true <- notifies?(action) do
            Map.put(entry, "only_if", "$state.#{flag}")
          else
            _ -> entry
          end
        end)

      _ ->
        entries
    end
  end

  # $state-bound Toggle/Checkbox roots that are seeded booleans with an
  # enable-flag name.
  defp toggle_flag_candidates(ast) do
    state = Map.get(ast, "state") || %{}

    ast
    |> Autogenesis.AstRoots.roots()
    |> Enum.flat_map(&bound_toggle_roots/1)
    |> Enum.uniq()
    |> Enum.filter(fn root ->
      is_boolean(Map.get(state, root)) and
        String.match?(root, ~r/(enabled|reminder|notif|alert)/i)
    end)
  end

  defp bound_toggle_roots(%{} = node) do
    here =
      with t when t in ["Toggle", "Checkbox"] <- Map.get(node, "type"),
           "$state." <> rest when rest != "" <- Map.get(node, "bind") do
        [rest |> String.split(".") |> List.first()]
      else
        _ -> []
      end

    here ++ Enum.flat_map(Map.values(node), &bound_toggle_roots/1)
  end

  defp bound_toggle_roots(list) when is_list(list),
    do: Enum.flat_map(list, &bound_toggle_roots/1)

  defp bound_toggle_roots(_), do: []

  defp unconditional_notify_errors(entries, actions, ast) do
    entries
    |> Enum.filter(&(is_map(&1) and not is_binary(&1["only_if"])))
    |> Enum.flat_map(fn entry ->
      action = is_binary(entry["action_id"]) && Map.get(actions, entry["action_id"])

      if is_map(action) and notifies?(action) do
        [unconditional_notify_message(entry, ast)]
      else
        []
      end
    end)
  end

  defp notifies?(%{"type" => t}) when t in @notify_types, do: true

  defp notifies?(%{} = action) do
    ~w(steps on_true on_false do)
    |> Enum.flat_map(fn k -> List.wrap(action[k]) end)
    |> Enum.any?(fn
      step when is_map(step) -> notifies?(step)
      _ -> false
    end)
  end

  defp notifies?(_), do: false

  defp unconditional_notify_message(entry, ast) do
    id = entry["id"] || entry["action_id"]

    flag_hint =
      case enable_flag_candidates(ast) do
        [] ->
          "If the app renders (or should render) an on/off toggle for this reminder, " <>
            "AND that toggle's boolean state key into the condition."

        flags ->
          "AND the app's own enable flag $state.#{Enum.join(flags, " / $state.")} into " <>
            "the condition — it is bound to a Toggle the user can already see, and a " <>
            "toggle the schedule ignores is a decorative control."
      end

    "scheduled action '#{id}' sends a notification UNCONDITIONALLY — it will fire on " <>
      "every cadence forever, even when there is nothing to remind about. Add an " <>
      "\"only_if\" condition to the schedule entry expressing when the reminder is " <>
      "actually needed, pairing a derived key for today's status with the enable flag " <>
      "(e.g. \"$state.reminder_enabled && $state.logged_today == 0\"). #{flag_hint} " <>
      "Do NOT delete the schedule or the notify — gate it."
  end

  # Boolean state keys that look like enable flags for notifications.
  defp enable_flag_candidates(ast) do
    (Map.get(ast, "state") || %{})
    |> Enum.filter(fn {k, v} ->
      is_binary(k) and is_boolean(v) and
        String.match?(k, ~r/(enabled|reminder|notif|alert)/i)
    end)
    |> Enum.map(fn {k, _} -> k end)
    |> Enum.sort()
  end

  defp ghost_schedule_errors(entries, actions) do
    entries
    |> Enum.flat_map(fn entry ->
      action = is_map(entry) and is_binary(entry["action_id"]) && Map.get(actions, entry["action_id"])

      if is_map(action) do
        case tree_observability(action) do
          :ghost ->
            id = entry["id"] || entry["action_id"]

            [
              "scheduled action '#{id}' runs SERVER-SIDE with no client attached, but its steps " <>
                "are all client effects (toast/haptic/celebrate/…) — they evaporate, so the run " <>
                "is observable by NOBODY: a 'reminder' built this way never reminds anyone. To " <>
                "remind a PERSON, use {\"type\":\"notify\",\"to\":<their member id>,\"message\":...} " <>
                "— which requires the roster rows to CARRY member ids (a MemberPicker-fed " <>
                "{\"id\": <member id>, \"name\": ...}); a typed name string cannot receive a " <>
                "notification. Otherwise make the run mutate state or a collection so its result " <>
                "is visible next open. Keep the schedule — replace the toast."
            ]

          _ ->
            []
        end
      else
        []
      end
    end)
  end

  # :ghost — only containers + client effects; :observable — at least one step
  # with a server-visible result; :opaque — a string step (action-id reference)
  # we can't see through, so the entry is given the benefit of the doubt.
  defp tree_observability(%{"type" => t} = action) when t in @container_types do
    children =
      ~w(steps on_true on_false do)
      |> Enum.flat_map(fn k -> List.wrap(action[k]) end)
      |> Kernel.++(
        case action["cases"] do
          m when is_map(m) -> m |> Map.values() |> Enum.flat_map(&List.wrap/1)
          _ -> []
        end
      )

    Enum.reduce_while(children, :ghost, fn child, acc ->
      case child do
        c when is_binary(c) ->
          {:halt, :opaque}

        c when is_map(c) ->
          case tree_observability(c) do
            :observable -> {:halt, :observable}
            :opaque -> {:halt, :opaque}
            :ghost -> {:cont, acc}
          end

        _ ->
          {:cont, acc}
      end
    end)
  end

  defp tree_observability(%{"type" => t}) when t in @client_only_types, do: :ghost
  defp tree_observability(%{"type" => t}) when is_binary(t), do: :observable
  defp tree_observability(_), do: :ghost

  defp duplicate_id_errors(entries) do
    entries
    |> Enum.map(& &1["id"])
    |> Enum.filter(&is_binary/1)
    |> Enum.frequencies()
    |> Enum.filter(fn {_id, n} -> n > 1 end)
    |> Enum.map(fn {id, _} -> "duplicate scheduled action id '#{id}'" end)
  end
end
