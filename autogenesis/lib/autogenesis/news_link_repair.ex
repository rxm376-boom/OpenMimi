defmodule Autogenesis.NewsLinkRepair do
  @moduledoc """
  Mechanical repair: every news/article feed must be tappable through to its
  source.

  News data always carries a "url" (the `news` topic extracts the source link
  from the RSS feed), but the model often renders a feed with no way to reach it
  — a dead headline. Rather than bounce that to fix_code (an LLM round-trip, bad
  UX and cost), we wire it here: a List bound to a `news` fetch target whose row
  has no `action_id` gets an `open_url` action pointed at the row's
  `$<iterator>.url`, so the whole row opens the source in an in-app browser.

  Conservative by design:
    * Only Lists bound to a `news` fetch target (or a derived key sourced from
      one) — so non-news lists that happen to carry a url are left alone.
    * Only rows with NO existing `action_id` — never clobbers a
      navigate-to-detail or other intent the author set deliberately.
    * Only `MediaRow`/`Card` rows (the tappable news-row components).

  Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  @open_action_id "_open_source"

  def repair(ast) when is_map(ast) do
    targets = news_targets(ast)

    if MapSet.size(targets) == 0 do
      ast
    else
      {roots, added?} = walk_roots(ast, targets)

      ast =
        case Map.get(ast, "screens") do
          s when is_map(s) and map_size(s) > 0 -> Map.put(ast, "screens", roots)
          _ -> Map.put(ast, "ui", roots)
        end

      if added?, do: ensure_action(ast), else: ast
    end
  end

  def repair(ast), do: ast

  # ====================================================================
  # NEWS TARGETS
  # ====================================================================
  # State keys that hold news/article data: the target of any fetch_data with
  # topic "news", plus derived keys sourced (transitively) from one of those —
  # so a filtered/sorted news list still counts.

  defp news_targets(ast) do
    base =
      ast
      |> Map.get("actions", %{})
      |> Map.values()
      |> Enum.flat_map(fn
        %{"type" => "fetch_data", "topic" => "news", "target" => t} when is_binary(t) -> [t]
        _ -> []
      end)
      |> MapSet.new()

    expand_derived(Map.get(ast, "derived_keys", %{}), base)
  end

  defp expand_derived(derived, set) when is_map(derived) and map_size(derived) > 0 do
    # Fixpoint (capped) so chained derived (filter of a sort of news) resolves.
    Enum.reduce(1..5, set, fn _, acc ->
      Enum.reduce(derived, acc, fn {k, spec}, a ->
        src = is_map(spec) && spec["source"]

        if is_binary(src) and MapSet.member?(a, root(src)),
          do: MapSet.put(a, k),
          else: a
      end)
    end)
  end

  defp expand_derived(_, set), do: set

  defp root(s) do
    s
    |> String.replace_prefix("$state.", "")
    |> String.replace_prefix("$", "")
    |> String.split(".")
    |> List.first()
  end

  # ====================================================================
  # WALK + WIRE
  # ====================================================================

  defp walk_roots(ast, targets) do
    case Map.get(ast, "screens") do
      s when is_map(s) and map_size(s) > 0 ->
        Enum.reduce(s, {%{}, false}, fn {name, node}, {acc, a} ->
          {r, a2} = wire(node, targets)
          {Map.put(acc, name, r), a or a2}
        end)

      _ ->
        wire(Map.get(ast, "ui", %{}), targets)
    end
  end

  defp wire(node, targets) when is_map(node) do
    {node, added_self} =
      if news_list?(node, targets), do: wire_template(node), else: {node, false}

    {node, added_children} =
      case Map.get(node, "children") do
        kids when is_list(kids) ->
          {new_kids, a} =
            Enum.reduce(kids, {[], false}, fn c, {acc, aa} ->
              {r, a2} = wire(c, targets)
              {[r | acc], aa or a2}
            end)

          {Map.put(node, "children", Enum.reverse(new_kids)), a}

        _ ->
          {node, false}
      end

    {node, added_template} =
      case Map.get(node, "template") do
        t when is_map(t) ->
          {r, a} = wire(t, targets)
          {Map.put(node, "template", r), a}

        _ ->
          {node, false}
      end

    {node, added_self or added_children or added_template}
  end

  defp wire(list, targets) when is_list(list) do
    {r, a} =
      Enum.reduce(list, {[], false}, fn c, {acc, aa} ->
        {x, a2} = wire(c, targets)
        {[x | acc], aa or a2}
      end)

    {Enum.reverse(r), a}
  end

  defp wire(node, _targets), do: {node, false}

  defp news_list?(%{"type" => "List", "data_source" => ds, "template" => t}, targets)
       when is_binary(ds) and is_map(t),
       do: MapSet.member?(targets, root(ds))

  defp news_list?(_, _), do: false

  # Make the row open its source — only when it has no action_id (don't clobber a
  # navigate/other intent) and is a tappable row component.
  defp wire_template(%{"template" => t} = node) do
    if not Map.has_key?(t, "action_id") and Map.get(t, "type") in ["MediaRow", "Card"] do
      iter = Map.get(node, "iterator", "item")

      t2 =
        t
        |> Map.put("action_id", @open_action_id)
        |> Map.put("action_payload", "$#{iter}.url")

      {Map.put(node, "template", t2), true}
    else
      {node, false}
    end
  end

  defp ensure_action(ast) do
    actions = Map.get(ast, "actions", %{})

    if Map.has_key?(actions, @open_action_id) do
      ast
    else
      Map.put(ast, "actions", Map.put(actions, @open_action_id, %{"type" => "open_url"}))
    end
  end
end
