defmodule Autogenesis.NodeIdentity do
  @moduledoc """
  STABLE NODE IDENTITY — the rung-3 contract: the model authors structure,
  logic, and content; OWNERS author styling and visibility; the PLATFORM owns
  identity. Mechanically:

    • `stamp/1` assigns every UI node a persistent `"nid"` (stamped after
      every generation in AstRepair.repair_all; only missing ones are filled,
      so ids never churn under pure edit-mode operations).
    • `strip_for_model/1` removes `"nid"` + every owner-authored prop
      (accent/accent2/hidden) from the UI trees before an AST is embedded in
      ANY model round-trip (evolve context, fix_code) — the model can never
      drop, corrupt, or be confused by what it never sees, and the tokens are
      saved.
    • `reassociate_json/2` re-attaches ids + owner props onto the rewritten
      tree afterward, by a layered deterministic diff: exact shallow-content
      hash (document order for repeats) → unique (type, first identifying
      text) fingerprints → positional path+type. Unmatched new nodes keep
      their fresh stamps; unmatched old attachments DETACH (never guess —
      a detached style is two taps to restore, a misplaced one is a lie).
    • THE ARRANGEMENT IS KEPT, NOT HIDDEN (AI-DOOR-PLAN, Sep 22 2026). A
      Section's `phase` is something the model sees and may change, and when
      a rewrite DROPS it the old value comes back – only on a confident match
      (content hash or unique fingerprint), never the positional fallback.
      (`placement` was kept the same way until each page became its own
      screen, COMPONENT-CONTRACT-PLAN §1.)

  Confidence model: untouched nodes match exactly (the bulk of every tweak/
  addition evolve); edited nodes fall to heuristics; restructured regions
  correctly reset. All of it is platform code — testable with fixtures, no
  model behavior in the loop.

  Only the `screens`/`ui` subtrees are touched: actions also carry "type"
  keys and must never be stamped.
  """

  require Logger

  # "decor" (DECORATE-PLAN): the host's decorations are theirs – never shown
  # to a model, and re-attached to their block after a rewrite.
  @carried ~w(nid accent accent2 hidden decor)
  # Restored when a rewrite drops them; never stripped (see the moduledoc).
  @kept ~w(phase)
  @ident_keys ~w(id anchor title label content heading text)

  # ==========================================================================
  # STAMP
  # ==========================================================================

  @doc "Assign a nid to every UI node that lacks one. Idempotent."
  def stamp(ast) when is_map(ast) do
    rewrite_roots(ast, fn node ->
      case Map.get(node, "nid") do
        v when is_binary(v) and v != "" -> node
        _ -> Map.put(node, "nid", new_nid())
      end
    end)
  end

  def stamp(ast), do: ast

  @doc """
  Stamp a single UI subtree — same idempotent fill-missing rule as `stamp/1`,
  for nodes that don't live under the document-level `screens`/`ui` walkers
  (e.g. a server-materialized insert template about to be spliced into an
  audiences fork, which `stamp/1` deliberately never descends into).
  """
  def stamp_subtree(node) when is_map(node) do
    walk(node, "subtree", fn n, _path ->
      case Map.get(n, "nid") do
        v when is_binary(v) and v != "" -> n
        _ -> Map.put(n, "nid", new_nid())
      end
    end)
  end

  def stamp_subtree(other), do: other

  defp new_nid do
    :crypto.strong_rand_bytes(5) |> Base.encode32(case: :lower, padding: false)
  end

  # ==========================================================================
  # STRIP (the model-facing view)
  # ==========================================================================

  @doc """
  The model-facing form: UI trees without nid or owner props. Accepts and
  returns a JSON string (or a decoded map); anything else passes through.
  """
  def strip_for_model(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, ast} when is_map(ast) ->
        case Jason.encode(strip_for_model(ast)) do
          {:ok, encoded} -> encoded
          _ -> json
        end

      _ ->
        json
    end
  end

  def strip_for_model(ast) when is_map(ast) do
    rewrite_roots(ast, fn node -> Map.drop(node, @carried) end)
  end

  def strip_for_model(other), do: other

  # ==========================================================================
  # REASSOCIATE
  # ==========================================================================

  @doc "JSON-string form of reassociate/2; passes non-binaries through."
  def reassociate_json(old_json, new_json)
      when is_binary(old_json) and is_binary(new_json) do
    with {:ok, old_ast} <- Jason.decode(old_json),
         {:ok, new_ast} <- Jason.decode(new_json),
         repaired when is_map(repaired) <- reassociate(old_ast, new_ast),
         {:ok, encoded} <- Jason.encode(repaired) do
      encoded
    else
      _ -> new_json
    end
  end

  def reassociate_json(_old_json, new_json), do: new_json

  @doc """
  Carry nid + owner props from the old tree onto matching nodes of the new
  tree. Assumes the new tree is already stamped (fresh nids); matched nodes
  get their OLD nid + props merged over (owner values win), unmatched keep
  the fresh stamp.
  """
  def reassociate(old_ast, new_ast), do: reassociate(old_ast, new_ast, :preserve_style)

  @doc "An authored full surface spells out its own styles; carry only node identity in that mode."
  def reassociate(old_ast, new_ast, mode) when is_map(old_ast) and is_map(new_ast) do
    old_nodes = index_nodes(old_ast)
    new_nodes = index_nodes(new_ast)

    {matches, confident} = match_nodes(old_nodes, new_nodes)

    detached =
      old_nodes
      |> Enum.reject(fn %{path: p} -> Map.has_key?(matches, p) end)
      |> Enum.count(fn %{node: n} ->
        Enum.any?(~w(accent accent2 hidden decor), &Map.has_key?(n, &1))
      end)

    if detached > 0 do
      Logger.info("NodeIdentity: #{detached} owner-styled node(s) detached in rewrite")
    end

    # matches maps OLD path => NEW path; invert to NEW path => carried props.
    carried_by_new_path =
      for {old_path, new_path} <- matches, into: %{} do
        %{node: old_node} = Enum.find(old_nodes, &(&1.path == old_path))
        {new_path, Map.take(old_node, if(mode == :authored, do: ["nid"], else: @carried))}
      end

    # The arrangement: only across a confident match, and UNDER the new node –
    # a value the rewrite wrote itself wins; one it dropped comes back.
    kept_by_new_path =
      for {old_path, new_path} <- matches, mode != :authored, MapSet.member?(confident, old_path), into: %{} do
        %{node: old_node} = Enum.find(old_nodes, &(&1.path == old_path))
        {new_path, Map.take(old_node, @kept)}
      end

    rewrite_roots_with_path(new_ast, fn node, path ->
      node =
        case Map.get(kept_by_new_path, path) do
          kept when is_map(kept) and map_size(kept) > 0 -> Map.merge(kept, node)
          _ -> node
        end

      case Map.get(carried_by_new_path, path) do
        props when is_map(props) and map_size(props) > 0 -> Map.merge(node, props)
        _ -> node
      end
    end)
  end

  def reassociate(_old, new_ast, _mode), do: new_ast

  # --------------------------------------------------------------------------
  # Node indexing: every typed node in the UI roots, with its path, a shallow
  # content hash (children + carried props excluded, so a child edit never
  # breaks the parent's identity), and a (type, ident) fingerprint.
  # --------------------------------------------------------------------------

  defp index_nodes(ast) do
    ast
    |> collect_with_path()
    |> Enum.map(fn {path, node} ->
      %{path: path, node: node, hash: shallow_hash(node), fp: fingerprint(node)}
    end)
  end

  # The arrangement is left out too, so a rewrite that only dropped a
  # placement still matches its section by content.
  defp shallow_hash(node) do
    node
    |> Map.drop(@carried ++ @kept)
    |> Map.delete("children")
    |> :erlang.phash2()
  end

  defp fingerprint(node) do
    ident =
      Enum.find_value(@ident_keys, fn k ->
        case Map.get(node, k) do
          v when is_binary(v) and v != "" -> v
          _ -> nil
        end
      end)

    {to_string(Map.get(node, "type")), ident}
  end

  # Positional identity ignoring indexes-only differences is NOT wanted here:
  # the path includes indexes, so P3 matches "same slot, same type".
  defp path_type(%{path: path, node: node}),
    do: {strip_indexes(path), to_string(Map.get(node, "type"))}

  defp strip_indexes(path), do: path

  # --------------------------------------------------------------------------
  # Layered matching. Returns {%{old_path => new_path}, confident}, where
  # `confident` is the set of old paths matched by content or fingerprint –
  # everything but the positional fallback.
  # --------------------------------------------------------------------------

  defp match_nodes(old_nodes, new_nodes) do
    # Literal editors send back the IDs they read. Reserve them before trying
    # heuristics: another Page with the same shallow structure must never take
    # the ID of a Page that was deliberately moved or remained elsewhere.
    old_ids = Map.new(old_nodes, &{&1.node["nid"], &1.path})
    exact = for %{node: %{"nid" => id}, path: path} <- new_nodes,
                is_binary(id), id != "", old_path = old_ids[id], into: %{}, do: {old_path, path}
    matched_new = MapSet.new(Map.values(exact))
    old_rest = Enum.reject(old_nodes, &Map.has_key?(exact, &1.path))
    new_rest = Enum.reject(new_nodes, &MapSet.member?(matched_new, &1.path))
    {matches, old_rest, new_rest} = match_by(old_rest, new_rest, exact, & &1.hash)
    {matches, old_rest, new_rest} = match_unique_by(old_rest, new_rest, matches, & &1.fp)
    confident = matches |> Map.keys() |> MapSet.new()
    {matches, _old, _new} = match_unique_by(old_rest, new_rest, matches, &path_type/1)
    {matches, confident}
  end

  # Group both sides by key; pair off in document order (handles N identical
  # siblings stably).
  defp match_by(old_nodes, new_nodes, matches, keyf) do
    new_by_key = Enum.group_by(new_nodes, keyf)

    {matches, matched_old, matched_new} =
      old_nodes
      |> Enum.group_by(keyf)
      |> Enum.reduce({matches, MapSet.new(), MapSet.new()}, fn {key, olds}, acc ->
        news = Map.get(new_by_key, key, [])

        olds
        |> Enum.zip(news)
        |> Enum.reduce(acc, fn {o, n}, {m, mo, mn} ->
          {Map.put(m, o.path, n.path), MapSet.put(mo, o.path), MapSet.put(mn, n.path)}
        end)
      end)

    {matches, Enum.reject(old_nodes, &MapSet.member?(matched_old, &1.path)),
     Enum.reject(new_nodes, &MapSet.member?(matched_new, &1.path))}
  end

  # Match only keys that are UNIQUE on both sides (ambiguity → skip).
  defp match_unique_by(old_nodes, new_nodes, matches, keyf) do
    old_by = Enum.group_by(old_nodes, keyf)
    new_by = Enum.group_by(new_nodes, keyf)

    {matches, matched_old, matched_new} =
      Enum.reduce(old_by, {matches, MapSet.new(), MapSet.new()}, fn
        {key, [o]}, {m, mo, mn} = acc ->
          case Map.get(new_by, key) do
            [n] -> {Map.put(m, o.path, n.path), MapSet.put(mo, o.path), MapSet.put(mn, n.path)}
            _ -> acc
          end

        _, acc ->
          acc
      end)

    {matches, Enum.reject(old_nodes, &MapSet.member?(matched_old, &1.path)),
     Enum.reject(new_nodes, &MapSet.member?(matched_new, &1.path))}
  end

  # --------------------------------------------------------------------------
  # UI-root walkers. Typed maps only; actions/state/theme never touched.
  # --------------------------------------------------------------------------

  defp rewrite_roots(ast, fun),
    do: rewrite_roots_with_path(ast, fn node, _path -> fun.(node) end)

  defp rewrite_roots_with_path(ast, fun) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(
          ast,
          "screens",
          Map.new(screens, fn {name, root} ->
            {name, walk(root, "screens/#{name}", fun)}
          end)
        )

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", walk(ui, "ui", fun))
          _ -> ast
        end
    end
  end

  defp walk(v, path, fun) when is_map(v) do
    v = if is_map_key(v, "type"), do: fun.(v, path), else: v
    # JSON Schema's "type" identifies a scalar, not another rendered node.
    Map.new(v, fn
      {"agent_interaction", spec} -> {"agent_interaction", spec}
      {k, val} -> {k, walk(val, "#{path}/#{k}", fun)}
    end)
  end

  defp walk(v, path, fun) when is_list(v) do
    v |> Enum.with_index() |> Enum.map(fn {item, i} -> walk(item, "#{path}/#{i}", fun) end)
  end

  defp walk(v, _path, _fun), do: v

  defp collect_with_path(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Enum.flat_map(screens, fn {name, root} ->
          collect(root, "screens/#{name}", [])
        end)

      _ ->
        collect(Map.get(ast, "ui"), "ui", [])
    end
  end

  defp collect(v, path, acc) when is_map(v) do
    acc = if is_map_key(v, "type"), do: [{path, v} | acc], else: acc

    Enum.reduce(v, acc, fn
      {"agent_interaction", _spec}, a -> a
      {k, val}, a -> collect(val, "#{path}/#{k}", a)
    end)
  end

  defp collect(v, path, acc) when is_list(v) do
    v
    |> Enum.with_index()
    |> Enum.reduce(acc, fn {item, i}, a -> collect(item, "#{path}/#{i}", a) end)
  end

  defp collect(_v, _path, acc), do: acc
end
