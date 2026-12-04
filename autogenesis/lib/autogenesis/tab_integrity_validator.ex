defmodule Autogenesis.TabIntegrityValidator do
  @moduledoc """
  Validates and optionally auto-repairs tab/TabPanel correspondence.

  Validate: every tab name declared in a Tabs component must have a
            matching TabPanel (same `match_tab` value) somewhere in the UI.
  Repair:   for any missing TabPanel, append a stub TabPanel to the same
            parent container that holds the Tabs widget. The stub is an
            empty Container, which renders cleanly and lets users evolve
            content into it later.
  """

  # ====================================================================
  # VALIDATE (read-only)
  # ====================================================================

  def validate(ast) do
    ui = %{"children" => Autogenesis.AstRoots.roots(ast)}
    required_tabs = extract_declared_tabs(ui) |> MapSet.new()
    implemented_panels = extract_implemented_panels(ui) |> MapSet.new()
    missing_panels = MapSet.difference(required_tabs, implemented_panels)

    if MapSet.size(missing_panels) == 0 do
      :ok
    else
      errors =
        Enum.map(missing_panels, fn tab ->
          "UI Structure Error: You declared a tab named '#{tab}' in the Tabs component, but forgot to generate a TabPanel with match_tab: '#{tab}'."
        end)

      {:error, errors}
    end
  end

  # ====================================================================
  # REPAIR (mutates the AST to fix missing TabPanels)
  #
  # Returns the (possibly modified) AST. Idempotent: calling it on an
  # already-valid AST is a no-op.
  # ====================================================================

  def repair(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        repaired =
          Map.new(screens, fn {name, root} -> {name, repair_root(root)} end)

        Map.put(ast, "screens", repaired)

      _ ->
        Map.put(ast, "ui", repair_root(Map.get(ast, "ui", %{})))
    end
  end

  defp repair_root(ui) do
    required_tabs = extract_declared_tabs(ui) |> MapSet.new()
    implemented_panels = extract_implemented_panels(ui) |> MapSet.new()
    missing_panels = MapSet.difference(required_tabs, implemented_panels)

    if MapSet.size(missing_panels) == 0 do
      ui
    else
      inject_missing_panels(ui, missing_panels)
    end
  end

  # Find every container whose children include a Tabs widget; append stub
  # TabPanels for missing tab names into that same children list.
  defp inject_missing_panels(node, missing) when is_map(node) do
    children = Map.get(node, "children")

    node =
      if is_list(children) do
        # If this container holds a Tabs widget, append stubs for any
        # missing tabs it declares.
        tabs_in_children =
          children
          |> Enum.filter(fn c -> is_map(c) and c["type"] == "Tabs" end)
          |> Enum.flat_map(fn c -> c["tabs"] || [] end)
          |> MapSet.new()

        needed_here = MapSet.intersection(tabs_in_children, missing)

        new_children =
          if MapSet.size(needed_here) > 0 do
            stubs = Enum.map(needed_here, &stub_panel/1)
            children ++ stubs
          else
            children
          end

        # Recurse into each child after appending stubs.
        recursed = Enum.map(new_children, &inject_missing_panels(&1, missing))
        Map.put(node, "children", recursed)
      else
        node
      end

    # Recurse into template (for List nodes).
    case Map.get(node, "template") do
      nil -> node
      template -> Map.put(node, "template", inject_missing_panels(template, missing))
    end
  end

  defp inject_missing_panels(list, missing) when is_list(list),
    do: Enum.map(list, &inject_missing_panels(&1, missing))

  defp inject_missing_panels(other, _missing), do: other

  defp stub_panel(match_tab) do
    %{
      "type" => "TabPanel",
      "current_tab" => "$state.current_tab",
      "match_tab" => match_tab,
      "children" => [
        %{
          "type" => "Container",
          "padding" => "normal",
          "children" => [
            %{
              "type" => "EmptyState",
              "icon" => "📋",
              "title" => "Nothing here yet",
              "subtitle" => "Switch tabs or evolve this app to add content."
            }
          ]
        }
      ]
    }
  end

  # ====================================================================
  # WALKERS (unchanged from the original validator)
  # ====================================================================

  defp extract_declared_tabs(node) when is_map(node) do
    current = if node["type"] == "Tabs", do: node["tabs"] || [], else: []
    children = Enum.flat_map(node, fn {_k, v} -> extract_declared_tabs(v) end)
    current ++ children
  end

  defp extract_declared_tabs(list) when is_list(list),
    do: Enum.flat_map(list, &extract_declared_tabs/1)

  defp extract_declared_tabs(_), do: []

  defp extract_implemented_panels(node) when is_map(node) do
    current =
      if node["type"] == "TabPanel" and is_binary(node["match_tab"]) do
        [node["match_tab"]]
      else
        []
      end

    children = Enum.flat_map(node, fn {_k, v} -> extract_implemented_panels(v) end)
    current ++ children
  end

  defp extract_implemented_panels(list) when is_list(list),
    do: Enum.flat_map(list, &extract_implemented_panels/1)

  defp extract_implemented_panels(_), do: []
end