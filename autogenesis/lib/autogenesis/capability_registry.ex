defmodule Autogenesis.CapabilityRegistry do
  @moduledoc """
  Single source of truth for the engine's declarative vocabulary.

  The runtime spans FOUR surfaces that must agree about what's supported:

    1. the Elixir executor / derivation engine (server, authoritative),
    2. the Dart renderer + its parallel derivation engine (client),
    3. the validators (gatekeepers on generated ASTs),
    4. the system prompt (what the LLM is told it can use).

  When a capability lands in some surfaces but not all, the result is a
  valid-but-broken app that NOTHING flags — e.g. `array_group_count` once
  existed server-side and in the prompt but not in the Dart derivation engine,
  so a chart silently rendered blank. This module + `test/.../parity_test.exs`
  turn that whole class of silent drift into a loud, build-time failure.

  This is data only — it changes no runtime behavior. Add a capability here when
  you add it to the engines.
  """

  # Every derivation `from` kind the platform supports.
  @derivations ~w(
    array_count array_filter array_date_filter array_count_where array_sum array_avg
    array_max array_min array_find array_group_by array_group_count
    array_group_agg array_group_argmax array_time_bucket array_compute_field array_lookup_field
    array_paginate map_lookup date_diff compute
    array_cumulative array_top_n array_distinct_count array_median
    array_histogram array_pivot array_sort mine
    array_annotate_exists next_occurrence recurring_dates array_map_field array_streak
    score_picks array_concat
    array_first array_last array_nth
    all_of any_of none_of
    row_compute
  )

  # Derivations intentionally computed ONLY on the client (the Dart engine),
  # not in the Elixir `compute_derivation`. Currently NONE. `compute` lived
  # here until the events pivot: server decisions (conditionals, all_of,
  # visitor action gates, triggers) read compute keys, so a client-only
  # compute meant the server judged against stale seeds — a Sign Up gated on
  # a computed "spots left > 0" refused everyone while the client showed a
  # live button (build 487). The server now evaluates compute through the
  # same inject+evaluate path as row_compute, and this list is kept (empty)
  # so the next asymmetry has a place to be declared rather than hidden.
  @client_only_derivations ~w()

  # Derivations intentionally computed ONLY on the server (the Elixir engine),
  # NOT in the Dart engine. `mine` scopes rows to $context.caller_id — that's
  # IDENTITY, which is server-authoritative and must never be delegated to
  # generated/client logic (doctrine). The client renders the server-computed
  # value (preserved by the `existing` fallback in _recomputeDerived). Listed
  # explicitly so the parity test knows this Dart absence is intentional, not
  # drift — if you implement one client-side, drop it from this list.
  @server_only_derivations ~w(mine)

  @doc "All supported derivation kinds (union across engines)."
  def derivations, do: @derivations

  @doc "Derivation kinds NOT expected to be implemented server-side."
  def client_only_derivations, do: @client_only_derivations

  @doc "Derivation kinds NOT expected to be implemented in the Dart client engine."
  def server_only_derivations, do: @server_only_derivations

  @doc "Derivation kinds the Dart client engine is expected to implement."
  def client_derivations, do: @derivations -- @server_only_derivations

  @doc """
  Supported UI component types. Delegates to the ComponentTypeValidator so the
  validator's allow-list stays the single source for component names.
  """
  def components, do: Autogenesis.ComponentTypeValidator.valid_components()

  # Every action type the executor is expected to implement (a do_execute clause).
  @actions ~w(
    update_state clear_state increment_number decrement_number spend set_random
    set_timestamp date_now date_add date_diff toggle_boolean cast_number compute object_update
    append_string format_string copy_to_clipboard
    array_push array_remove array_update array_clear array_sort array_map_to
    array_filter_to array_count array_count_where array_sum array_sum_product array_avg array_max
    array_min array_first array_last array_nth array_delta
    array_toggle_item array_toggle_field array_increment_field
    collection_query collection_count collection_insert collection_update
    collection_delete collection_clear
    array_set_field array_set_all_field array_upsert collection_set_field collection_upsert
    collection_increment_field collection_toggle_field
    array_decrement_field collection_decrement_field
    array_shuffle array_move_item array_rotate array_reorder random_pick
    array_apply_field cooldown_gate array_add fetch_bundle
    checkout void_order collection_move react vote
    conditional dispatch sequence navigate set_local_fields open_url
    secret_assign secret_reveal notify_all notify_contact transfer schedule_once pick_winner page_edit
    notify show_toast trigger_haptic scroll_to_top scroll_to start_timer stop_timer export_data
    share_sheet celebrate
    fetch_data collection_fetch llm_prompt ai_extract subscribe_notification
    pay_member request_from_member show_payment_methods contact_member book_member share_to_member
  )

  # Local or immediate cases implemented directly by the Dart dispatcher.
  # update_state can also write shared state through the server executor.
  @client_actions ~w(navigate update_state set_local_fields open_url)

  # Generic MCP Buttons run through the same authorized channel as a tap. Other
  # actions may have a dedicated native control or need local/device input.
  @generic_button_actions ~w(sequence conditional update_state clear_state increment_number decrement_number
    spend set_random set_timestamp date_now date_add date_diff toggle_boolean cast_number compute object_update
    append_string format_string array_push array_remove array_update array_clear array_sort array_map_to
    array_filter_to array_count array_count_where array_sum array_sum_product array_avg array_max array_min
    array_first array_last array_nth array_delta array_toggle_item array_toggle_field array_increment_field
    array_set_field array_set_all_field array_upsert array_decrement_field array_shuffle array_move_item
    array_rotate array_reorder random_pick array_apply_field array_add collection_query collection_count
    collection_insert collection_update collection_delete collection_clear collection_set_field collection_upsert
    collection_increment_field collection_toggle_field collection_decrement_field notify llm_prompt ai_extract)
  @feedback_actions ~w(show_toast celebrate trigger_haptic)
  # The mediated payment and contact intents share wire effects. Local field
  # edits require the device but do not emit an effect.
  @action_effects %{
    "show_toast" => "toast",
    "celebrate" => "celebrate",
    "trigger_haptic" => "haptic",
    "navigate" => "navigate",
    "open_url" => "open_url",
    "share_sheet" => "share_sheet",
    "copy_to_clipboard" => "copy",
    "export_data" => "export",
    "scroll_to" => "scroll_to",
    "scroll_to_top" => "scroll_to_top",
    "start_timer" => "start_timer",
    "stop_timer" => "stop_timer",
    "pay_member" => "pay_member",
    "request_from_member" => "pay_member",
    "show_payment_methods" => "pay_member",
    "contact_member" => "contact_member",
    "book_member" => "contact_member",
    "share_to_member" => "share_to_member"
  }
  @device_actions ["set_local_fields" | Map.keys(@action_effects) -- @feedback_actions]
  @model_actions ~w(llm_prompt ai_extract)

  unless Enum.all?(
           @generic_button_actions ++ @feedback_actions ++ @device_actions ++ @model_actions,
           &(&1 in @actions)
         ) do
    raise "Action interaction metadata names an unknown runtime action"
  end

  def generic_button_actions, do: @generic_button_actions
  def feedback_actions, do: @feedback_actions
  def device_actions, do: @device_actions
  def client_effect_for(action), do: @action_effects[action]
  def model_actions, do: @model_actions

  # Runtime effects the executor emits → channel_serializer maps → the Dart host
  # (_runEffect) consumes. An effect missing from either side silently no-ops.
  @effects @action_effects |> Map.values() |> Enum.uniq() |> Enum.sort()

  # Actions the executor implements but that a GENERATED AST may NOT emit — they
  # are platform-owned capabilities invoked only server-side (the Alerts &
  # Notifications owner screen calls the notify_all clause via build_channel).
  # Kept in @actions so the parity test still finds their executor clauses; the
  # validator filters them out of the generatable vocabulary.
  #
  # `page_edit` (AUTOMATIONS, Sep 25 2026) is an automation's change to the
  # page – a plan Mimi worked out when the host set it up, filed by id in
  # `Autogenesis.AutomationEdit`. Only the automation router writes it, only
  # into a trigger or a scheduled action, and only an automation run fires it.
  @platform_only_actions ~w(notify_all page_edit)

  # RETIRED: actions the executor still runs for old builds (and the
  # validator still ACCEPTS) but new agents should no longer author.
  # Un-retiring is deleting the entry.
  @retired_actions []

  # RESERVED INTENTS A PAGE MAY AUTHOR. The renderer fires most `__x__` intents
  # itself, off a platform component (a DatePoll's vote, an Rsvp's answer), and
  # a generated tree never names those. This is the short list a control may
  # carry as its own `action_id`, because the tap has to come from a row the
  # PAGE composed and the platform has nowhere else to put the control:
  #
  #   __poll_lock__  the host settling the event's venue from the winning
  #                  option of the page's own vote (Poll's "settles": "place")
  #   __epoch_history__  a series' Past meetings, from a button on its after
  #                  screen – where the NextUp block that otherwise opens it
  #                  is gone (F60, Journey 59: an ended club kept two books
  #                  and four reviews nobody could reach)
  #
  # A closed list rather than a `String.starts_with?("__")` exemption on
  # purpose: a prefix rule would wave through `__pol_lock__` and the host would
  # tap a button wired to nothing, which is the silent failure the whole
  # bridge exists to remove.
  @authorable_intents ~w(__poll_lock__ __epoch_history__)

  @doc """
  Reserved platform intents a generated control may fire as its `action_id`.
  They resolve in the renderer, not in the page's "actions" map, so every
  reference check has to know them.
  """
  def authorable_intents, do: @authorable_intents

  @doc "True when this action_id is a reserved platform intent, not a page action."
  def authorable_intent?(id) when is_binary(id), do: id in @authorable_intents
  def authorable_intent?(_), do: false

  @doc "All action types the executor is expected to implement."
  def actions, do: @actions

  @doc "Actions the executor implements but a generated AST may NOT emit."
  def platform_only_actions, do: @platform_only_actions

  @doc "Actions still executed for old builds but no longer taught to the builder."
  def retired_actions, do: @retired_actions

  @doc "Action types a generated AST may legally use (validator view)."
  def generatable_actions, do: @actions -- @platform_only_actions

  @doc "Action types the BUILDER is taught: generatable minus retired."
  def teachable_actions, do: generatable_actions() -- @retired_actions

  @doc "Actions handled client-side (must exist in the Dart dispatcher)."
  def client_actions, do: @client_actions

  @doc "Runtime effect kinds (must round-trip serializer → host)."
  def effects, do: @effects
end
