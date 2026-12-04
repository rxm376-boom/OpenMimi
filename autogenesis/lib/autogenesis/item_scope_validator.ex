defmodule Autogenesis.ItemScopeValidator do
  @moduledoc """
  Rejects iterator references used outside an iterator scope.

  `$item` (and any custom List/Table `iterator` name) is the CURRENT ROW of a
  data iteration. It only has a value inside the row-rendering subtree of a data
  component — a `template`, or a data node's own row props (e.g. a Calendar's
  `title`/`subtitle`). Used anywhere else it resolves to null at render, so a
  Badge/Text/label silently goes blank: a "works-but-wrong" bug no other
  validator catches (StateBindingValidator deliberately exempts non-$state
  roots, and the renderer's error boundary swallows the empty value).

  Conservative by design — it flags ONLY when there is provably no iteration
  context, so it never false-positives on a legitimately-iterated row: a
  reference to an iterator token in a node is treated as valid if that node OR
  any ancestor carries a data/iteration field (see @data_fields). That
  over-approximates "in iterator scope" (it will not flag, say, a stray $item in
  a List's `empty` slot), which is the safe direction for a validator to err.

  ONE EXCEPTION to that over-approximation, because it let a whole class of dead
  app ship: a node whose TYPE never iterates does not open a scope, no matter
  what it declares. `{"type":"Card","data_source":"$state.players","iterator":"p"}`
  is the shape a generator reaches for when it wants "N composed cards" and the
  only templated repeater it knows is List (whose template is row-shaped). The
  renderer's `_card` never reads `data_source`, so ONE static card painted, every
  `$item` inside resolved to null, and every row button dispatched a null id —
  a blank card with dead controls, out of an AST that passed every validator.
  `data_source` on a Card was, in effect, a comment.

  Two checks close it. `data_context?/1` refuses to open a scope for a type in
  @never_iterates, so the `$item` reads inside surface as ordinary out-of-scope
  errors; and `claim_error/2` names the real mistake directly, so fix_code moves
  the data binding to a repeater instead of deleting the `$item`s. Both key off
  a SMALL, definitionally-closed list — pure layout, chrome and typography,
  types whose builders take `children` and nothing else — so the
  over-approximation stays intact everywhere it was earning its keep.

  A `template` map ALWAYS opens a scope, whatever the host type. That keeps this
  honest about Grid (which repeats `data_source` + `template`, and is otherwise
  a plain layout container) and about any container that gains a repeat later:
  the declared row template IS the evidence of iteration.

  ALSO covers the ACTIONS map, not just the UI tree. An action executes at
  DISPATCH, never inside a render iteration, so any iterator token in an action
  definition is dead: it resolves to null when the action runs. This is the
  "tap a row → empty detail screen" bug — a row correctly passes its datum via
  `action_payload`, but the navigate/set_local_fields action re-reads
  `$item.id` in its own `params`, which is null at dispatch, so the detail
  screen's `array_find` matches nothing and every field renders blank. The row
  in the UI tree looks fine; the deadness is entirely in the action. The fix is
  intent-level (read `$action_payload` instead of the iterator), so this is a
  validator catch that routes to fix_code, not a mechanical rewrite.
  """

  # Presence of any of these on a node marks it (and its subtree) a data context.
  @data_fields ~w(data_source data template items iterator options rows)

  # Types that NEVER iterate: their builders read `children` (or nothing) and
  # have no row loop at all, so a data binding on one is inert. Kept deliberately
  # short and obvious — every entry here is a pure layout/chrome/typography
  # container, verifiable by reading its builder in ast_renderer.dart. Anything
  # even arguably a data component is left OFF, because a false positive here
  # rejects a working app while the existing over-approximation only lets a
  # cosmetic blank through.
  #
  # Grid is NOT in this list: it repeats `data_source` + `template`. A Grid with
  # a data_source and NO template is still caught, by @claim_fields below.
  @never_iterates MapSet.new(~w(
    Page Band Container Section Card Modal Divider Spacer
    Toolbar PageHeader Form FormCard
    Heading Text Markdown Overline Badge Callout Banner Alert
    Button Link Stat StatCard
  ))

  # The fields whose presence on a @never_iterates node is the false claim. A
  # bare `data` / `options` / `items` is excluded: those are legitimate scalar
  # or option-bag props on several of these types, and only the row-iteration
  # spelling is the bug being caught.
  @claim_fields ~w(data_source iterator)

  @token_re ~r/\$([a-zA-Z_][a-zA-Z0-9_]*)/

  @spec validate(map()) :: :ok | {:error, [String.t()]}
  def validate(ast) when is_map(ast) do
    iters = iterator_names(ast)

    screen_errors =
      case Map.get(ast, "screens") do
        screens when is_map(screens) ->
          Enum.flat_map(screens, fn {screen, root} -> walk(root, false, iters, screen) end)

        _ ->
          []
      end

    action_errors = action_scope_errors(Map.get(ast, "actions"), iters)

    case Enum.uniq(screen_errors ++ action_errors) do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  # The default "item" plus every declared List/Table `iterator` name anywhere.
  defp iterator_names(ast) do
    ast
    |> find_iterators([])
    |> Enum.uniq()
    |> then(&MapSet.new(["item" | &1]))
  end

  defp find_iterators(node, acc) when is_map(node) do
    acc =
      case node["iterator"] do
        n when is_binary(n) and n != "" -> [n | acc]
        _ -> acc
      end

    Enum.reduce(Map.values(node), acc, &find_iterators/2)
  end

  defp find_iterators(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &find_iterators/2)

  defp find_iterators(_, acc), do: acc

  defp walk(node, in_ctx, iters, screen) when is_map(node) do
    eff = in_ctx or data_context?(node)

    self_errors =
      if eff do
        []
      else
        node
        |> Enum.flat_map(fn
          {key, value} when is_binary(value) ->
            value |> iterator_tokens(iters) |> Enum.map(fn tok -> {tok, key} end)

          _ ->
            []
        end)
        |> Enum.map(fn {tok, key} ->
          "Component <#{node["type"] || "node"}> on screen \"#{screen}\" reads \"$#{tok}\" " <>
            "in field `#{key}`, but $#{tok} is a data-row reference that only exists inside a " <>
            "List/Table row template (or another data component). Outside an iteration it " <>
            "renders blank — bind a $state/$local key, or move this into the row template " <>
            "that provides $#{tok}."
        end)
      end

    child_errors = node |> Map.values() |> Enum.flat_map(&walk(&1, eff, iters, screen))

    claim_error(node, screen) ++ self_errors ++ child_errors
  end

  defp walk(list, in_ctx, iters, screen) when is_list(list),
    do: Enum.flat_map(list, &walk(&1, in_ctx, iters, screen))

  defp walk(_, _, _, _), do: []

  defp data_context?(node) do
    cond do
      # A declared row template is iteration, whatever the host type is.
      is_map(node["template"]) -> true
      never_iterates?(node) -> false
      true -> Enum.any?(@data_fields, fn f -> Map.get(node, f) not in [nil, false] end)
    end
  end

  defp never_iterates?(node) do
    is_binary(node["type"]) and MapSet.member?(@never_iterates, node["type"])
  end

  # ====================================================================
  # CLAIM CHECK — a data binding on a type that has no row loop.
  # ====================================================================
  # Separate from the $item check on purpose: the $item errors describe the
  # SYMPTOM (blank fields), this describes the CAUSE. Emitting only the former
  # invites fix_code to delete the row references and keep the dead container.
  defp claim_error(node, screen) do
    claimed = Enum.filter(@claim_fields, fn f -> Map.get(node, f) not in [nil, false, ""] end)

    if never_iterates?(node) and claimed != [] and not is_map(node["template"]) do
      type = node["type"]

      [
        "Component <#{type}> on screen \"#{screen}\" declares #{Enum.map_join(claimed, " and ", &"`#{&1}`")}, " <>
          "but <#{type}> does not iterate — it renders its `children` once and ignores a data binding " <>
          "entirely. Nothing repeats, so every \"$item.*\" inside resolves to null: labels render blank " <>
          "and any action_payload built from \"$item.id\" dispatches a null id, silently matching no row. " <>
          "Use a repeater and move this node into its `template`: a `List` for full-width rows " <>
          "(`{\"type\":\"List\",\"data_source\":…,\"template\":{…}}`), or a `Grid` with `columns` when you want " <>
          "N composed cards side by side (`{\"type\":\"Grid\",\"columns\":2,\"data_source\":…," <>
          "\"template\":{\"type\":\"#{type}\",…}}`). If this node is meant to show ONE record, bind its fields " <>
          "to a $state/$local path or a derived key instead of a list."
      ]
    else
      []
    end
  end

  defp iterator_tokens(string, iters) do
    @token_re
    |> Regex.scan(string)
    |> Enum.map(fn [_, root] -> root end)
    |> Enum.filter(&MapSet.member?(iters, &1))
  end

  # ====================================================================
  # ACTION-SCOPE CHECK — iterator tokens inside the "actions" map.
  # ====================================================================
  # No render iteration exists at dispatch, so ANY iterator token in an
  # action definition (params, value_source, target, match_value, nested
  # sequence steps / conditional branches …) is dead. Scan every string in
  # each action term. Reuses iterator_tokens/2, so $row (collection_fetch's
  # per-row token, not an iterator name) is never flagged.
  defp action_scope_errors(actions, iters) when is_map(actions) do
    Enum.flat_map(actions, fn {action_id, action_def} ->
      action_def
      |> collect_action_iter_tokens(iters)
      |> Enum.uniq()
      |> Enum.map(fn tok ->
        "Action \"#{action_id}\" references \"$#{tok}\", a data-row token that only exists " <>
          "inside a List/Table row template. An action runs at dispatch, OUTSIDE any row, so " <>
          "$#{tok} resolves to null there — e.g. a navigate whose params read \"$#{tok}.id\" " <>
          "stores nothing, and the destination screen (an array_find on that id, a bound " <>
          "detail view) renders blank. Pass the row's value through the firing component's " <>
          "action_payload and read $action_payload here instead (params: {\"id\": \"$action_payload\"} " <>
          "when the row sends the id, or $action_payload.<field> when it sends the whole row)."
      end)
    end)
  end

  defp action_scope_errors(_actions, _iters), do: []

  defp collect_action_iter_tokens(node, iters) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_action_iter_tokens(v, iters) end)

  defp collect_action_iter_tokens(list, iters) when is_list(list),
    do: Enum.flat_map(list, &collect_action_iter_tokens(&1, iters))

  defp collect_action_iter_tokens(string, iters) when is_binary(string),
    do: iterator_tokens(string, iters)

  defp collect_action_iter_tokens(_, _iters), do: []
end
