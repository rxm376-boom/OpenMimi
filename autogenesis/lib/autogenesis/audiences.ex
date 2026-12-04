defmodule Autogenesis.Audiences do
  @moduledoc """
  Audience SURFACES (SPEC_audience_tiers.md, Phase 2) — one build, up to three
  trees, selected by the viewer's tier.

  ## Shape

  The base AST (everything except the top-level `"audiences"` key) IS the
  INTERNAL surface — today's single tree, unchanged. `"audiences"` optionally
  carries a FULL forked AST document for the external surface:

      {
        ...base ast (= internal surface)...,
        "audiences": {
          "external": { ...full AST... }    // link/public viewers (optional fork)
        }
      }

  A surface key that is ABSENT is **linked**: it renders the internal tree and
  evolves together with it. Unlinking IS the fork moment (`fork/2` deep-copies
  the base into the surface); re-linking (`relink/2`) discards the fork. A
  forked surface is a complete AST-shaped document, so validators, evolve,
  fix_code, NodeIdentity, and the renderer all work on it unchanged.

  ## Resolution (the linked-fallback chain)

      tier "private"  -> base   (the OWNER's tier; no fork of its own)
      tier "internal" -> base
      tier "external" -> audiences.external || base   (linked: the token/slug
                                                       IS the access — never a
                                                       sorry page here; sorry
                                                       stays a pure join-DENIAL
                                                       page)

  ## Sharing semantics

  Runtime app_state stays SINGLE and shared across surfaces (a fork's "state"
  map only contributes seed keys, exactly like an evolve-added key). Server-side
  automation — schedules, triggers fired by topic refreshes — runs from the BASE
  ast only; a dispatch executes against the DISPATCHING viewer's surface (their
  UI fired an action that surface defines).

  Surface trees never nest an `"audiences"` key of their own; every write path
  here strips it defensively.
  """

  @audiences_key "audiences"
  @forkable ~w(external)
  @surfaces ~w(internal external)

  @doc "Surface names that may hold a fork."
  def forkable, do: @forkable

  @doc "All surface names (internal is the base tree, never a fork)."
  def surfaces, do: @surfaces

  @doc "The base (internal-surface) tree: the AST minus the audiences map."
  def base(ast) when is_map(ast), do: Map.delete(ast, @audiences_key)
  def base(_), do: %{}

  @doc "The audiences map (%{} when none)."
  def forks(ast) when is_map(ast) do
    case Map.get(ast, @audiences_key) do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  def forks(_), do: %{}

  @doc "Is `surface` forked (present as a full tree) on this AST?"
  def forked?(ast, surface), do: is_map(Map.get(forks(ast), surface))

  @doc """
  Resolve the tree a viewer of `tier` sees, with the linked-fallback chain.
  Unknown/nil tiers resolve to the base tree (fail to the internal surface —
  the server never hands an external socket more than this function returns
  for "external", so the chain is UX selection, not the security boundary;
  join authorization is).
  """
  def resolve(ast, tier) when is_map(ast) do
    case tier do
      t when t in @forkable ->
        case Map.get(forks(ast), t) do
          fork when is_map(fork) -> strip(fork)
          _ -> base(ast)
        end

      _ ->
        base(ast)
    end
  end

  def resolve(_ast, _tier), do: %{}

  @doc """
  The runtime STATE namespace a viewer of `tier` reads and writes — the runtime
  twin of `resolve/2`'s linked-fallback chain. A tier that is a real fork on
  this doc gets its own namespace; a LINKED tier renders the base tree, so it
  shares the base's state and resolves to "internal". This is the key that
  `StateServer` (the app_state row) and `Collections` (the `surface` column)
  partition on, so two surfaces never share runtime state.
  """
  def state_namespace(ast, tier) when is_map(ast) and tier in @forkable do
    if forked?(ast, tier), do: tier, else: "internal"
  end

  def state_namespace(_ast, _tier), do: "internal"

  @doc """
  The AST tree that backs a runtime `namespace`: the fork for private/external
  (its own seeds + on_mount), the base for internal (and for a linked surface,
  whose namespace resolved to "internal").
  """
  def tree_for_namespace(ast, ns) when is_map(ast) and ns in @forkable do
    case Map.get(forks(ast), ns) do
      fork when is_map(fork) -> strip(fork)
      _ -> base(ast)
    end
  end

  def tree_for_namespace(ast, _ns) when is_map(ast), do: base(ast)
  def tree_for_namespace(_ast, _ns), do: %{}

  @doc """
  Fork `surface`: deep-copy the CURRENT base tree into it (the unlink moment).
  No-op when already forked — an accidental double-unlink must not clobber a
  customized fork with a fresh copy of internal.
  """
  def fork(ast, surface) when is_map(ast) and surface in @forkable do
    if forked?(ast, surface) do
      ast
    else
      Map.put(ast, @audiences_key, Map.put(forks(ast), surface, base(ast)))
    end
  end

  def fork(ast, _surface), do: ast

  @doc """
  Fork `surface` from a provided SEED TREE instead of a copy of the base.
  Same contract as `fork/2`:
  no-op when already forked, so a raced double-tap can't clobber a
  customization; the seed is stripped of any nested audiences key.
  Falls back to a plain `fork/2` when the seed is unusable.
  """
  def fork_from(ast, surface, seed)
      when is_map(ast) and surface in @forkable and is_map(seed) and map_size(seed) > 0 do
    if forked?(ast, surface) do
      ast
    else
      Map.put(ast, @audiences_key, Map.put(forks(ast), surface, strip(seed)))
    end
  end

  def fork_from(ast, surface, _seed), do: fork(ast, surface)

  @doc """
  Re-link `surface`: discard its fork (the confirm dialog lives client-side).
  Drops the audiences key entirely when it empties.
  """
  def relink(ast, surface) when is_map(ast) do
    remaining = Map.delete(forks(ast), surface)

    if map_size(remaining) == 0 do
      Map.delete(ast, @audiences_key)
    else
      Map.put(ast, @audiences_key, remaining)
    end
  end

  def relink(ast, _surface), do: ast

  @doc """
  The surface an EDIT (evolve/fix) addresses, normalized: editing a LINKED
  surface edits the internal tree (one evolve updates all linked — that is
  what linked means). Returns `{effective_audience, surface_tree}` where
  effective_audience is "internal" unless `audience` names an EXISTING fork.
  """
  def edit_surface(ast, audience) when is_map(ast) do
    if audience in @forkable and forked?(ast, audience) do
      {audience, strip(Map.get(forks(ast), audience))}
    else
      {"internal", base(ast)}
    end
  end

  def edit_surface(ast, _audience), do: {"internal", base(ast)}

  @doc """
  Splice an evolved `surface_tree` back into the full document. For
  "internal", the new tree replaces the base while the audiences map is
  carried over untouched (an internal evolve never touches forks — and never
  emits one: any model-emitted "audiences" key is stripped). For a forked
  surface, only that fork is replaced.
  """
  def splice(full_ast, "internal", surface_tree)
      when is_map(full_ast) and is_map(surface_tree) do
    case forks(full_ast) do
      f when map_size(f) == 0 -> strip(surface_tree)
      f -> Map.put(strip(surface_tree), @audiences_key, f)
    end
  end

  def splice(full_ast, audience, surface_tree)
      when is_map(full_ast) and is_map(surface_tree) and audience in @forkable do
    Map.put(full_ast, @audiences_key, Map.put(forks(full_ast), audience, strip(surface_tree)))
  end

  def splice(full_ast, _audience, _surface_tree), do: full_ast

  # ---------------------------------------------------------------- JSON string
  # The evolve pipeline moves ASTs as JSON strings; these wrap decode/encode so
  # callers stay one-liners. On any decode failure they degrade to identity
  # (never turn a working pipeline result into an error).

  @doc "edit_surface/2 over a raw JSON string. {effective_audience, surface_json}."
  def edit_surface_json(full_json, audience) when is_binary(full_json) do
    case Jason.decode(full_json) do
      {:ok, ast} when is_map(ast) ->
        {eff, tree} = edit_surface(ast, audience)
        {eff, Jason.encode!(tree)}

      _ ->
        {"internal", full_json}
    end
  end

  def edit_surface_json(other, _audience), do: {"internal", other}

  @doc """
  splice/3 over raw JSON strings. Returns the full spliced JSON, or the new
  surface JSON unchanged when the original document can't be decoded (an
  internal evolve of a fork-less build — the common case — is exactly that).
  """
  def splice_json(full_json, "internal", new_surface_json)
      when is_binary(full_json) and is_binary(new_surface_json) do
    with {:ok, full} when is_map(full) <- Jason.decode(full_json),
         f when map_size(f) > 0 <- forks(full),
         {:ok, tree} when is_map(tree) <- Jason.decode(new_surface_json) do
      Jason.encode!(splice(full, "internal", tree))
    else
      # No forks to carry (or undecodable original): the surface IS the doc.
      # Still strip a model-emitted "audiences" key so one can't enter sideways.
      _ -> strip_json(new_surface_json)
    end
  end

  def splice_json(full_json, audience, new_surface_json)
      when is_binary(full_json) and is_binary(new_surface_json) and audience in @forkable do
    with {:ok, full} when is_map(full) <- Jason.decode(full_json),
         {:ok, tree} when is_map(tree) <- Jason.decode(new_surface_json) do
      Jason.encode!(splice(full, audience, tree))
    else
      _ -> full_json
    end
  end

  def splice_json(full_json, _audience, _new_surface_json), do: full_json

  # -------------------------------------------------------- external read set
  # STATE-PROJECTION NARROWING (spec Phase 2 / Phase-1 leftover): external
  # viewers only receive state keys their surface REFERENCES. The reference
  # set is every `$state.<key>` token anywhere in the surface document, plus
  # the surface's own declared state seeds, derived key names, and every
  # action write target — a superset of what the UI can bind, so linked
  # surfaces (base tree) lose nothing they use, while member-only state that
  # only OTHER surfaces mention never reaches an external socket.

  @state_token ~r/\$state\.([A-Za-z0-9_]+)/

  @doc """
  The set (MapSet) of top-level state keys the given surface tree references,
  or `nil` when the tree is unusable (callers treat nil as "no narrowing" —
  fail open to Phase-1 behavior rather than blank a working app).
  """
  def referenced_state_keys(surface) when is_map(surface) and map_size(surface) > 0 do
    declared =
      (Map.get(surface, "state") || %{})
      |> map_keys()

    derived =
      (Map.get(surface, "derived_keys") || %{})
      |> map_keys()

    targets =
      (Map.get(surface, "actions") || %{})
      |> collect_targets([])

    scanned = scan_state_tokens(surface, [])

    MapSet.new(declared ++ derived ++ targets ++ scanned)
  end

  def referenced_state_keys(_), do: nil

  @doc """
  Narrow a shared-state map to the keys `allowed` (a MapSet from
  `referenced_state_keys/1`) — pass-through when allowed is nil.
  """
  def narrow_state(state, nil), do: state

  def narrow_state(state, %MapSet{} = allowed) when is_map(state) do
    Map.filter(state, fn {k, _v} -> MapSet.member?(allowed, k) end)
  end

  def narrow_state(state, _), do: state

  defp map_keys(m) when is_map(m), do: Enum.map(m, fn {k, _} -> to_string(k) end)
  defp map_keys(_), do: []

  # Every "target"/"clear_bind"/"source" style key an action writes or reads at
  # the top level of state. Kept deliberately broad: over-including keeps data
  # flowing; the gate that MATTERS (member-only reads) is scopes/StateProjection.
  defp collect_targets(node, acc) when is_map(node) do
    acc =
      Enum.reduce(["target", "clear_bind", "source", "direction_target", "append_to"], acc, fn
        k, a ->
          case Map.get(node, k) do
            v when is_binary(v) -> [strip_ns(v) | a]
            _ -> a
          end
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_targets(v, a) end)
  end

  defp collect_targets(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_targets/2)

  defp collect_targets(_other, acc), do: acc

  # "$state.foo.bar" -> "foo"; bare "foo" (action targets address state
  # directly) -> "foo"; other namespaces -> skip (empty entries filtered below).
  defp strip_ns("$state." <> rest), do: rest |> String.split(".") |> hd()
  defp strip_ns("$local." <> _), do: ""
  defp strip_ns("$context." <> _), do: ""
  defp strip_ns(bare) when is_binary(bare), do: bare |> String.split(".") |> hd()

  defp scan_state_tokens(node, acc) when is_map(node),
    do: Enum.reduce(node, acc, fn {_k, v}, a -> scan_state_tokens(v, a) end)

  defp scan_state_tokens(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &scan_state_tokens/2)

  defp scan_state_tokens(s, acc) when is_binary(s) do
    case Regex.scan(@state_token, s) do
      [] -> acc
      matches -> Enum.map(matches, fn [_, key] -> key end) ++ acc
    end
  end

  defp scan_state_tokens(_other, acc), do: acc

  # ------------------------------------------------------------------- private

  # A surface tree must never nest its own audiences map.
  defp strip(tree) when is_map(tree), do: Map.delete(tree, @audiences_key)
  defp strip(other), do: other

  defp strip_json(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{@audiences_key => _} = tree} -> Jason.encode!(strip(tree))
      _ -> json
    end
  end
end
