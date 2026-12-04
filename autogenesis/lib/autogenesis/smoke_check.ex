defmodule Autogenesis.SmokeCheck do
  @moduledoc """
  Deterministic post-mount checks: the AST evaluated against the build's REAL
  first state. Zero LLMs.

  The nine static validators check the AST's *shape*; nothing checked what
  the app actually looks like once data loads. Every "renders but broken"
  incident in the audit log (empty primary lists, error blobs in state,
  blank heroes) would have been caught by the rules below:

    1. error_blob      — a state key holds %{"error" => true} (a fetch failed
                         and nothing better was available)
    2. empty_list      — a List/Table binds a data_source that resolved EMPTY
                         and has no EmptyState sibling to explain it
    3. empty_chart     — a Chart binds an empty series (axes around nothing);
                         tolerated when an EmptyState/Skeleton sibling exists
    4. blank_hero      — a display-size Heading resolves to blank text, and is
                         neither gated nor bound to a key that fills in later
                         (a derived key, a collection_query / fetch target):
                         those are blank on day one BY DESIGN, not broken
    5. missing_root    — the UI references $state.<key> for a key that exists
                         neither in mounted state nor as a derived key

  Pure: `run(ast, mounted_state)` returns a list of issue maps
  (%{"check", "detail"}). Callers persist the report and log — observability
  first; gating/auto-fix can consume the same output later.
  """

  @doc "Run all checks. Returns [] when clean."
  def run(ast, state) when is_map(ast) and is_map(state) do
    derived_keys = ast |> Map.get("derived_keys", %{}) |> Map.keys() |> MapSet.new()

    error_blob_issues(state) ++
      ui_issues(ast, state, deferred_roots(ast, derived_keys)) ++
      missing_root_issues(ast, state, derived_keys)
  end

  # DAY-ONE KEYS: state roots that are blank at first mount BY DESIGN, because
  # something fills them later — a derived key over an empty collection, a
  # collection_query target before anyone has added a row, a fetch_data target
  # before the first fetch lands.
  #
  # This matters because SmokeCheck mounts a build at its FIRST state, where
  # every collection is empty by construction. On a brand-new two-person app,
  # "the partner's latest mood" is blank for the same reason the app has no
  # rows: nobody has used it yet. That is not a defect, and treating it as one
  # sends a correct app to fix_code — which is how a working build got replaced
  # by the "too complex" placeholder. (Same class of false positive the
  # iterator-scoped carve-out in check_empty_collection already guards against.)
  defp deferred_roots(ast, derived_keys) do
    ast
    |> Map.get("actions", %{})
    |> action_targets()
    |> MapSet.union(derived_keys)
  end

  # Walk every action shape that can WRITE a state key later: the target of a
  # query/fetch, and a collection name (the engine's auto-refresh rebinds by
  # name after each mutation). Recurses through the composite action shapes so
  # a query buried in a sequence step or a conditional branch still counts.
  defp action_targets(node) when is_map(node) do
    own =
      case node["type"] do
        t when t in ["collection_query", "fetch_data", "llm_prompt", "ai_extract"] ->
          [node["target"], node["collection"]]

        "fetch_bundle" ->
          case node["sources"] do
            l when is_list(l) -> Enum.map(l, & &1["target"])
            _ -> []
          end

        _ ->
          []
      end
      |> Enum.filter(&is_binary/1)
      |> MapSet.new()

    node
    |> Map.values()
    |> Enum.reduce(own, fn v, acc -> MapSet.union(acc, action_targets(v)) end)
  end

  defp action_targets(l) when is_list(l),
    do: Enum.reduce(l, MapSet.new(), fn v, acc -> MapSet.union(acc, action_targets(v)) end)

  defp action_targets(_), do: MapSet.new()

  def run(_, _), do: []

  # ====================================================================
  # 1. ERROR BLOBS
  # ====================================================================

  defp error_blob_issues(state) do
    state
    |> Enum.filter(fn
      {_k, %{"error" => true}} -> true
      _ -> false
    end)
    |> Enum.map(fn {k, blob} ->
      %{
        "check" => "error_blob",
        "detail" =>
          "state.#{k} holds a fetch error (#{inspect(blob["message"])}) – the bound UI renders nothing useful"
      }
    end)
  end

  # ====================================================================
  # 2-4. UI WALK (parent-aware, so sibling EmptyState/Skeleton is visible)
  # ====================================================================

  defp ui_issues(ast, state, deferred) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.flat_map(&walk_node(&1, [], state, deferred))
  end

  defp walk_node(node, siblings, state, deferred) when is_map(node) do
    own =
      case node["type"] do
        t when t in ["List", "Table"] ->
          check_empty_collection(node, siblings, state, "empty_list")

        "Chart" ->
          check_empty_collection(node, siblings, state, "empty_chart")

        "Heading" ->
          check_blank_hero(node, state, deferred)

        _ ->
          []
      end

    children = list_children(node)

    nested =
      Enum.flat_map(children, fn child -> walk_node(child, children, state, deferred) end)

    # Walk non-children node values too (templates, TabPanels nested in maps).
    other_nested =
      node
      |> Enum.flat_map(fn
        {"children", _} -> []
        {_k, v} when is_map(v) -> walk_node(v, [], state, deferred)
        {_k, v} when is_list(v) -> Enum.flat_map(v, &walk_node(&1, v, state, deferred))
        _ -> []
      end)

    own ++ nested ++ other_nested
  end

  defp walk_node(_, _, _, _), do: []

  defp list_children(node) do
    case node["children"] do
      l when is_list(l) -> Enum.filter(l, &is_map/1)
      _ -> []
    end
  end

  defp check_empty_collection(node, siblings, state, check_name) do
    src = node["data_source"]
    resolved = resolve(src, state)

    cond do
      not is_binary(src) ->
        []

      # Iterator-scoped binding (e.g. "$grp.teams" inside a List template). We
      # can't resolve a per-row path against top-level state, and it populates
      # per-item at render time — so it's NOT statically "empty". Only $state.*
      # sources are checkable here. (This was a false positive that burned a
      # whole fix_code pass.)
      not String.starts_with?(String.trim(src), "$state") ->
        []

      is_list(resolved) and resolved != [] ->
        []

      # An inline "empty" prop (injected by EmptyStateValidator / authored) is a
      # valid fallback — it renders the empty-state on this very component.
      is_map(node["empty"]) ->
        []

      has_fallback_sibling?(siblings) ->
        []

      true ->
        [
          %{
            "check" => check_name,
            "detail" =>
              "#{node["type"]} bound to #{src} resolved EMPTY at first load and has no EmptyState sibling – users see a blank section with no explanation"
          }
        ]
    end
  end

  defp has_fallback_sibling?(siblings) do
    Enum.any?(siblings, fn s ->
      is_map(s) and s["type"] in ["EmptyState", "Skeleton"]
    end)
  end

  defp check_blank_hero(%{"display" => true} = node, state, deferred) do
    content = node["content"]

    cond do
      # The author already said "only render this when there is something to
      # render". A gated hero that resolves blank is a hero that isn't on screen.
      gated?(node) ->
        []

      # Blank because the app is NEW, not because it is broken — see
      # deferred_roots/2. Re-generating the AST cannot fix "nobody has posted a
      # mood yet", so sending this to fix_code is a guaranteed-wasted pass.
      deferred_binding?(content, deferred) ->
        []

      resolve(content, state) in [nil, ""] ->
        [
          %{
            "check" => "blank_hero",
            "detail" =>
              "display Heading bound to #{inspect(content)} resolves blank at first load – the hero renders empty"
          }
        ]

      true ->
        []
    end
  end

  defp check_blank_hero(_, _, _), do: []

  defp gated?(node) do
    Enum.any?(["show", "visible_when", "hidden_when"], fn k ->
      case Map.get(node, k) do
        v when is_binary(v) -> String.trim(v) != ""
        v -> v not in [nil, false]
      end
    end)
  end

  # True when EVERY $state root this binding reads is filled in later. A hero
  # mixing a deferred value with a static one that is blank is still a defect.
  defp deferred_binding?(content, deferred) when is_binary(content) do
    case collect_state_roots(content) do
      [] -> false
      roots -> Enum.all?(roots, &MapSet.member?(deferred, &1))
    end
  end

  defp deferred_binding?(_, _), do: false

  # ====================================================================
  # 5. MISSING STATE ROOTS
  # ====================================================================

  defp missing_root_issues(ast, state, derived_keys) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.flat_map(&collect_state_roots/1)
    |> Enum.uniq()
    |> Enum.reject(fn root ->
      Map.has_key?(state, root) or MapSet.member?(derived_keys, root)
    end)
    |> Enum.map(fn root ->
      %{
        "check" => "missing_root",
        "detail" =>
          "the UI references $state.#{root} but no such key exists in state or derived_keys – likely a typo or a forgotten fetch target"
      }
    end)
  end

  defp collect_state_roots(node) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_state_roots(v) end)

  defp collect_state_roots(l) when is_list(l), do: Enum.flat_map(l, &collect_state_roots/1)

  defp collect_state_roots(v) when is_binary(v) do
    Regex.scan(~r/\$state\.([a-zA-Z0-9_]+)/, v)
    |> Enum.map(fn [_, root] -> root end)
  end

  defp collect_state_roots(_), do: []

  # ====================================================================
  # RESOLUTION (server-side mini-resolver for whole-string $state paths)
  # ====================================================================

  defp resolve(value, state) when is_binary(value) do
    case String.split(value, " | ") do
      [path | _] -> resolve_path(String.trim(path), state)
    end
  end

  defp resolve(value, _state), do: value

  defp resolve_path("$state." <> rest, state) do
    rest
    |> String.split(".")
    |> Enum.reduce(state, fn
      _seg, nil -> nil
      seg, acc when is_map(acc) -> Map.get(acc, seg)
      seg, acc when is_list(acc) ->
        case Integer.parse(seg) do
          {i, ""} -> Enum.at(acc, i)
          _ -> nil
        end
      _seg, _ -> nil
    end)
  end

  defp resolve_path(other, _state), do: other

  # ====================================================================
  # GRACEFUL DEGRADE — the LAST-RESORT fix after fix_code attempts are spent.
  # Only the error_blob case is handled deterministically, because it's a
  # RUNTIME fetch failure (e.g. a 429) that re-generating the AST can't fix —
  # we clear it so the bound view falls back to its empty-state instead of
  # rendering garbage. Everything else (empty data, blank hero, missing root)
  # is an AST/content problem and is routed to fix_code by the caller, NOT
  # band-aided here.
  # ====================================================================
  def clear_error_blobs(state) when is_map(state) do
    cleared =
      Map.new(state, fn
        {k, %{"error" => true}} -> {k, nil}
        kv -> kv
      end)

    {cleared, cleared != state}
  end

  def clear_error_blobs(state), do: {state, false}
end
