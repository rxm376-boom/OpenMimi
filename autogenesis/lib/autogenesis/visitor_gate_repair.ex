defmodule Autogenesis.VisitorGateRepair do
  @moduledoc """
  EVENTS PIVOT (Phase 1/3): guests can now reach every link build, but a
  generated action without `"open_to": "everyone"` is refused for the external tier —
  so a fresh "secret santa with my friends" ships a Join button its own
  guests cannot press (build 485: the join_swap dispatch bounced off
  `authorize_tier` while working fine for the signed-in owner). The doctrine
  tells the model to whitelist visitor actions, but the habit isn't reliable
  and its exemplars only recently learned it — this repair makes the safe
  cases mechanical.

  WHAT IT DOES: an action that is not host- or owner-gated, carries no open_to,
  and whose ENTIRE tree (sequence steps, conditional branches, dispatch
  cases, named-action references) consists of guest-sanctioned operations
  gets `"open_to": "everyone"` — anyone with the link may fire it, as
  everyone on the guest list already could. Anything touching a non-sanctioned op
  (shared-state writes outside collections, fetches, payments, privileged
  notifies) is left exactly as it was.

  $STATE LISTS (CRUD-PLAN §4C): adding to a page-state list is sanctioned,
  and so are communal ticks and tallies; changing or removing a row only when
  the step is `own_only` or matches compoundly. See `@guest_array_add`.

  SANCTIONED = the visitor-interaction surface the platform already polices
  downstream: collection ops (write-scope and own_only still apply),
  `$local.*` writes, pure client effects (toast/haptic/celebrate/navigate/
  clipboard/share/open_url), caller-scoped `secret_reveal`, and single-target
  `notify` (the executor already restricts recipients to build members, and
  "tell the owner someone RSVP'd" is the point of a guest action).

  Idempotent (gated actions are skipped on re-run). Runs inside
  `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Leaf ops a guest may always fire (platform gates still apply downstream).
  @sanctioned ~w(
    collection_query collection_insert collection_update collection_upsert
    collection_delete collection_toggle_field collection_increment_field
    collection_decrement_field collection_count
    set_local_fields show_toast trigger_haptic celebrate navigate scroll_to
    scroll_to_top open_url copy_to_clipboard share_sheet secret_reveal notify
  )

  def repair(%{"actions" => actions} = ast) when is_map(actions) and map_size(actions) > 0 do
    repaired =
      Map.new(actions, fn {id, action} -> {id, maybe_gate(action, actions)} end)

    Map.put(ast, "actions", repaired)
  end

  def repair(ast), do: ast

  defp maybe_gate(%{"owner_only" => true} = action, _actions), do: action
  defp maybe_gate(%{"open_to" => _} = action, _actions), do: action
  defp maybe_gate(%{"host_only" => true} = action, _actions), do: action

  defp maybe_gate(action, actions) when is_map(action) do
    if guest_safe?(action, actions, MapSet.new()) do
      Map.put(action, "open_to", "everyone")
    else
      action
    end
  end

  defp maybe_gate(action, _actions), do: action

  # ---- classification -------------------------------------------------

  defp guest_safe?(%{"owner_only" => true}, _actions, _seen), do: false

  defp guest_safe?(%{"type" => "sequence", "steps" => steps}, actions, seen)
       when is_list(steps),
       do: Enum.all?(steps, &guest_safe?(&1, actions, seen))

  defp guest_safe?(%{"type" => "conditional"} = a, actions, seen) do
    branches = List.wrap(a["on_true"]) ++ List.wrap(a["on_false"])
    branches != [] and Enum.all?(branches, &guest_safe?(&1, actions, seen))
  end

  defp guest_safe?(%{"type" => "dispatch"} = a, actions, seen) do
    cases = if is_map(a["cases"]), do: Map.values(a["cases"]), else: []
    branches = if a["default"], do: [a["default"] | cases], else: cases

    branches != [] and
      Enum.all?(branches, fn
        steps when is_list(steps) -> Enum.all?(steps, &guest_safe?(&1, actions, seen))
        branch -> guest_safe?(branch, actions, seen)
      end)
  end

  defp guest_safe?(%{"type" => type} = a, _actions, _seen) when type in @sanctioned do
    # Privileged notify twins never appear here (@sanctioned lists only
    # "notify"), and every other sanctioned op is safe as-is.
    _ = a
    true
  end

  # Cost- or privilege-bearing ops are never auto-whitelisted, even when they
  # target $local (a fetch is a provider call on the platform's dime; the
  # member-capability actions carry their own consent flows).
  @never ~w(
    fetch_data fetch_bundle llm_prompt ai_extract export_data spend checkout
    void_order pay_member book_member contact_member request_from_member
    share_to_member notify_all notify_contact pick_winner subscribe_notification
  )

  defp guest_safe?(%{"type" => type}, _actions, _seen) when type in @never, do: false

  # CRUD-PLAN §4C — GUESTS CONTRIBUTE TO $STATE LISTS TOO. Until Sep 12 2026
  # only collection ops were sanctioned, so a shared list kept in page state
  # ("who's bringing what", a grocery list, a pick) refused every link guest:
  # 31 event templates had contributed content no guest could add to.
  #
  # The line is the three-level rule. ADDING is anyone's (`@guest_array_add`).
  # Communal ticks and tallies are anyone's, as their collection twins already
  # are. CHANGING or REMOVING a row is sanctioned only when the step already
  # confines itself to the caller — `own_only`, or a compound `match` (an
  # identity match on the caller, or a compare-and-set on a free row) — because
  # a $state row has no server-stamped author for the platform to fall back on
  # the way a collection row does. Whole-list rewrites are never a guest's.
  @guest_array_add ~w(array_push array_add react)
  @guest_array_communal ~w(array_toggle_field array_increment_field array_decrement_field)
  @guest_array_row ~w(array_update array_remove array_upsert array_move_item array_set_field)

  defp guest_safe?(%{"type" => type}, _actions, _seen) when type in @guest_array_add, do: true
  defp guest_safe?(%{"type" => type}, _actions, _seen) when type in @guest_array_communal, do: true

  defp guest_safe?(%{"type" => type} = step, _actions, _seen) when type in @guest_array_row,
    do: step["own_only"] == true or (is_map(step["match"]) and map_size(step["match"]) > 0)

  # collection_set_field is an EDIT, not a tick (Sep 16 2026): opened only
  # when the step keeps a guest to their own rows, like its array twin above.
  # (It addresses rows by match_value alone, so there is no free-row claim
  # shape to allow; the runtime guard in Dates.own_guard/2 holds either way.)
  defp guest_safe?(%{"type" => "collection_set_field"} = step, _actions, _seen),
    do: step["own_only"] == true

  # Any other typed op is safe only when it writes the caller's OWN $local.
  defp guest_safe?(%{"type" => _, "target" => t}, _actions, _seen) when is_binary(t),
    do: String.starts_with?(t, "$local.")

  # A bare string names another action: resolve and require IT to be safe too
  # (authorization is only checked on the top-level dispatched action, so a
  # reference inherits this gate). Cycle-guarded.
  defp guest_safe?(name, actions, seen) when is_binary(name) do
    cond do
      MapSet.member?(seen, name) -> true
      not is_map(Map.get(actions, name)) -> false
      true -> guest_safe?(Map.get(actions, name), actions, MapSet.put(seen, name))
    end
  end

  defp guest_safe?(_other, _actions, _seen), do: false
end
