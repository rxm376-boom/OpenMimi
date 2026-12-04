defmodule Autogenesis.InteractionValidator do
  @moduledoc """
  Interaction-integrity lints: tap targets and gestures.

  Two failure modes that render as "works but feels broken" and never surface as
  errors on their own — so they route to fix_code with an actionable message.

    1. TAP-SCOPE TRAP — a whole-surface tappable container (Card / HeroCard /
       Banner / Tile carrying an `action_id`) that ALSO nests its own
       interactive control: a form input (anything with a `bind`), or a
       Button/Link/PayButton/Fab with its own `action_id`. The two tap targets
       fight — tapping the inner control can fire the card's action (or the
       reverse), and screen readers announce two conflicting targets for one
       surface. Doctrine: ONE primary action per card. Fix by dropping the
       container's `action_id`, replacing the inner control with a
       non-interactive cue (Text/Overline), or moving the control out of the
       tappable surface.

    2. SWIPE WITHOUT A FALLBACK — a List whose `swipe_action` has no visible
       twin: nothing in the row template is wired to that same action_id. Swipe
       is invisible, pointer-only, and unreachable for keyboard / screen-reader
       users, so a swipe-only delete is undiscoverable and inaccessible.
       Gestures must be ADDITIVE. Fix by adding a visible affordance wired to the
       SAME action — an `actions: [...]` entry on the ListRow, a Menu item, or a
       trailing Button.

  Both walk only the UI roots (via AstRoots) and descend with the shared
  slot-aware AstWalker, so template/tab/pane slots are covered.
  """

  # Whole-surface tappable containers. ListRow / MediaRow are deliberately
  # EXCLUDED — they have designed tap + trailing-action slot semantics and the
  # renderer isolates the inner controls' gestures.
  @tappable ~w(Card HeroCard Banner Tile)

  # Buttons only count as a conflicting inner control when they carry their own
  # action_id (a label-only Button does nothing, so it is not a rival target).
  @interactive_button ~w(Button Link PayButton Fab)

  # Input-ish component types. Most also carry a `bind` (caught generically
  # below); listed for the few that can appear without one.
  @interactive_input ~w(
    TextInput SearchInput NumberInput TextArea Checkbox Toggle Select RadioGroup
    MultiSelect Slider Stepper DatePicker Rating SegmentedControl CustomFields
    TagInput RangeSlider StatusToggle CategoryField DateRangePicker MemberPicker
    FileInput SignaturePad VoiceRecorder BarcodeScanner MapPicker SlotPicker
    Form FormCard CollectionForm Calculator SpinWheel CounterRing
  )

  def validate(ast) when is_map(ast) do
    errors =
      Autogenesis.AstRoots.roots(ast)
      |> Enum.reduce([], fn root, acc -> walk(root, acc) end)

    case errors do
      [] -> :ok
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  def validate(_), do: :ok

  defp walk(node, errors) when is_map(node) do
    errors =
      errors
      |> check_tap_scope(node)
      |> check_swipe(node)

    node
    |> Autogenesis.AstWalker.child_nodes()
    |> Enum.reduce(errors, fn child, acc -> walk(child, acc) end)
  end

  defp walk(_, errors), do: errors

  # ------------------------------------------------------------ 1. tap scope
  defp check_tap_scope(errors, %{"type" => type} = node) when type in @tappable do
    if is_binary(Map.get(node, "action_id")) and has_interactive_descendant?(node) do
      [
        "Tap-scope conflict: a #{type} with action_id \"#{node["action_id"]}\" nests its own " <>
          "interactive control (a form input, or a Button/Link with its own action_id). The " <>
          "whole-surface tap and the inner control fight — tapping the control may fire the " <>
          "#{type}'s action, or vice-versa. Keep ONE primary action per card: drop the #{type}'s " <>
          "action_id, OR replace the inner control with a non-interactive cue (Text/Overline), OR " <>
          "move it out of the tappable surface."
        | errors
      ]
    else
      errors
    end
  end

  defp check_tap_scope(errors, _node), do: errors

  defp has_interactive_descendant?(container) do
    container
    |> Autogenesis.AstWalker.child_nodes()
    |> Enum.any?(&interactive_tree?/1)
  end

  defp interactive_tree?(node) when is_map(node) do
    interactive_node?(node) or
      (node |> Autogenesis.AstWalker.child_nodes() |> Enum.any?(&interactive_tree?/1))
  end

  defp interactive_tree?(_), do: false

  defp interactive_node?(%{"type" => type} = node) do
    Map.has_key?(node, "bind") or
      (type in @interactive_button and is_binary(Map.get(node, "action_id"))) or
      type in @interactive_input
  end

  defp interactive_node?(_), do: false

  # --------------------------------------------------------- 2. swipe fallback
  defp check_swipe(errors, %{"type" => "List"} = node) do
    swipe = Map.get(node, "swipe_action")
    tmpl = Map.get(node, "template")

    with true <- is_binary(swipe) and swipe != "",
         true <- is_map(tmpl),
         false <- MapSet.member?(collect_action_ids(tmpl, MapSet.new()), swipe) do
      [
        "Swipe without a fallback: a List fires \"#{swipe}\" only via swipe — nothing in its row " <>
          "template is wired to that action, so it is undiscoverable and unreachable for keyboard " <>
          "and screen-reader users. Gestures must be additive: add a visible affordance wired to " <>
          "the SAME action (an actions: [...] entry on the ListRow, a Menu item, or a trailing " <>
          "Button with action_id \"#{swipe}\")."
        | errors
      ]
    else
      _ -> errors
    end
  end

  defp check_swipe(errors, _node), do: errors

  # Every `action_id` value anywhere in the row template (including inside
  # `actions`/`menu` prop lists, which are NOT UI child nodes), so a visible
  # control wired to the swipe's action counts as the fallback regardless of how
  # it is nested.
  defp collect_action_ids(node, acc) when is_map(node) do
    acc =
      case Map.get(node, "action_id") do
        a when is_binary(a) -> MapSet.put(acc, a)
        _ -> acc
      end

    Enum.reduce(Map.values(node), acc, &collect_action_ids/2)
  end

  defp collect_action_ids(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_action_ids/2)

  defp collect_action_ids(_other, acc), do: acc
end
