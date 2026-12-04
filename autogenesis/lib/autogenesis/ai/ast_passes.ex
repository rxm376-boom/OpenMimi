defmodule Autogenesis.AI.AstPasses do
  @moduledoc """
  Mechanical AST passes run on every generation: UI root repairs, legacy styling migration, and the graceful-degradation fallback.

  Split out of `Autogenesis.AI` (CLEANUP-PLAN, section 7). Plumbing only: the
  doctrine, every note and every other text the model receives stay in `ai.ex`.
  """

  require Logger

  # Fix "Text: $state.X.humidity" -> "Humidity: $state.X.humidity"
  @self_ref_prefixes ~w(Text: Heading: Label: Content:)

  # Rule 3: a control that declares an `icon` AND carries the same idea as a
  # literal glyph in its label renders the symbol twice ("✓ I'm in ✓" — the
  # icon paints one check, the label's trailing ✓ paints another). Strip
  # check/cross/star/arrow glyphs from the EDGES of the label when an icon is
  # present. Only edge glyphs (a glyph mid-sentence is prose), and only when
  # something remains after stripping (a label that IS just the glyph means
  # the model wanted a glyph-only button — leave it).
  @edge_glyphs ~w(✓ ✔ ☑ ✗ ✕ ✖ ★ ☆ → ←)

  # ====================================================================
  # LEGACY STYLING MIGRATION
  # Auto-converts old-vocabulary props from the model's habits into the
  # new variant/tone system. Logs each rewrite for visibility.
  # ====================================================================

  @color_to_tone %{
    "blue" => "primary",
    "indigo" => "primary",
    "sky" => "info",
    "green" => "success",
    "emerald" => "success",
    "teal" => "success",
    "red" => "danger",
    "rose" => "danger",
    "pink" => "danger",
    "yellow" => "warning",
    "amber" => "warning",
    "orange" => "warning",
    "gray" => "neutral",
    "slate" => "neutral",
    "zinc" => "neutral"
  }

  @alert_variant_to_tone %{
    "error" => "danger",
    "success" => "success",
    "warning" => "warning",
    "info" => "info"
  }

  # Components where "style" is a REAL declared prop the renderer reads — the
  # basemap style (ast_renderer.dart `_map`/`_mapPicker`, default "osm-bright";
  # declared in ComponentReference). Stripping it here silently threw away every
  # basemap choice the model made, so these are exempt.
  @style_bearing_components ~w(Map MapPicker)

  # Run the mechanical UI repairs on every screen (or the single `ui` root for
  # legacy ASTs). Returns the AST with repaired roots.
  def repair_ast_roots(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        repaired = Map.new(screens, fn {name, root} -> {name, validate_and_repair_ast(root)} end)
        Map.put(ast, "screens", repaired)

      _ ->
        Map.put(ast, "ui", validate_and_repair_ast(Map.get(ast, "ui")))
    end
  end

  def repair_ast_roots(ast), do: ast

  defp validate_and_repair_ast(ast) do
    walk(ast)
  end

  defp walk(node) when is_map(node) do
    node
    |> repair_component_type()
    |> repair_self_referential_label()
    |> repair_button_glitches()
    |> repair_duplicate_glyphs()
    |> migrate_legacy_styling()
    |> Map.new(fn
      # Table "columns" and Form "fields" are DATA descriptors, not component
      # nodes — their "type" is a data/input type (number, text, select, date),
      # not a component. Walking them spams "Unrecognized component type" and,
      # worse, jaro-"corrects" a field's type:"select" into the Select COMPONENT,
      # which breaks the input. Leave both untouched.
      {"columns", v} -> {"columns", v}
      {"fields", v} -> {"fields", v}
      {k, v} -> {k, walk(v)}
    end)
  end

  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)
  defp walk(value), do: value

  # Fix "Heding" -> "Heading" via Jaro distance. Uses the canonical component
  # list from ComponentTypeValidator (single source of truth) — a stale local
  # copy here would false-warn valid components AND silently mis-correct close
  # ones (e.g. StatRow -> Stat).
  defp repair_component_type(%{"type" => type} = node) when is_binary(type) do
    if Autogenesis.ComponentTypeValidator.valid_component?(type) do
      node
    else
      case nearest_valid_component(type) do
        nil ->
          Logger.warning("Unrecognized component type: #{inspect(type)}")
          node

        suggestion ->
          Logger.info("Auto-correcting component type: #{type} -> #{suggestion}")
          Map.put(node, "type", suggestion)
      end
    end
  end

  defp repair_component_type(node), do: node

  defp nearest_valid_component(typo) do
    Autogenesis.ComponentTypeValidator.valid_components()
    |> Enum.map(fn c -> {c, String.jaro_distance(typo, c)} end)
    |> Enum.max_by(fn {_, score} -> score end, fn -> {nil, 0} end)
    |> case do
      {comp, score} when score > 0.85 -> comp
      _ -> nil
    end
  end

  defp repair_self_referential_label(%{"content" => content} = node) when is_binary(content) do
    case Enum.find(@self_ref_prefixes, &String.starts_with?(content, &1)) do
      nil ->
        node

      prefix ->
        rest = String.trim_leading(content, prefix) |> String.trim()

        case infer_label_from_path(rest) do
          nil ->
            Logger.warning("Self-referential label couldn't be repaired: #{content}")
            node

          better_label ->
            fixed = "#{better_label}: #{rest}"
            Logger.info("Auto-correcting label: #{inspect(content)} -> #{inspect(fixed)}")
            Map.put(node, "content", fixed)
        end
    end
  end

  defp repair_self_referential_label(node), do: node

  # Rule 1: Fix the "label" hallucination on Operator buttons
  defp repair_button_glitches(
         %{"type" => "Button", "label" => "label", "action_payload" => payload} = node
       )
       when is_binary(payload) do
    Logger.info("Auto-correcting 'label' hallucination to #{payload}")
    Map.put(node, "label", String.trim(payload))
  end

  # Rule 2: Fix Korean "나" (or any mismatch) on Digit buttons
  defp repair_button_glitches(
         %{
           "type" => "Button",
           "action_id" => "press_digit",
           "label" => label,
           "action_payload" => payload
         } = node
       ) do
    if payload != label do
      Logger.info("Auto-correcting mismatched digit payload: #{payload} -> #{label}")
      Map.put(node, "action_payload", label)
    else
      node
    end
  end

  defp repair_button_glitches(node), do: node

  defp repair_duplicate_glyphs(%{"type" => type, "icon" => icon, "label" => label} = node)
       when type in ["Button", "Fab", "Link"] and is_binary(icon) and icon != "" and
              is_binary(label) do
    stripped = strip_edge_glyphs(label)

    if stripped != label and stripped != "" do
      Logger.info("Stripping duplicate glyph from label: #{inspect(label)} -> #{inspect(stripped)}")
      Map.put(node, "label", stripped)
    else
      node
    end
  end

  defp repair_duplicate_glyphs(node), do: node

  defp strip_edge_glyphs(label) do
    trimmed = String.trim(label)

    Enum.reduce(@edge_glyphs, trimmed, fn glyph, acc ->
      acc
      |> String.trim_leading(glyph)
      |> String.trim_trailing(glyph)
      |> String.trim()
    end)
  end

  defp migrate_legacy_styling(node) do
    node
    |> strip_dead_style()
    |> migrate_badge_color()
    |> migrate_statcard_trend_color()
    |> migrate_alert_variant()
    |> migrate_numeric_gap()
  end

  # Everywhere else "style" is dead — no other component reads it, so it only
  # bloats the AST. (This walk covers UI roots only; `theme.style` and the
  # `celebrate` action's "style" live outside the screen trees and are untouched.)
  defp strip_dead_style(%{"type" => type} = node)
       when type in @style_bearing_components,
       do: node

  defp strip_dead_style(%{"style" => _} = node) do
    Logger.info("Stripping dead 'style' field from #{node["type"]}")
    Map.delete(node, "style")
  end

  defp strip_dead_style(node), do: node

  # Badge: "color": "blue" -> "tone": "primary"
  defp migrate_badge_color(%{"type" => "Badge", "color" => color} = node) when is_binary(color) do
    tone = Map.get(@color_to_tone, String.downcase(color), "neutral")
    Logger.info("Migrating Badge color=#{color} -> tone=#{tone}")

    node
    |> Map.delete("color")
    |> Map.put_new("tone", tone)
  end

  defp migrate_badge_color(node), do: node

  # StatCard: "trend_color": "green" -> "trend_tone": "success"
  defp migrate_statcard_trend_color(%{"type" => "StatCard", "trend_color" => color} = node)
       when is_binary(color) do
    tone = Map.get(@color_to_tone, String.downcase(color), "neutral")
    Logger.info("Migrating StatCard trend_color=#{color} -> trend_tone=#{tone}")

    node
    |> Map.delete("trend_color")
    |> Map.put_new("trend_tone", tone)
  end

  defp migrate_statcard_trend_color(node), do: node

  # Alert: "variant": "error" -> "tone": "danger", "variant": "soft"
  defp migrate_alert_variant(%{"type" => "Alert", "variant" => variant} = node)
       when is_binary(variant) do
    case Map.get(@alert_variant_to_tone, variant) do
      nil ->
        node

      tone ->
        Logger.info("Migrating Alert variant=#{variant} -> tone=#{tone}, variant=soft")

        node
        |> Map.put("tone", tone)
        |> Map.put("variant", "soft")
    end
  end

  defp migrate_alert_variant(node), do: node

  # Convert numeric gap (legacy from old prompt) into semantic
  defp migrate_numeric_gap(%{"gap" => g} = node) when is_integer(g) do
    semantic =
      cond do
        g <= 1 -> "none"
        g <= 3 -> "tight"
        g >= 6 -> "loose"
        true -> "normal"
      end

    Logger.info("Migrating numeric gap=#{g} -> #{semantic}")
    Map.put(node, "gap", semantic)
  end

  defp migrate_numeric_gap(node), do: node

  # Pull the last segment of a $state.X.Y path and title-case it
  defp infer_label_from_path(text) do
    case Regex.run(~r/\$state\.[^.]+\.([a-z_]+)/, text) do
      [_, field] ->
        field
        |> String.replace("_", " ")
        |> String.split(" ")
        |> Enum.map_join(" ", &String.capitalize/1)

      _ ->
        nil
    end
  end

  # ====================================================================
  # FALLBACK / GRACEFUL DEGRADATION
  # ====================================================================

  # Flag this generation as fallen-back (so record_generation_cost logs it
  # success=false and writes a build_failures row with the reason), then return
  # the fallback AST. Called at every circuit-breaker in finalize_ast.
  # Best-effort: a failed notify must never take the generation down with it,
  # and the label is re-sent as part of the final build_persisted payload
  # regardless. Same topic the create path already broadcasts on.
  def broadcast_intake_label(build_id) do
    owner_id = Process.get(:gen_owner_id)

    if owner_id do
      build = Autogenesis.Sandbox.get_build!(build_id)

      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "user_builds_#{owner_id}",
        {:build_labeled, build}
      )
    end

    :ok
  rescue
    e ->
      Logger.warning("intake label broadcast failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  # CREATE-PLAN §2 — ONE GAP-FILLER, so "a value already on the row stands" is
  # written once rather than four times. `column` is the schema field to test,
  # `key` the details-changeset key to write, and `wrap` shapes a bare value
  # into the column's own type (a place is a `location` map, not a string).
  def put_gap(fields, current, column, key, value),
    do: put_gap(fields, current, column, key, value, & &1)

  # The address rides INSIDE location, next to a name that may be arriving in
  # the same map or already on the row — so it merges into whichever location
  # this write will leave, and only when no address is there yet.
  def put_address_gap(fields, _current, nil), do: fields

  def put_address_gap(fields, current, address) do
    existing = Map.get(current, :location) || %{}

    if is_binary(existing["address"]) and existing["address"] != "" do
      fields
    else
      loc = Map.merge(existing, Map.get(fields, "location") || %{})
      Map.put(fields, "location", Map.put(loc, "address", address))
    end
  end

  def put_gap(fields, current, column, key, value, wrap) do
    cond do
      is_nil(value) -> fields
      not is_nil(Map.get(current, column)) -> fields
      true -> Map.put(fields, key, wrap.(value))
    end
  end

  def mark_fallback(stage, reason) do
    Process.put(:gen_fell_back, true)
    Process.put(:gen_fail_reason, {stage, reason})
    fallback_ast()
  end

  def fallback_ast() do
    # The "__build_failed__" marker lets finalize_generation route this through
    # the SAME failed-build path as a real failure, so the home tile shows
    # "Failed" instead of being stuck on the "Building…" placeholder. (The body
    # below is only a courtesy in case it's ever rendered directly.)
    """
    {
      "__build_failed__": true,
      "state": {},
      "actions": {},
      "ui": {
        "type": "Container",
        "padding": "loose",
        "children": [
          {
            "type": "Flex",
            "direction": "col",
            "justify": "center",
            "align": "center",
            "gap": "loose",
            "children": [
              {
                "type": "Icon",
                "name": "warning",
                "size": "xl",
                "tone": "warning"
              },
              {
                "type": "Heading",
                "level": 2,
                "content": "Whoa, that's a complex idea!",
                "align": "center"
              },
              {
                "type": "Text",
                "content": "The AI was a bit overwhelmed by the structural complexity of that request. Try simplifying your prompt or requesting a slightly different app layout.",
                "tone": "muted",
                "align": "center"
              }
            ]
          }
        ]
      }
    }
    """
  end
end
