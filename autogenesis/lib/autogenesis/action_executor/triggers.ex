defmodule Autogenesis.ActionExecutor.Triggers do
  @moduledoc """
  Triggers: declarative "when X, do Y" automation, and the effect helpers they share with actions.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # ====================================================================
  # TRIGGERS — declarative "when X, do Y" automation. Server-side and
  # edge-based: each trigger compares the PRE-action state to the POST-action
  # state and fires its inline `do` actions on a transition. Triggers do NOT
  # re-evaluate from their own changes (one pass), so they can't loop.
  # ====================================================================
  def run_triggers(ast, old_state, new_state, effects) when is_map(ast) do
    triggers =
      case Map.get(ast, "triggers") || Map.get(ast, :triggers) do
        list when is_list(list) -> list
        _ -> []
      end

    if triggers == [] do
      {new_state, effects}
    else
      {state, effects} =
        triggers
        |> Enum.with_index()
        |> Enum.reduce({new_state, effects}, fn {trig, idx}, {st, eff} ->
          # Fire decision uses the action's effect (old -> new_state); the
          # do-actions run on the accumulating state.
          # One store read per trigger: enabled state, an edited threshold and
          # the owner's delivery choice all live in the same override entry.
          override = condition_override(idx, old_state)

          # An edited condition threshold is stored as a `when` override;
          # apply it before evaluating so the user's change takes effect.
          trig =
            case override["when"] do
              w when is_binary(w) and w != "" -> Map.put(trig, "when", w)
              _ -> trig
            end

          firings =
            if Map.get(override, "enabled", true) != false do
              trigger_firings(trig, old_state, new_state)
            else
              []
            end

          if firings != [] do
            log_trigger_run(trig, new_state, idx)
            note_condition_fired(idx, old_state)
          end

          # Delivery channels are a per-owner preference, not app structure, so
          # they are stamped onto the notify actions at fire time instead of
          # being baked into the AST. An AST that already names channels wins,
          # and non-notify actions are untouched.
          do_actions = apply_notify_channels(Map.get(trig, "do") || [], override["channels"])

          Enum.reduce(firings, {st, eff}, fn payload, {s, e} ->
            Autogenesis.ActionExecutor.run_do(do_actions, payload, s, e)
          end)
        end)

      {Autogenesis.ActionExecutor.Values.recompute_derived_keys(state, ast), effects}
    end
  end

  def run_triggers(_ast, _old, new_state, effects), do: {new_state, effects}

  # The owner's per-trigger override, from the "conditions" store (keyed by
  # trigger idx): `enabled`, an edited `when` threshold, and delivery
  # `channels`. Absent build_id or store row ⇒ empty map, i.e. every default:
  # enabled, the AST's own threshold, in-app delivery. Fail-soft on purpose —
  # a store hiccup must not silently stop an app's automations from firing.
  defp condition_override(idx, state) do
    build_id = Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["build_id"])

    with id when is_integer(id) <- build_id,
         %{"entries" => entries} when is_list(entries) <-
           Autogenesis.Sandbox.Store.get_raw(id, "conditions", %{"entries" => []}),
         %{} = entry <- Enum.find(entries, &(to_string(&1["idx"]) == to_string(idx))) do
      entry
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # Record the fire on the trigger's override entry so the management list can
  # show "fired 12 times · 20m ago". Same store the enabled/channels overrides
  # live in, and best-effort for the same reason they are.
  defp note_condition_fired(idx, state) do
    case Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["build_id"]) do
      id when is_integer(id) -> Autogenesis.Automations.note_condition_fired(id, idx)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  # Stamp the owner's delivery choice onto every notify this trigger runs,
  # including notifies nested inside a `sequence`. `put_new` so an AST that
  # already declared channels keeps them.
  defp apply_notify_channels(do_actions, channels)
       when is_list(do_actions) and is_list(channels) do
    extra = Enum.filter(channels, &(&1 in ["email", "push"]))

    if extra == [] do
      do_actions
    else
      Enum.map(do_actions, &stamp_channels(&1, ["in_app" | extra]))
    end
  end

  defp apply_notify_channels(do_actions, _channels), do: do_actions

  defp stamp_channels(%{"type" => t} = action, channels)
       when t in ["notify", "notify_all", "notify_contact"] do
    Map.put_new(action, "channels", channels)
  end

  defp stamp_channels(%{"type" => "sequence", "steps" => steps} = action, channels)
       when is_list(steps) do
    Map.put(action, "steps", Enum.map(steps, &stamp_channels(&1, channels)))
  end

  defp stamp_channels(action, _channels), do: action

  # Log a History entry whenever an inline trigger (when / becomes / on_change)
  # fires. A notify effect records its own message, so only the silent ones
  # (data changes like increment, clear, delete) get a generic line here.
  defp log_trigger_run(trig, state, idx) do
    do_actions = Map.get(trig, "do") || []
    ctx = Map.get(state, "$context", %{})
    build_id = Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["build_id"])
    user = Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["caller_id"])
    first = Enum.find(do_actions, &is_map/1)
    desc = (first && Autogenesis.Automations.describe_action(first)) || "Automation ran"

    # DB observability: EVERY trigger run is a row (fires are edge-based, so
    # this is bounded by real data transitions, not by action volume).
    if is_integer(build_id) do
      Autogenesis.AutomationLog.record("trigger_run", %{
        build_id: build_id,
        user_id: if(is_integer(user), do: user),
        detail: %{
          "selector" => Map.take(trig, ["becomes", "when", "on_change", "collection", "field"]),
          "action" => desc,
          # UX-AUDIT-10 H1: the trigger's index IS its row id in "Runs by
          # itself" (`auto:condition:<idx>`), so the one history can say which
          # row did this. The override store is keyed the same way.
          "idx" => idx,
          # UX-AUDIT-12 M4: a host's own automation (`by: host`) is counted.
          "by" => trig["by"]
        }
      })
    end

    unless Enum.any?(do_actions, &(is_map(&1) and &1["type"] == "notify")) do
      if is_integer(build_id) and is_integer(user) do
        Autogenesis.Notifications.log_automation(build_id, user, "⚡ #{desc}")
      end
    end
  rescue
    _ -> :ok
  end

  # Returns the list of payloads to fire with ([] = don't fire).

  # becomes: one payload (the record) per row whose `field` TRANSITIONED to the
  # target value. New rows (absent before) don't count — that's a creation.
  defp trigger_firings(%{"collection" => coll, "field" => field, "becomes" => target}, old, new) do
    old_by_id =
      (Map.get(old, coll) || [])
      |> Enum.filter(&is_map/1)
      |> Map.new(fn r -> {Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "id")), Map.get(r, field)} end)

    (Map.get(new, coll) || [])
    |> Enum.filter(&is_map/1)
    |> Enum.filter(fn r ->
      old_val = Map.get(old_by_id, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "id")), :__absent__)

      Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, field)) == Autogenesis.ActionExecutor.Derivations.scalar(target) and old_val != :__absent__ and
        Autogenesis.ActionExecutor.Derivations.scalar(old_val) != Autogenesis.ActionExecutor.Derivations.scalar(target)
    end)
  end

  # when: edge-triggered condition — fires once when it flips false -> true.
  defp trigger_firings(%{"when" => expr}, old, new) when is_binary(expr) do
    if not cond_true?(expr, old) and cond_true?(expr, new), do: [%{}], else: []
  end

  # on_change: fires when the resolved value at a $path differs old -> new.
  defp trigger_firings(%{"on_change" => path}, old, new) when is_binary(path) do
    ov = Autogenesis.ActionExecutor.Values.resolve_action_value(path, old, nil)
    nv = Autogenesis.ActionExecutor.Values.resolve_action_value(path, new, nil)
    if ov != nv, do: [%{"value" => nv}], else: []
  end

  defp trigger_firings(_trig, _old, _new), do: []

  defp cond_true?(expr, state),
    do: Autogenesis.ActionExecutor.Eval.evaluate_condition(Autogenesis.ActionExecutor.Eval.inject_for_expression(expr, state, nil))
end
