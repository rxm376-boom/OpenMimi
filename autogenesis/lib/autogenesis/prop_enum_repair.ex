defmodule Autogenesis.PropEnumRepair do
  @moduledoc """
  MECHANICAL repair for enum-valued props — no fix_code roundtrip.

  The renderer's variant/tone/spacing lookups silently fall back to a default
  on any unknown value, so a hallucinated "variant":"primary-outline" or
  "tone":"Success" ships as "works but wrong" with zero validator errors.
  This pass closes that gap the cheap way:

    1. case-insensitive exact match → snap to the canonical spelling
    2. Jaro distance >= 0.85 against the legal set → snap to the nearest
    3. otherwise → DROP the prop, so the renderer default applies EXPLICITLY
       (for component-specific enums, absent and unknown hit the SAME default
       branch, so the visual outcome is unchanged — minus the lie in the AST)

  EXCEPTION: the shared sets (tone, spacing scale) have different defaults
  for absent vs unknown (space() falls back to "normal" while an absent gap
  defaults per component; toneColor's default branch is the muted/neutral
  ramp while an absent tone often defaults to accent). Deleting those would
  CHANGE rendering, so unrecognizable values snap to the semantic default
  instead: spacing → "normal", tone → "neutral".

  Dynamic bindings ($state/$local/$item/$context…) pass through untouched —
  their values resolve at runtime and may legitimately live outside the set
  (tone_source/tone_map exist for data-driven color). Non-string values are
  left alone (the renderer tolerates them).

  Enum truth lives in ComponentReference (@prop_enums / @shared_prop_enums,
  code-grounded from the renderer's switches); this module never carries its
  own value lists. Tree descent goes through AstWalker.map_ast, so every
  slot (TabView tabs, SplitView panes, Match branches) is covered.
  """

  alias Autogenesis.{AstWalker, ComponentReference}
  require Logger

  # High bar on purpose: "primry"/"columm" snap; a genuinely different word
  # drops to the default instead of guessing.
  @snap_threshold 0.85

  # Shared props where absent ≠ unknown in the renderer — see moduledoc.
  @fallbacks %{
    "tone" => "neutral",
    "gap" => "normal",
    "padding" => "normal",
    "spacing" => "normal",
    "pad_x" => "normal",
    "pad_y" => "normal"
  }

  def repair(ast) when is_map(ast), do: AstWalker.map_ast(ast, &fix_node/1)
  def repair(ast), do: ast

  defp fix_node(%{"type" => type} = node) when is_binary(type) do
    type
    |> ComponentReference.enum_props_for()
    |> Enum.reduce(node, fn {prop, values}, acc -> fix_prop(acc, prop, values) end)
    |> fix_icons(type)
    |> fix_placement()
    |> fix_part_layout(type)
  end

  defp fix_node(node), do: node

  # PLACEMENT IS GONE (COMPONENT-CONTRACT-PLAN §1): each page is its own
  # screen, so a block no longer says which pages it shows on. A model that
  # still writes the old per-page map has it dropped rather than kept as a
  # key nothing reads.
  defp fix_placement(%{"placement" => _} = node), do: Map.delete(node, "placement")

  defp fix_placement(node), do: node

  # COMPONENT-CONTRACT-PLAN §4: the Rsvp's "layout" (full | compact) became
  # its first two presets. A tree, shell or model that still writes "layout"
  # is read as the preset it always meant, and the old key goes, so one node
  # never carries two answers to "how does it look".
  defp fix_part_layout(%{"layout" => layout} = node, "Rsvp") do
    node = Map.delete(node, "layout")

    if Map.has_key?(node, "preset"),
      do: node,
      else: Map.put(node, "preset", if(layout == "compact", do: "compact", else: "card"))
  end

  # COMPONENT-CONTRACT-PLAN §5: the host header's seven layouts became its
  # seven presets, name for name – the same one-answer move. A preset already
  # there wins and the old key goes.
  defp fix_part_layout(%{"layout" => layout} = node, "ProfileHeader") do
    cond do
      Map.has_key?(node, "preset") -> Map.delete(node, "layout")
      layout in ComponentReference.presets_for("ProfileHeader") -> node |> Map.delete("layout") |> Map.put("preset", layout)
      true -> node
    end
  end

  defp fix_part_layout(node, _type), do: node

  # ICONS — SNAP-ONLY. Icon props legally take emojis (which always render),
  # and an unknown name renders the neutral-dot placeholder — so we snap
  # near-misses ("trash_can" → "trash") and leave everything else untouched:
  # never drop, never default. "icon" is honored across components; "name" is
  # the Icon component's own prop.
  defp fix_icons(node, type) do
    node = snap_icon_prop(node, "icon")
    if type == "Icon", do: snap_icon_prop(node, "name"), else: node
  end

  defp snap_icon_prop(node, prop) do
    icon_names = ComponentReference.icon_names()

    case Map.get(node, prop) do
      value when is_binary(value) ->
        cond do
          value in icon_names -> node
          String.starts_with?(value, "$") -> node
          # Emojis / any non-ASCII: legal as-is, never "corrected".
          not Regex.match?(~r/^[\x20-\x7E]+$/, value) -> node
          true ->
            case snap(value, icon_names) do
              nil ->
                node

              snapped ->
                Logger.debug(
                  "PropEnumRepair: snapped #{node["type"]}.#{prop} icon " <>
                    "#{inspect(value)} -> #{inspect(snapped)}"
                )

                Map.put(node, prop, snapped)
            end
        end

      _ ->
        node
    end
  end

  defp fix_prop(node, prop, values) do
    case Map.get(node, prop) do
      value when is_binary(value) ->
        cond do
          value in values -> node
          String.starts_with?(value, "$") -> node
          true -> apply_snap(node, prop, value, values)
        end

      _ ->
        node
    end
  end

  defp apply_snap(node, prop, value, values) do
    case snap(value, values) do
      nil ->
        case Map.get(@fallbacks, prop) do
          nil ->
            Logger.debug(
              "PropEnumRepair: dropped #{node["type"]}.#{prop}=#{inspect(value)} (no near match)"
            )

            Map.delete(node, prop)

          fallback ->
            Logger.debug(
              "PropEnumRepair: defaulted #{node["type"]}.#{prop} #{inspect(value)} -> #{inspect(fallback)}"
            )

            Map.put(node, prop, fallback)
        end

      snapped ->
        Logger.debug(
          "PropEnumRepair: snapped #{node["type"]}.#{prop} #{inspect(value)} -> #{inspect(snapped)}"
        )

        Map.put(node, prop, snapped)
    end
  end

  defp snap(value, values) do
    down = String.downcase(value)

    case Enum.find(values, &(String.downcase(&1) == down)) do
      nil -> alias_of(down, values) || nearest(down, values)
      exact -> exact
    end
  end

  defp nearest(down, values) do
    {best, dist} =
      values
      |> Enum.map(&{&1, String.jaro_distance(down, String.downcase(&1))})
      |> Enum.max_by(fn {_, d} -> d end)

    if dist >= @snap_threshold, do: best
  end

  # ====================================================================
  # ALIASES — the compound values Jaro structurally cannot reach.
  #
  # Jaro is length-normalized with a match window of div(max_len, 2) - 1, so a
  # long compound never scores against the short word inside it:
  #
  #   "space-between" vs "between"  -> 0.553   (threshold 0.85)
  #   "flex-start"    vs "start"    -> 0.433
  #   "primary-outline" vs "primary"-> 0.822
  #
  # Worse, the nearest legal value by Jaro is often the WRONG one — "flex-start"
  # scores higher against "center" (0.600) than "start" — so simply lowering
  # @snap_threshold would snap confidently to the opposite meaning. The miss is
  # structural, not a tuning problem, and it needs an explicit table.
  #
  # Two families, both observed in real generations:
  #   CSS spellings — the model reaches for flexbox/CSS names for layout props.
  #   Semantic tone synonyms — "error"/"positive" are the common words for
  #   danger/success, and without a mapping they hit @fallbacks and a DANGER
  #   badge renders neutral grey, which is worse than dropping the prop.
  #
  # Every hit is confirmed against the prop's own legal set before it is used,
  # so an entry can never inject a value a prop does not accept (an "end" for a
  # prop with no "end" simply falls through to the Jaro pass).
  # ====================================================================
  @aliases %{
    # CSS / flexbox spellings
    "space-between" => "between",
    "space_between" => "between",
    "spacebetween" => "between",
    "space-around" => "around",
    "space_around" => "around",
    "space-evenly" => "evenly",
    "space_evenly" => "evenly",
    "flex-start" => "start",
    "flex_start" => "start",
    "flexstart" => "start",
    "flex-end" => "end",
    "flex_end" => "end",
    "flexend" => "end",
    "column-reverse" => "column",
    "column_reverse" => "column",
    "row-reverse" => "row",
    "row_reverse" => "row",
    "left" => "start",
    "right" => "end",
    "middle" => "center",
    "centre" => "center",
    "baseline" => "start",
    # Semantic tone synonyms
    "error" => "danger",
    "critical" => "danger",
    "destructive" => "danger",
    "negative" => "danger",
    "alert" => "warning",
    "caution" => "warning",
    "positive" => "success",
    "ok" => "success",
    "done" => "success",
    "complete" => "success",
    "primary-outline" => "outlined",
    "secondary-outline" => "outlined",
    "elevation" => "elevated",
    "flat" => "surface",
    "transparent" => "ghost",
    "none" => "ghost",
    "default" => "neutral",
    "grey" => "neutral",
    "gray" => "neutral"
  }

  defp alias_of(down, values) do
    with target when is_binary(target) <- Map.get(@aliases, down),
         hit when is_binary(hit) <-
           Enum.find(values, &(String.downcase(&1) == target)) do
      hit
    else
      _ -> nil
    end
  end
end
