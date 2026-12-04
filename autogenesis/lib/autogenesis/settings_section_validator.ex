defmodule Autogenesis.SettingsSectionValidator do
  @moduledoc """
  A config home must EARN its tab. (This module used to enforce the opposite
  invariant — "every app must have a config home", with a repair that injected
  a stub Settings screen. That guaranteed a filler tab on every app with no
  real preferences, which is worse UX than no tab at all. The invariant is now
  inverted.)

  The two config-home tiers are unchanged vocabulary, and an app may have
  either or both WHEN it has real config:

    * PER-USER settings — an UNGATED "settings" screen where every viewer
      configures their OWN preferences (one $state row per person keyed on
      $context.caller_id).
    * OWNER/ADMIN settings — an owner-gated "manage"/"admin"/"config" screen
      where the owner controls app-level config.

  Validate: flag a nav-reachable config-home screen that is VACUOUS — no
            input binds, no actions, no interactive components; just static
            text / EmptyState / the AccountCard. The fix is to either build
            the app's real settings or remove the tab; a settings tab that
            configures nothing is never acceptable.
  Repair:   PRUNE a vacuous config-home screen and its nav item, when doing so
            is provably safe (the screen isn't the initial screen, isn't a
            role home, and isn't a navigate target anywhere else). If pruning
            leaves fewer than two nav items, the nav itself is dropped —
            matching fix_nav_integrity's "no nav under 2 screens" rule.
            NEVER injects a stub: absence of a settings screen is the correct
            state for an app with nothing to configure.

  WHY THIS LAYER. "No filler config tab" is a structural invariant of the
  platform, not app intent — and the prune is unambiguous and idempotent: a
  screen with zero interactive content configures nothing, so removing it has
  exactly one correct outcome, and re-running on a pruned AST is a no-op.
  Doctrine (ai.ex, CONFIG HOME) teaches the model to only author a settings/
  manage screen when the app has real preferences; this pass is the backstop
  for the ones that slip through.

  WHAT PER-USER SETTINGS HOLDS (when real): app-specific per-USER config —
  each viewer's own row in a $state array via array_upsert keyed on
  $context.caller_id — or owner-editable shared app config. Platform-owned
  prefs (locale, currency, units, timezone, language, identity, payment
  handles) are NEVER rebuilt here; the auto-injected AccountCard deep-links
  to platform profile settings for those.

  LEGACY: "settings_exempt": true was the old opt-out from the forced config
  home. It is now meaningless (nothing is forced) and is accepted silently for
  backward compatibility with existing builds and templates.

  Legacy bare-"ui" builds (no "screens" map) are out of scope and pass through
  untouched. Runs inside AstRepair.repair_all (repair) and the validation
  block (validate), wrapped by their existing `safe`/error handling.
  """

  @settings_screen "settings"

  # A nav item pointing at a screen with one of these (normalized) names is
  # treated as a config home.
  @config_home_names ~w(settings manage admin config setup preferences account)

  # Component types that make a config screen REAL on their own (they collect
  # input or fire behavior even without an explicit bind/action_id prop).
  # AccountCard is deliberately absent: it is platform chrome, auto-injected —
  # a screen holding ONLY it still configures nothing app-specific.
  @interactive_types ~w(
    TextInput SearchInput NumberInput TextArea Select Toggle RadioGroup
    MultiSelect Stepper Checkbox Slider RangeSlider DatePicker DateRangePicker
    Rating FileInput TagInput SegmentedControl ChipGroup CustomFields
    EditInline MemberPicker CollectionForm Form FormCard
    ContactCapture CategoryField BarcodeScanner SignaturePad SlotPicker
    Guestbook ChatThread Cart Link SlotBoard Waitlist OpenSign Reviews
    StatusFlow DatePoll PlaceVote QABox StickerWall Rsvp
  )

  # Map keys that mark a node as interactive regardless of type. The
  # component-owned action slots (SlotBoard's add/free/delete/booked_action,
  # StatusFlow's advance_action, a List/ListRow's row "actions", a Table's
  # edit/bulk actions) fire real behavior exactly like action_id — a Manage
  # screen made of a SlotBoard in manage mode was being pruned as "nothing to
  # configure" (template sweep, Sep 2026).
  @interactive_keys ~w(bind action_id opens_modal submit_action toggle_action toggle_action_id
    add_action free_action delete_action booked_action book_action release_action advance_action
    edit_action_id bulk_actions actions remove_action reorder_action swipe_action
    check_action write_action settle_action mark_action unmark_action)

  # ====================================================================
  # VALIDATE (read-only). Runs AFTER repair in the pipeline, so it only fires
  # for the vacuous screens repair could NOT safely prune (e.g. a navigate
  # action elsewhere still points at them) — those need fix_code's judgment.
  # ====================================================================

  def validate(ast) when is_map(ast) do
    case vacuous_config_screens(ast) do
      [] ->
        :ok

      names ->
        {:error,
         Enum.map(names, fn name ->
           "UI Structure Error: the \"#{name}\" screen is a config home with NOTHING to configure — no inputs, no actions, only static content. Either build the app's REAL settings there (per-user prefs as one $state row per person via array_upsert keyed on $context.caller_id, or owner-gated app config), or remove the screen and its nav item entirely. Never ship a settings tab that configures nothing; platform prefs (name/avatar/units/timezone) are already covered by the auto-injected AccountCard and must not be rebuilt."
         end)}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # REPAIR (mutates the AST). Idempotent: a no-op when no vacuous config
  # screen is safely prunable. Never injects anything except the AccountCard
  # on a REAL settings screen.
  # ====================================================================

  def repair(ast) when is_map(ast) do
    ast =
      ast
      |> vacuous_config_screens()
      |> Enum.filter(&prunable?(ast, &1))
      |> Enum.reduce(ast, &prune_config_screen(&2, &1))
      |> drop_undersized_nav()

    # Whenever a per-user "settings" screen EXISTS (a real one), guarantee it
    # opens with the canonical platform AccountCard — so builds stop copying
    # the byte-identical "Account — name, avatar & units come from your
    # profile" card. Idempotent: a no-op when an AccountCard is already
    # present anywhere in the screen.
    ensure_account_card(ast)
  end

  def repair(other), do: other

  # ====================================================================
  # VACUOUS DETECTION
  # ====================================================================

  # Nav-reachable config-home screens whose subtree has no interactive content.
  defp vacuous_config_screens(ast) do
    screens = Map.get(ast, "screens", %{})

    if is_map(screens) and map_size(screens) > 0 do
      ast
      |> nav_items()
      |> Enum.filter(fn item ->
        is_map(item) and is_binary(item["screen"]) and
          normalize_name(item["screen"]) in @config_home_names
      end)
      |> Enum.map(& &1["screen"])
      |> Enum.uniq()
      |> Enum.filter(fn name ->
        case Map.get(screens, name) do
          %{} = screen -> not interactive?(screen)
          _ -> false
        end
      end)
    else
      []
    end
  end

  defp interactive?(%{} = node) do
    Enum.any?(@interactive_keys, &Map.has_key?(node, &1)) or
      node["type"] in @interactive_types or
      (node |> Map.values() |> Enum.any?(&interactive?/1))
  end

  defp interactive?(list) when is_list(list), do: Enum.any?(list, &interactive?/1)
  defp interactive?(_), do: false

  # ====================================================================
  # PRUNE
  # ====================================================================

  # Safe to remove only when nothing else depends on the screen: it isn't the
  # entry screen, isn't a role home, and no navigate-ish reference anywhere in
  # the doc (outside the nav items themselves) points at it.
  defp prunable?(ast, name) do
    Map.get(ast, "initial_screen") != name and name != Autogenesis.EventPages.after_screen() and
      name not in referenced_screens(ast)
  end

  defp prune_config_screen(ast, name) do
    screens = Map.get(ast, "screens", %{})

    ast
    |> Map.put("screens", Map.delete(screens, name))
    |> update_nav_items(fn items ->
      Enum.reject(items, fn item -> is_map(item) and item["screen"] == name end)
    end)
  end

  # fix_nav_integrity's invariant: a nav needs 2+ destinations. If the prune
  # left one (or zero) items, the nav is chrome without a choice — drop it.
  defp drop_undersized_nav(ast) do
    case Map.get(ast, "nav") do
      %{"items" => items} when is_list(items) and length(items) < 2 ->
        Map.delete(ast, "nav")

      _ ->
        ast
    end
  end

  # Every screen name the rest of the doc points at: navigate actions
  # ("screen"), set_local_fields "then_navigate", the "navigate_to" shorthand,
  # and role homes ("home"). Walks the whole doc EXCEPT nav items (whose
  # references we intend to remove alongside the screen). Conservative: any
  # hit blocks the prune.
  defp referenced_screens(ast) do
    ast
    |> Map.delete("nav")
    |> collect_refs(MapSet.new())
    |> MapSet.to_list()
  end

  defp collect_refs(%{} = node, acc) do
    acc =
      Enum.reduce(~w(then_navigate navigate_to home), acc, fn key, acc ->
        case Map.get(node, key) do
          s when is_binary(s) and s != "" -> MapSet.put(acc, s)
          _ -> acc
        end
      end)

    acc =
      case node do
        %{"type" => "navigate", "screen" => s} when is_binary(s) -> MapSet.put(acc, s)
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_refs/2)
  end

  defp collect_refs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_refs/2)

  defp collect_refs(_, acc), do: acc

  # ====================================================================
  # ACCOUNT CARD (unchanged behavior — real settings screens only)
  # ====================================================================

  # Prepend a platform AccountCard to the "settings" screen's Page when the
  # screen exists and doesn't already contain one. The card is platform-owned
  # (identity/units/timezone deep-link to profile settings), so the model never
  # rebuilds it. Only touches a Page-rooted settings screen; anything else is
  # left untouched.
  defp ensure_account_card(ast) when is_map(ast) do
    screens = Map.get(ast, "screens")

    with true <- is_map(screens),
         %{"type" => "Page"} = page <- Map.get(screens, @settings_screen),
         false <- has_account_card?(page) do
      kids =
        case Map.get(page, "children") do
          l when is_list(l) -> l
          _ -> []
        end

      new_page = Map.put(page, "children", [account_card() | kids])
      Map.put(ast, "screens", Map.put(screens, @settings_screen, new_page))
    else
      _ -> ast
    end
  end

  defp ensure_account_card(ast), do: ast

  # Deep string-walk for an existing AccountCard so we never double-inject
  # (authors may add their own, or a prior repair already did).
  defp has_account_card?(%{"type" => "AccountCard"}), do: true

  defp has_account_card?(%{} = m),
    do: m |> Map.values() |> Enum.any?(&has_account_card?/1)

  defp has_account_card?(list) when is_list(list),
    do: Enum.any?(list, &has_account_card?/1)

  defp has_account_card?(_), do: false

  defp account_card, do: %{"type" => "AccountCard"}

  # ====================================================================
  # HELPERS
  # ====================================================================

  defp normalize_name(s),
    do: s |> to_string() |> String.downcase() |> String.replace(~r/[^a-z]/, "")

  defp nav_items(ast) do
    case Map.get(ast, "nav") do
      %{"items" => items} when is_list(items) -> items
      _ -> []
    end
  end

  defp update_nav_items(ast, fun) do
    case Map.get(ast, "nav") do
      %{"items" => items} = nav when is_list(items) ->
        Map.put(ast, "nav", Map.put(nav, "items", fun.(items)))

      _ ->
        ast
    end
  end
end
