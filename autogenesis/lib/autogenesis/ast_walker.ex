defmodule Autogenesis.AstWalker do
  @moduledoc """
  THE shared UI-tree walker. Every validator (and any other read-only pass)
  that needs to visit UI nodes must descend through `child_nodes/1` /
  `reduce_nodes/3` instead of hand-rolling `children` + `template` recursion.

  WHY: components can carry renderable nodes in slots BEYOND the universal
  "children"/"template" — and a hand-rolled walk silently skips them, so
  invalid nodes inside (say) a TabView tab bypass every validator and
  surface only at render time, where the client's error boundary quietly
  eats them. Nothing routes to fix_code; the failure is invisible. One
  walker, one slot registry, and a new slotted component fixes every
  validator at once.

  SLOT REGISTRY (verified against the renderer's builders):
    * every component      — "children" (list of nodes), "template" (node)
    * TabView              — tabs[].children / tabs[].content (nodes per tab)
    * SplitView            — master, detail (single nodes)
    * Match                — cases{<value> => node}, default (branch nodes)
    * platform parts       — slots{<name> => [nodes]} on every type in
                             `ComponentReference.part_contracts/0` (the Rsvp
                             first; COMPONENT-CONTRACT-PLAN §4)

  Deliberately NOT slots (their entries are data/specs, not UI nodes —
  descending them would false-flag records as invalid components):
  Form "fields", DetailView "fields"/"actions", StatRow/Menu/Toolbar
  "items"/"menu", Kanban "columns", Wizard "steps" (labels; its pages are
  ordinary "children").

  Reads go through `reduce_nodes/3`; NODE-LOCAL rewrites (a repair that maps
  each node independently) go through `map_ast/2`, which rebuilds the tree
  descending the SAME slots — so slot knowledge lives here and nowhere else.
  Structural repairs that add/remove/move nodes keep their own transforms.
  """

  alias Autogenesis.{AstRoots, ComponentReference}

  # Defensive cap — a pathological/adversarial AST can't blow the stack.
  @max_depth 200

  @doc """
  All DIRECT child UI nodes of a node: the universal children/template plus
  the component's extra slots. Non-map entries are filtered (they render as
  text/labels, never as components).
  """
  def child_nodes(node), do: Enum.map(child_entries(node), fn {_path, child} -> child end)

  @doc "Child UI nodes paired with their actual relative document paths."
  def child_entries(node) when is_map(node) do
    entries(node["children"], ["children"]) ++
      single_entry(node["template"], ["template"]) ++ extra_entries(node["type"], node)
  end

  def child_entries(_), do: []

  defp entries(value, path) when is_list(value) do
    for {child, i} <- Enum.with_index(value), is_map(child), do: {path ++ [i], child}
  end

  defp entries(value, path), do: single_entry(value, path)
  defp single_entry(value, path) when is_map(value), do: [{path, value}]
  defp single_entry(_, _), do: []

  @doc """
  Depth-first reduce over EVERY UI node in the AST — all screens (or the
  legacy single "ui" root), every slot. `fun` receives (node, acc).
  """
  def reduce_nodes(ast, acc, fun) when is_map(ast) and is_function(fun, 2) do
    ast
    |> AstRoots.roots()
    |> Enum.reduce(acc, &reduce_node(&1, &2, fun))
  end

  def reduce_nodes(_ast, acc, _fun), do: acc

  @doc "Depth-first reduce over a single node and its descendants."
  def reduce_node(node, acc, fun, depth \\ 0)

  def reduce_node(_node, acc, _fun, depth) when depth > @max_depth, do: acc

  def reduce_node(node, acc, fun, depth) when is_map(node) do
    acc = fun.(node, acc)

    node
    |> child_nodes()
    |> Enum.reduce(acc, &reduce_node(&1, &2, fun, depth + 1))
  end

  def reduce_node(_node, acc, _fun, _depth), do: acc

  # ====================================================================
  # REWRITE (node-local transforms)
  # ====================================================================

  @doc """
  Rebuild the AST applying `fun` to EVERY UI node — all roots (screens or the
  legacy "ui"), every slot. `fun` receives a node map and must return a node
  map. The rewrite counterpart of reduce_nodes/3, for repairs that transform
  nodes independently (e.g. snapping enum props).
  """
  def map_ast(ast, fun) when is_map(ast) and is_function(fun, 1) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(
          ast,
          "screens",
          Map.new(screens, fn {k, v} -> {k, map_node(v, fun)} end)
        )

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", map_node(ui, fun))
          _ -> ast
        end
    end
  end

  def map_ast(ast, _fun), do: ast

  @doc "Apply `fun` to a node and (recursively) every node in its slots."
  def map_node(node, fun, depth \\ 0)

  def map_node(node, _fun, depth) when depth > @max_depth, do: node

  def map_node(node, fun, depth) when is_map(node) do
    node
    |> fun.()
    |> map_slot_list("children", fun, depth)
    |> map_slot_node("template", fun, depth)
    |> map_extra_slots(fun, depth)
  end

  def map_node(other, _fun, _depth), do: other

  defp map_slot_list(node, key, fun, depth) do
    case Map.get(node, key) do
      list when is_list(list) ->
        Map.put(
          node,
          key,
          Enum.map(list, fn
            child when is_map(child) -> map_node(child, fun, depth + 1)
            other -> other
          end)
        )

      _ ->
        node
    end
  end

  defp map_slot_node(node, key, fun, depth) do
    case Map.get(node, key) do
      child when is_map(child) -> Map.put(node, key, map_node(child, fun, depth + 1))
      _ -> node
    end
  end

  defp map_extra_slots(%{"type" => "TabView"} = node, fun, depth) do
    case Map.get(node, "tabs") do
      tabs when is_list(tabs) ->
        Map.put(
          node,
          "tabs",
          Enum.map(tabs, fn
            tab when is_map(tab) ->
              tab
              |> map_slot_list("children", fun, depth)
              |> map_slot_list("content", fun, depth)

            other ->
              other
          end)
        )

      _ ->
        node
    end
  end

  defp map_extra_slots(%{"type" => "SplitView"} = node, fun, depth) do
    node
    |> map_slot_node("master", fun, depth)
    |> map_slot_node("detail", fun, depth)
  end

  defp map_extra_slots(%{"type" => "Match"} = node, fun, depth) do
    # A case branch (and "default") may be a single node OR a LIST of nodes —
    # models write branches as arrays constantly (a branch feels list-like),
    # and before this clause learned lists, every node inside a list-valued
    # branch bypassed ALL validators and repairs and surfaced only at render
    # time. Same one-walker principle as the moduledoc: fixing it here fixes
    # every consumer at once.
    node =
      case Map.get(node, "cases") do
        cases when is_map(cases) ->
          Map.put(
            node,
            "cases",
            Map.new(cases, fn
              {k, v} when is_map(v) ->
                {k, map_node(v, fun, depth + 1)}

              {k, v} when is_list(v) ->
                {k, Enum.map(v, fn el -> if is_map(el), do: map_node(el, fun, depth + 1), else: el end)}

              {k, v} ->
                {k, v}
            end)
          )

        _ ->
          node
      end

    case Map.get(node, "default") do
      d when is_list(d) ->
        Map.put(
          node,
          "default",
          Enum.map(d, fn el -> if is_map(el), do: map_node(el, fun, depth + 1), else: el end)
        )

      _ ->
        map_slot_node(node, "default", fun, depth)
    end
  end

  # A platform part's slots: every list under "slots" is nodes. Names the
  # contract does not declare are still descended, so what is inside them is
  # checked too; `PartSlotValidator` is what refuses the name.
  defp map_extra_slots(%{"type" => type, "slots" => slots} = node, fun, depth) when is_map(slots) do
    if ComponentReference.part_contract(type) do
      Map.put(
        node,
        "slots",
        Map.new(slots, fn
          {name, list} when is_list(list) ->
            {name, Enum.map(list, fn el -> if is_map(el), do: map_node(el, fun, depth + 1), else: el end)}

          other ->
            other
        end)
      )
    else
      node
    end
  end

  defp map_extra_slots(node, _fun, _depth), do: node

  # ====================================================================
  # EXTRA SLOTS (per component type)
  # ====================================================================

  defp extra_entries("TabView", %{"tabs" => tabs}) do
    for {path, tab} <- entries(tabs, ["tabs"]),
        key = if(tab["children"], do: "children", else: "content"),
        entry <- entries(tab[key], path ++ [key]),
        do: entry
  end

  defp extra_entries("SplitView", node) do
    Enum.flat_map(["master", "detail"], &single_entry(node[&1], [&1]))
  end

  defp extra_entries("Match", node) do
    cases = if is_map(node["cases"]), do: node["cases"], else: %{}
    Enum.flat_map(cases, fn {name, branch} -> entries(branch, ["cases", name]) end) ++
      entries(node["default"], ["default"])
  end

  defp extra_entries(type, %{"slots" => slots}) when is_map(slots) do
    if ComponentReference.part_contract(type) do
      for {name, children} <- slots, is_list(children),
          entry <- entries(children, ["slots", name]), do: entry
    else
      []
    end
  end

  defp extra_entries(_, _), do: []
end
