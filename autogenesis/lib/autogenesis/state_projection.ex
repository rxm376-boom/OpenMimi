defmodule Autogenesis.StateProjection do
  @moduledoc """
  Server-side READ scoping — the authoritative complement to write-side
  enforcement (owner_only / host_only / open_to).

  The engine syncs one shared `$state` and, historically, fans the WHOLE thing
  out to every connected client. `visible_roles` / `visible_when` only gate what
  the RENDERER draws, so any confidential field placed in state was still
  delivered to every device (readable straight from the socket frame). That is a
  client-side illusion of privacy, not privacy.

  This module fixes that at the source: before state leaves the backend for a
  given viewer, it is projected down to only what that viewer is allowed to read.
  Enforced at EVERY egress point (join, get_state, dispatch reply, and the
  per-connection state_updated push), so a client cannot bypass it.

  ## Declaration — AST top-level "scopes"

  A map of `state key => rule`. Each rule may combine any of:

      "scopes": {
        "salaries": { "read_roles": ["manager"] },
        "notes":    { "row_scope": "author", "author_field": "author_id" },
        "roster":   { "hide_fields": { "phone": { "read_roles": ["owner"] },
                                       "email": { "read_roles": ["manager"] } } }
      }

    * `read_roles` — WHOLE-KEY gate. Only the owner, or a caller holding one of
      these (effective) roles, receives the key at all; for everyone else the key
      is dropped from their payload entirely.

    * `row_scope: "author"` (+ optional `author_field`, default `"caller_id"`) —
      ROW-LEVEL. For a list key, each caller receives only the rows whose
      `author_field` equals their own caller id. The owner receives all rows.

    * `hide_fields: %{field => %{read_roles: [...]}}` — FIELD-LEVEL redaction. For
      a list key, strips that field from every row for callers not permitted to
      read it. A field listed with no `read_roles` is owner-only. This is the
      correct home for PII (phone/email/address): the field never leaves the
      server for the wrong viewer.

    * `sealed_until: "<state key>"` (+ optional `author_field`, default
      `"created_by"`; optional `while_sealed: "own" | "none"`, default `"own"`) —
      TIME/CONDITION-GATED reads: the SEALED-BALLOT primitive. While the named
      flag is falsy in the CURRENT shared state, EVERY viewer — the hosts
      included, which is what "sealed" promises — receives only their OWN rows
      of the key (`while_sealed: "own"`), or nothing at all (`"none"`); a
      sealed non-list value is dropped entirely. The moment the flag turns
      truthy — an owner's reveal button, a scheduled Sunday-night action —
      full projection resumes. With `anonymous: true` it resumes WITHOUT the
      author field on anybody else's rows (`apply_anonymous/3`): a secret
      ballot opens its picks, never who cast which.

      This exists because the pre-seal alternatives were both wrong: gating the
      results section with `visible_when` ships every vote to every device and
      hides them only in the renderer (the exact client-side illusion this
      module's moduledoc opens with), while `row_scope: "author"` never lets
      the reveal happen at all — non-authors can't receive the rows after the
      flag flips either. Sealing is READ-side only: writes to a sealed key
      (casting a vote) still pass `authorize_write_scope` normally, and
      `can_read_key?/3` ignores seals so a voter may write the key they cannot
      yet fully read.

      DERIVED CASCADE — see `expand_seals/2` (and `expand_row_scopes/2`, which
      does the same for `row_scope`): a derived key computed FROM a
      sealed key (a tally, a grouped leaderboard) leaks the same data one hop
      away, so the scope config is expanded at load time to imply the same
      seal on every derivation transitively sourced from a sealed key.
      Row-shaped derivations filter to the viewer's own rows; aggregate shapes
      (`[{label, value}]`) carry no author field, so their own-filter yields
      `[]` — sealed aggregates simply don't exist for anybody yet, which is
      the point. Two shapes are NOT sealed because they carry no pick: a plain
      count of the key's rows or of their authors (turnout), and a `mine`
      over the author field (the viewer's own rows) with what chains off it.

  ## Per-viewer derivations — see `viewer_derived/1`

  A `mine` derived key is not shared state at all: its value is a function of
  WHO IS ASKING. The engine nonetheless computed it with the mounting or
  dispatching caller's identity and PERSISTED the result, so the stored value
  was whoever moved last and a second viewer received a stranger's rows. The
  same is true one hop further out — a count, a sum or a `array_find` over a
  `mine` key is just as personal, and nothing marked those.

  So they are handled the way a per-viewer thing has to be: never stored
  (`drop_viewer_derived/2` at the two write points) and recomputed at EGRESS
  for the viewer being served (`personalize/3`, inside `project/3`). One
  engine still computes them — `ActionExecutor.derive_for_viewer/3` calls the
  same derivation clauses — so there is no second implementation to drift.

  The OWNER is a superuser and sees everything but a seal. Keys with no scope
  pass through unchanged, so existing apps are unaffected.

  Role matching uses the viewer's role set: their one built-in role, plus
  "host" for the hosting team.
  """

  @typedoc """
  The projecting viewer: owner flag, effective role ids, caller id, and
  (optionally) the caller's UTC offset in minutes — needed only by
  `personalize/3`, because a per-viewer derivation chained into a date window
  must anchor on the viewer's own day. Absent offset degrades to 0 (UTC),
  which is what every non-channel caller already did.
  """
  @type viewer :: %{
          required(:owner?) => boolean(),
          required(:roles) => [String.t()],
          required(:caller_id) => term(),
          optional(:tz_offset) => integer()
        }

  @doc """
  Project `state` for `viewer` according to `scopes`. Returns the state with
  disallowed keys dropped, out-of-scope rows filtered, and hidden fields stripped.
  A no-op when `scopes` is empty or not a map.
  """
  @spec project(map(), map(), viewer()) :: map()
  def project(state, scopes, viewer) when is_map(state) do
    scopes = if is_map(scopes), do: scopes, else: %{}

    # PER-VIEWER DERIVATIONS FIRST. These keys are not in the stored state at
    # all (see `drop_viewer_derived/2`); they are computed here, for this
    # viewer, and only then run through the scope rules below — so a `mine`
    # list over a `row_scope`d source is both recomputed AND field-redacted.
    state = personalize(state, scopes, viewer)

    projected =
      Enum.reduce(scopes, state, fn {key, rule}, acc ->
        if Map.has_key?(acc, key) and is_map(rule),
          do: apply_rule(acc, key, rule, viewer),
          else: acc
      end)

    projected
    |> default_pii_redact(scopes, viewer)
    |> project_view_derivations(scopes, viewer)
  end

  def project(state, _scopes, _viewer), do: state

  @doc """
  Whether `viewer` may READ `key` at all (the whole-key gate). Used by the
  write-side guard too: if you can't read a key you can't write it.
  """
  @spec can_read_key?(map(), String.t(), viewer()) :: boolean()
  def can_read_key?(scopes, key, viewer) when is_map(scopes) do
    case Map.get(scopes, key) do
      rule when is_map(rule) -> key_readable?(rule, viewer)
      _ -> true
    end
  end

  def can_read_key?(_scopes, _key, _viewer), do: true

  @doc """
  Expand seal rules across the app's derivation graph: every `derived_keys`
  entry transitively SOURCED from a `sealed_until` key inherits the same seal
  (unless the author scoped that derived key explicitly — `Map.put_new`).

  Called once where the scope config is loaded (`scopes_for` in BuildChannel),
  so `project/3` itself stays a pure state transform. Without this, sealing
  `votes` while `votes_by_category` (an `array_group_by` over it) ships
  unsealed would re-open the exact leak one hop away. Dependency detection is
  by the derivation spec's `source`/`sources` keys — the same channel the
  executor's topological sort orders on — tolerating both the bare-key
  spelling and a stray `$state.` prefix.
  """
  @spec expand_seals(map(), map()) :: map()
  def expand_seals(scopes, ast) when is_map(scopes) and is_map(ast) do
    sealed =
      for {k, r} <- scopes, is_map(r), is_binary(r["sealed_until"]) and r["sealed_until"] != "",
          do: {k, r}

    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

    if sealed == [] or derived == %{} do
      scopes
    else
      deps = Map.new(derived, fn {name, spec} -> {name, spec_sources(spec)} end)

      Enum.reduce(sealed, scopes, fn {key, rule}, acc ->
        deps
        |> Map.keys()
        |> Enum.filter(&seal_reaches?(&1, key, rule, derived, deps, MapSet.new()))
        |> Enum.reduce(acc, fn dname, a ->
          Map.put_new(a, dname, %{
            "sealed_until" => rule["sealed_until"],
            "while_sealed" => Map.get(rule, "while_sealed", "own"),
            "author_field" => Map.get(rule, "author_field", "created_by"),
            "anonymous" => Map.get(rule, "anonymous") == true
          })
        end)
      end)
    end
  end

  def expand_seals(scopes, _ast), do: scopes

  @doc """
  The same cascade for `row_scope` — and it closes a leak the seal version
  already anticipated in words.

  A `row_scope: "author"` key is filtered per viewer at egress, but a DERIVED
  key sourced from it carried no rule of its own, so it shipped whole: the
  corpus's own `cleaning-quotes` scopes `requests` (with `contact`, `address`
  and `notes` hidden from non-owners) and then derives five keys over it,
  including a `mine` list. Two things went wrong one hop away — every viewer
  received every request's private fields inside `my_requests`, and because a
  `mine` derivation is computed with the DISPATCHING caller's identity and then
  persisted into shared state, the rows they received were whoever wrote last.

  So the rule travels: `row_scope`, its `author_field` and any `hide_fields`
  are implied on every derivation transitively sourced from a scoped key
  (`Map.put_new`, so an explicit scope on the derived key still wins).

  WHAT THIS DOES TO EACH SHAPE, which is the point of doing it here rather than
  case by case: `apply_row_scope/3` and `apply_hide_fields/3` both match on a
  LIST, so a row-shaped derivation is filtered to the viewer's own rows while a
  SCALAR aggregate — a count, a sum — passes through untouched and keeps the
  true number. That is exactly the shape the coach-trip build wanted and could
  not express: a public count with private names. An aggregate LIST
  (`[{label, value}]`) carries no author field and filters to `[]` for
  non-owners, the same answer sealing gives, for the same reason.
  """
  @spec expand_row_scopes(map(), map()) :: map()
  def expand_row_scopes(scopes, ast) when is_map(scopes) and is_map(ast) do
    scoped =
      for {k, r} <- scopes,
          is_map(r),
          is_binary(r["row_scope"]) and r["row_scope"] != "",
          do: {k, r}

    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

    if scoped == [] or derived == %{} do
      scopes
    else
      deps = Map.new(derived, fn {name, spec} -> {name, spec_sources(spec)} end)

      Enum.reduce(scoped, scopes, fn {key, rule}, acc ->
        inherited =
          %{
            "row_scope" => rule["row_scope"],
            "author_field" => Map.get(rule, "author_field", "created_by")
          }
          |> then(fn m ->
            case Map.get(rule, "hide_fields") do
              %{} = h -> Map.put(m, "hide_fields", h)
              _ -> m
            end
          end)
          # THE APPROVED SET TRAVELS TOO. Without this a derived key over a
          # gated photo list would inherit `row_scope: "approved"` with no set
          # to test against, and every row would read as pending — a count of
          # the wall would show zero to every guest. Fail-closed, but wrong.
          |> then(fn m ->
            case Map.get(rule, "approved") do
              nil -> m
              approved -> Map.put(m, "approved", approved)
            end
          end)
          # …and so does the rejected set, or a view of the wall would hand an
          # adder back the picture the wall itself withholds.
          |> then(fn m ->
            case Map.get(rule, "rejected") do
              nil -> m
              rejected -> Map.put(m, "rejected", rejected)
            end
          end)

        deps
        |> Map.keys()
        |> Enum.filter(&sources_key?(&1, key, deps, MapSet.new()))
        |> Enum.reduce(acc, fn dname, a -> Map.put_new(a, dname, inherited) end)
      end)
    end
  end

  def expand_row_scopes(scopes, _ast), do: scopes

  @doc """
  HIDDEN FIELDS TRAVEL TOO (MANUAL-LIFECYCLE-AUDIT F102). A derived key that
  passes a list's rows through – a filter of the open slots, a sort, "mine" –
  carries the fields its source hides, so it inherits the source's
  `hide_fields` (and `author_field`, whose rows keep them). Merged into any
  rule the derived key already has, without replacing what it declared.
  Scalars pass through `apply_hide_fields/3` untouched.
  """
  @spec expand_hidden_fields(map(), map()) :: map()
  def expand_hidden_fields(scopes, ast) when is_map(scopes) and is_map(ast) do
    hiding = for {k, r} <- scopes, is_map(r), is_map(r["hide_fields"]), r["hide_fields"] != %{}, do: {k, r}
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

    if hiding == [] or derived == %{} do
      scopes
    else
      deps = Map.new(derived, fn {name, spec} -> {name, spec_sources(spec)} end)

      Enum.reduce(hiding, scopes, fn {key, rule}, acc ->
        deps
        |> Map.keys()
        |> Enum.filter(&sources_key?(&1, key, deps, MapSet.new()))
        |> Enum.reduce(acc, fn dname, a ->
          existing = if is_map(a[dname]), do: a[dname], else: %{}
          hides = Map.merge(rule["hide_fields"], if(is_map(existing["hide_fields"]), do: existing["hide_fields"], else: %{}))

          merged =
            existing
            |> Map.put("hide_fields", hides)
            |> then(&if(is_binary(rule["author_field"]), do: Map.put_new(&1, "author_field", rule["author_field"]), else: &1))

          Map.put(a, dname, merged)
        end)
      end)
    end
  end

  def expand_hidden_fields(scopes, _ast), do: scopes

  @doc """
  The derived keys transitively sourced from any of `keys` — the same
  dependency walk the three cascades use, for a cut that lives outside the
  scope config (`Autogenesis.GuestNames.egress/1`). Returns
  `[{derived_key, source_key}]`, one entry per derived key.
  """
  @spec derived_dependents(map(), [String.t()]) :: [{String.t(), String.t()}]
  def derived_dependents(ast, keys) when is_map(ast) and is_list(keys) do
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

    if derived == %{} or keys == [] do
      []
    else
      deps = Map.new(derived, fn {name, spec} -> {name, spec_sources(spec)} end)

      for dname <- Map.keys(deps),
          key <- [Enum.find(keys, &sources_key?(dname, &1, deps, MapSet.new()))],
          not is_nil(key),
          do: {dname, key}
    end
  end

  def derived_dependents(_ast, _keys), do: []

  @doc """
  PHOTO APPROVAL — the platform's own row rule over the declared `memories`
  source, injected into a scope config the page never wrote.

  The fourth cascade, and the only one that adds a rule of the PLATFORM's
  rather than expanding one of the page's. It belongs here for the same reason
  the other three do: this is where every egress assembles its scope config,
  so a gate added here cannot be missed by one of them.

  `approved` is passed IN, already read, because `project/3` is required to
  stay a pure DB-free transform — the build channel caches the scope config
  for the life of a socket on exactly that promise. The caller does the query
  once; this function does no I/O.

  ## It never loosens what the page already decided

  If the page declares its OWN `row_scope` on that key, this leaves it alone.
  A page that scopes its photographs to their authors is strictly stricter
  than approved-or-author, and quietly widening somebody's declared privacy in
  order to add ours would be the worst possible outcome of a privacy feature.
  Everything else on an existing rule — `read_roles`, `hide_fields`,
  `sealed_until` — composes normally and is preserved by the merge.

  ## Run it FIRST

  Before `expand_row_scopes/2`, so the gate propagates across the derivation
  graph the same way a declared one does. A filtered or grouped view of the
  photo list leaks exactly as much as the list, and the cascade is what closes
  the hop.
  """
  #
  # `rejected` (Sep 18 2026, owner): photographs kept hidden — by a host or by
  # Mimi moderating. Those reach NOBODY but the hosts, whoever added them
  # included ("as if it didn't exist"); the adder is told instead. A merely
  # WAITING one still reaches its adder, as before.
  @spec expand_media_gate(map(), map(), Enumerable.t(), Enumerable.t()) :: map()
  def expand_media_gate(scopes, ast, approved, rejected \\ [])

  def expand_media_gate(scopes, ast, approved, rejected) when is_map(scopes) and is_map(ast) do
    case Autogenesis.Memories.spec(ast) do
      %{source: source} when is_binary(source) and source != "" ->
        rule = %{
          "row_scope" => "approved",
          "approved" => as_set(approved),
          "rejected" => as_set(rejected),
          "author_field" => "created_by"
        }

        case Map.get(scopes, source) do
          # The page is already stricter. Leave it entirely alone.
          %{"row_scope" => own} when is_binary(own) and own != "" -> scopes
          %{} = existing -> Map.put(scopes, source, Map.merge(existing, rule))
          _ -> Map.put(scopes, source, rule)
        end

      _ ->
        scopes
    end
  end

  def expand_media_gate(scopes, _ast, _approved, _rejected), do: scopes

  defp as_set(%MapSet{} = set), do: set
  defp as_set(list) when is_list(list), do: MapSet.new(list)
  defp as_set(_), do: MapSet.new()

  @doc """
  The keys whose value depends on WHO IS LOOKING: every `mine` derivation, and
  every derivation transitively sourced from one.

  Returns `%{key => %{spec: spec, sources: [key], rank: n}}`, where `rank` is
  the number of hops from a `mine` root. Rank is the only ordering a recompute
  needs, because a chain's consumer always ranks above its source.

  THE SECOND HALF IS THE PART NOBODY HAD NAMED. Measured over the corpus when
  this was written: 35 `mine` derivations across 26 of 83 templates — and 26
  FURTHER keys chained off them (`my_best_score`, `my_owed`, `im_paid_count`,
  `my_vote_count`), each exactly as personal as the `mine` key it reads, none
  of them recognisable as such from its own spec.
  """
  @spec viewer_derived(map()) :: %{optional(String.t()) => map()}
  def viewer_derived(ast) when is_map(ast) do
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

    roots =
      for {k, s} <- derived,
          is_map(s),
          s["from"] == "mine" or mentions_context?(s),
          into: %{},
          do: {k, 0}

    if roots == %{} do
      %{}
    else
      derived
      |> rank_viewer_keys(roots, map_size(derived) + 1)
      |> Map.new(fn {k, rank} ->
        spec = Map.get(derived, k)
        {k, %{spec: spec, sources: spec_sources(spec), rank: rank}}
      end)
    end
  end

  def viewer_derived(_ast), do: %{}

  @doc """
  Mark the per-viewer keys inside the scope config, so `project/3` can find
  them with nothing but the config it already carries.

  MERGES rather than `put_new`: a `mine` key over a `row_scope`d source
  already inherited a rule from `expand_row_scopes/2`, and it needs both — the
  recompute answers "whose rows", the inherited `hide_fields` answers "which
  columns of them". Run this LAST of the three expansions for that reason.
  """
  @spec expand_viewer_derived(map(), map()) :: map()
  def expand_viewer_derived(scopes, ast) when is_map(scopes) and is_map(ast) do
    case viewer_derived(ast) do
      vd when map_size(vd) == 0 ->
        scopes

      vd ->
        Enum.reduce(vd, scopes, fn {key, %{spec: spec, sources: srcs, rank: rank}}, acc ->
          rule = case Map.get(acc, key) do
                   m when is_map(m) -> m
                   _ -> %{}
                 end

          Map.put(
            acc,
            key,
            Map.merge(rule, %{
              "viewer_derive" => spec,
              "viewer_sources" => srcs,
              "viewer_rank" => rank
            })
          )
        end)
    end
  end

  def expand_viewer_derived(scopes, _ast), do: scopes

  @doc """
  Drop the per-viewer keys from a state map on its way to the STORE.

  Called at the two places a recomputed state is persisted (`Builds`' mount and
  `ActionExecutor.execute/3`). Without it the store keeps a field that is
  nobody's: every server-side reader that is not a viewer — `pulse`, a trigger
  condition, `EventFacts` — was reading the last mover's private rows and
  publishing numbers derived from them. Absent is the honest answer there;
  every reader that IS a viewer gets the value back at egress.
  """
  @spec drop_viewer_derived(map(), map()) :: map()
  def drop_viewer_derived(state, ast) when is_map(state) and is_map(ast) do
    case viewer_derived(ast) do
      vd when map_size(vd) == 0 -> state
      vd -> Map.drop(state, Map.keys(vd))
    end
  end

  def drop_viewer_derived(state, _ast), do: state

  # ------------------------------------------------------------------ internal

  # Recompute every key marked by `expand_viewer_derived/2`, in rank order, as
  # THIS viewer. Fails CLOSED: if the recompute raises, the keys are dropped
  # rather than shipped with somebody else's value in them.
  defp personalize(state, scopes, viewer) do
    entries =
      for {key, rule} <- scopes,
          is_map(rule),
          is_map(rule["viewer_derive"]),
          do: {rule["viewer_rank"] || 0, key, rule["viewer_derive"], rule["viewer_sources"] || []}

    case entries do
      [] ->
        state

      list ->
        ordered =
          list
          |> Enum.sort_by(fn {rank, key, _spec, _srcs} -> {rank, key} end)
          |> Enum.map(fn {_rank, key, spec, srcs} ->
            %{key: key, spec: spec, sources: srcs}
          end)

        Autogenesis.ActionExecutor.derive_for_viewer(state, ordered, %{
          "caller_id" => Map.get(viewer, :caller_id),
          "caller_tz_offset" => Map.get(viewer, :tz_offset) || 0
        })
    end
  rescue
    _ ->
      Map.drop(state, for({k, r} <- scopes, is_map(r), is_map(r["viewer_derive"]), do: k))
  end


  # A summary of a gated relation or filtered view must be calculated over
  # the rows and columns the viewer actually received. Drop stored answers
  # first; a cycle or missing source may never resurrect one.
  defp project_view_derivations(state, scopes, viewer) do
    entries = for {key, %{"view_derivation" => {rank, spec, deps} = marker}} <- scopes,
      is_integer(rank) and is_map(spec) and is_list(deps), do: {key, marker}
    context = %{"caller_id" => viewer[:caller_id], "caller_tz_offset" => viewer[:tz_offset] || 0}
    entries
    |> Enum.sort_by(fn {_key, {rank, _, _}} -> rank end)
    |> Enum.reduce(Map.drop(state, Enum.map(entries, &elem(&1, 0))), fn {key, {_, spec, deps}}, acc ->
      next = Autogenesis.ActionExecutor.derive_for_viewer(acc, [%{key: key, spec: spec, sources: deps}], context)
      if Map.has_key?(next, key) do
        visible = apply_rule(next, key, scopes[key], viewer)
        projected = visible |> Map.take([key]) |> default_pii_redact(scopes, viewer)
        Map.merge(Map.delete(visible, key), projected)
      else
        next
      end
    end)
  end

  defp apply_rule(state, key, %{"view_target_rule" => target} = rule, viewer) do
    state = apply_rule(state, key, target, viewer)
    if Map.has_key?(state, key), do: apply_rule(state, key, Map.delete(rule, "view_target_rule"), viewer), else: state
  end

  defp apply_rule(state, key, %{"view_joins" => joins} = rule, viewer) when is_map(joins) do
    visible = apply_rule(state, key, Map.delete(rule, "view_joins"), viewer)
    case visible[key] do
      rows when is_list(rows) ->
        projected = for row <- rows do
          if is_map(row) do
            Enum.reduce(joins, row, fn {field, relation}, acc ->
              case acc[field] do
                value when is_map(value) or is_list(value) ->
                  # The seal flag lives in event state; projection of nested rows
                  # uses their own author, IDs and approval policy.
                  joined = apply_rule(Map.put(state, :joined_rows, List.wrap(value)), :joined_rows, relation, viewer)
                  joined = joined |> Map.take([:joined_rows]) |> default_pii_redact(%{joined_rows: relation}, viewer)
                  case Map.fetch(joined, :joined_rows) do
                    {:ok, values} when is_list(value) -> Map.put(acc, field, values)
                    {:ok, values} -> Map.put(acc, field, List.first(values))
                    :error -> Map.delete(acc, field)
                  end
                _ -> acc
              end
            end)
          else
            row
          end
        end
        Map.put(visible, key, projected)
      _ -> visible
    end
  end

  defp apply_rule(state, key, rule, viewer) do
    cond do
      not key_readable?(rule, viewer) ->
        # Not permitted to read the key at all — drop it from this viewer's payload.
        Map.delete(state, key)

      sealed_for?(rule, viewer, state) ->
        case {seal_mode(rule), Map.get(state, key)} do
          {:own, value} when is_list(value) ->
            value =
              value
              |> seal_own_rows(rule, viewer)
              |> apply_hide_fields(rule, viewer)

            Map.put(state, key, value)

          # while_sealed "none", or a sealed non-list value (a scalar/aggregate
          # has no "own rows" subset) — the key doesn't exist for this viewer yet.
          _ ->
            Map.delete(state, key)
        end

      true ->
        value =
          state
          |> Map.get(key)
          |> apply_row_scope(rule, viewer)
          |> apply_hide_fields(rule, viewer)
          |> apply_anonymous(rule, viewer)

        Map.put(state, key, value)
    end
  end

  # AN ANONYMOUS SEAL STAYS ANONYMOUS AFTER THE REVEAL (MANUAL-LIFECYCLE-AUDIT,
  # Oct 12 2026). The reveal opens the picks, not who cast them: every row keeps
  # its author field only on its own author's device. Walks nested lists too,
  # because a grouped view of the votes carries the rows inside each group.
  defp apply_anonymous(value, %{"sealed_until" => flag, "anonymous" => true} = rule, viewer)
       when is_binary(flag) and flag != "" do
    strip_authors(value, rule["author_field"] || "created_by", to_string(viewer.caller_id))
  end

  defp apply_anonymous(value, _rule, _viewer), do: value

  defp strip_authors(list, field, cid) when is_list(list),
    do: Enum.map(list, &strip_authors(&1, field, cid))

  defp strip_authors(%{} = row, field, cid) do
    row =
      case Map.fetch(row, field) do
        {:ok, v} -> if to_string(v) == cid, do: row, else: Map.delete(row, field)
        :error -> row
      end

    Map.new(row, fn
      {k, v} when is_list(v) or is_map(v) -> {k, strip_authors(v, field, cid)}
      kv -> kv
    end)
  end

  defp strip_authors(other, _field, _cid), do: other

  # ---- seals ----

  # Sealed for this viewer? EVERYONE while the flag is falsy, the hosts
  # included. The flag is read from the CURRENT (pre-projection) state, so the
  # seal opens the instant the flag flips — same broadcast, no rejoin.
  #
  # The owner used to be exempt, and the Secret Ballot's "a reveal nobody can
  # peek at early" was false on the host's own device: every vote reached it
  # before the reveal (MANUAL-LIFECYCLE-AUDIT F49, Oct 12 2026). A host who
  # needs a count still has one – a plain count of the rows or of their
  # authors passes the seal (`seal_safe?/3`) – and the reveal is theirs.
  defp sealed_for?(%{"sealed_until" => flag}, _viewer, state)
       when is_binary(flag) and flag != "" do
    not truthy?(resolve_flag(state, flag))
  end

  defp sealed_for?(_rule, _viewer, _state), do: false

  defp seal_mode(%{"while_sealed" => "none"}), do: :none
  defp seal_mode(_rule), do: :own

  # Own-rows filter while sealed. Default author field is "created_by" (the
  # server-stamped column) rather than row_scope's legacy "caller_id" default —
  # a sealed collection's authorship is what the platform stamped, not what
  # the app happened to store.
  defp seal_own_rows(value, rule, viewer) when is_list(value) do
    field = rule["author_field"] || "created_by"
    cid = to_string(viewer.caller_id)

    Enum.filter(value, fn
      row when is_map(row) -> to_string(Map.get(row, field)) == cid
      _ -> false
    end)
  end

  defp seal_own_rows(value, _rule, _viewer), do: value

  # Tolerates "$state.revealed" and dotted subpaths; bare "revealed" canonical.
  defp resolve_flag(state, flag) do
    path =
      flag
      |> String.replace_prefix("$state.", "")
      |> String.split(".")

    get_in(state, path)
  rescue
    _ -> nil
  end

  # Gate-style truthiness, matching the renderer's resolveBool: absent, false,
  # empty, zero and their string spellings are sealed; anything else is open.
  defp truthy?(nil), do: false
  defp truthy?(false), do: false
  defp truthy?(0), do: false
  defp truthy?(v) when is_binary(v), do: String.downcase(v) not in ["", "false", "0"]
  defp truthy?([]), do: false
  defp truthy?(v) when is_map(v), do: map_size(v) > 0
  defp truthy?(_), do: true

  # ---- seal cascade helpers ----

  # The state keys a derivation spec reads: "source" (nearly every kind) and
  # "sources" (array_concat-style), normalized to bare keys.
  defp spec_sources(spec), do: Autogenesis.ActionExecutor.Values.derivation_sources(spec)

  # Does derivation `dname` transitively read `key`? Chains are legal
  # (array_filter -> array_sort -> ...), cycles guarded by `seen` (the
  # executor's topo sort degrades on cycles rather than rejecting them, so
  # this must too).
  defp sources_key?(dname, key, deps, seen) do
    if MapSet.member?(seen, dname) do
      false
    else
      srcs = Map.get(deps, dname, [])

      key in srcs or
        Enum.any?(srcs, fn s ->
          Map.has_key?(deps, s) and sources_key?(s, key, deps, MapSet.put(seen, dname))
        end)
    end
  end

  # Does derivation `dname` carry what a seal on `key` hides? The walk
  # `sources_key?/4` makes, stopping at the two shapes that carry nothing
  # hidden (`seal_safe?/3`). Without the stop, the ballot's own "Your picks"
  # count – a count of the voter's OWN rows – was sealed with the rest and a
  # refreshed page said nothing had been cast (F50).
  defp seal_reaches?(dname, key, rule, derived, deps, seen) do
    cond do
      MapSet.member?(seen, dname) ->
        false

      seal_safe?(Map.get(derived, dname), key, rule) ->
        false

      true ->
        srcs = Map.get(deps, dname, [])

        key in srcs or
          Enum.any?(srcs, fn s ->
            Map.has_key?(deps, s) and seal_reaches?(s, key, rule, derived, deps, MapSet.put(seen, dname))
          end)
    end
  end

  # A derivation straight over the sealed key that reveals no pick:
  #   * a plain count of its rows, or of their distinct authors – how many
  #     ballots are in, which is what a host needs before the reveal;
  #   * a `mine` over the seal's author field – the viewer's own rows, which
  #     the seal hands them anyway (and anything chained off it).
  # A count with a `where` is a tally and stays sealed. `while_sealed: "none"`
  # hides even the viewer's own rows, so nothing is safe under it.
  defp seal_safe?(spec, key, rule) when is_map(spec) do
    author = Map.get(rule, "author_field", "created_by")
    own_mode? = Map.get(rule, "while_sealed", "own") != "none"
    direct? = spec_sources(spec) == [key]
    unfiltered? = not Map.has_key?(spec, "where")

    own_mode? and direct? and
      case spec["from"] do
        "array_count" -> unfiltered?
        "array_distinct_count" -> unfiltered? and spec["key"] == author
        "mine" -> spec["field"] == author
        _ -> false
      end
  end

  defp seal_safe?(_spec, _key, _rule), do: false

  # Longest-path ranking from the `mine` roots outward. Bounded by `fuel`
  # (one pass per derived key) because the executor's own topological sort
  # tolerates cycles rather than rejecting them, so this must terminate on one
  # too. A root that itself reads another per-viewer key is allowed to rise
  # above rank 0 — order is what matters, not being a root.
  defp rank_viewer_keys(derived, ranks, fuel) when fuel > 0 do
    next =
      Enum.reduce(derived, ranks, fn
        {k, spec}, acc when is_map(spec) ->
          case for(src <- spec_sources(spec), r = Map.get(acc, src), do: r) do
            [] ->
              acc

            rs ->
              want = Enum.max(rs) + 1
              if Map.get(acc, k, -1) < want, do: Map.put(acc, k, want), else: acc
          end

        _pair, acc ->
          acc
      end)

    if next == ranks, do: ranks, else: rank_viewer_keys(derived, next, fuel - 1)
  end

  defp rank_viewer_keys(_derived, ranks, _fuel), do: ranks

  # A `mine` derivation is not the only per-viewer shape, and the other one is
  # commoner: an expression that reads $context. "$item.claimed_by ==
  # $context.caller_id" is the corpus's most-used row idiom (10 templates), it
  # resolves on both engines, and until this it was computed with the
  # DISPATCHING caller's identity and then persisted for everybody — the exact
  # defect this module exists to remove, wearing different clothes. Latent while
  # such keys only feed a render prop (the client recomputes them per viewer and
  # wins), live the moment one gates an action, a trigger or a pulse token.
  #
  # The scan is deliberately BROAD — any $context read anywhere in the spec,
  # including a `where` clause or a row_compute field. $context.event is
  # privacy-gated per viewer too, so a false positive costs one recompute at
  # egress while a false negative ships one viewer's answer to everyone else.
  defp mentions_context?(s) when is_binary(s), do: String.contains?(s, "$context.")
  defp mentions_context?(%{} = m), do: Enum.any?(m, fn {_k, v} -> mentions_context?(v) end)
  defp mentions_context?(l) when is_list(l), do: Enum.any?(l, &mentions_context?/1)
  defp mentions_context?(_), do: false

  defp key_readable?(%{"view_target_rule" => target} = rule, viewer),
    do: key_readable?(target, viewer) and key_readable?(Map.delete(rule, "view_target_rule"), viewer)

  defp key_readable?(%{"read_roles" => roles}, viewer) when is_list(roles),
    do: viewer.owner? or holds_any?(viewer, roles)

  defp key_readable?(_rule, _viewer), do: true

  defp apply_row_scope(value, %{"row_scope" => "author"} = rule, viewer)
       when is_list(value) do
    if viewer.owner? or hosting?(viewer) do
      value
    else
      field = rule["author_field"] || "caller_id"
      cid = to_string(viewer.caller_id)

      Enum.filter(value, fn
        row when is_map(row) -> to_string(Map.get(row, field)) == cid
        _ -> false
      end)
    end
  end

  # PHOTO APPROVAL. A guest receives a photograph once the host has let it
  # through — OR always, if it is their own. That second half is the whole
  # difference between a gate and a deletion: a pending picture sits in the
  # album of whoever added it exactly where they put it, and only other people
  # are missing it.
  #
  # A row with no usable id can never have been approved, so it is private to
  # its author. That is the safe direction, and it is why `Memories.parse_items`
  # hands back the row's own id rather than dropping it.
  defp apply_row_scope(value, %{"row_scope" => "approved"} = rule, viewer)
       when is_list(value) do
    if viewer.owner? or hosting?(viewer) do
      value
    else
      approved = as_set(Map.get(rule, "approved"))
      rejected = as_set(Map.get(rule, "rejected"))
      field = rule["author_field"] || "created_by"
      cid = to_string(viewer.caller_id)

      Enum.filter(value, fn
        row when is_map(row) ->
          ref = to_string(Map.get(row, "id"))

          (ref != "" and MapSet.member?(approved, ref)) or
            (cid != "" and to_string(Map.get(row, field)) == cid and not MapSet.member?(rejected, ref))

        _ ->
          false
      end)
    end
  end

  defp apply_row_scope(value, _rule, _viewer), do: value

  defp apply_hide_fields(value, %{"hide_fields" => hides} = rule, viewer)
       when is_list(value) and is_map(hides) do
    hidden =
      for {field, spec} <- hides, is_map(spec), not field_readable?(spec, viewer), do: field

    # WHOSE ROW IT IS (MANUAL-LIFECYCLE-AUDIT F102, Journey 76). A booking
    # board's rows are the host's, and the customer who books one writes
    # their contact and a private note into it. A rule that names
    # `author_field` (the board's `customer_token`) says who a row belongs
    # to: that person keeps its hidden fields, everyone else gets the row
    # without them. A rule without one hides from everybody but the hosts,
    # and so does a row-scoped or sealed list, whose author_field says whose
    # rows a viewer RECEIVES – its hidden fields stay hidden from them too.
    own = if rule["row_scope"] in [nil, ""] and rule["sealed_until"] in [nil, ""], do: rule["author_field"]
    cid = to_string(Map.get(viewer, :caller_id) || "")

    if hidden == [] do
      value
    else
      Enum.map(value, fn
        row when is_map(row) ->
          if is_binary(own) and cid != "" and to_string(Map.get(row, own) || "") == cid,
            do: row,
            else: Map.drop(row, hidden)

        other ->
          other
      end)
    end
  end

  defp apply_hide_fields(value, _rule, _viewer), do: value

  # A hide_fields entry: readable if the viewer holds a listed role (owner always
  # can). With no read_roles, the field is owner-only.
  defp field_readable?(%{"read_roles" => roles}, viewer) when is_list(roles),
    do: viewer.owner? or holds_any?(viewer, roles)

  defp field_readable?(_spec, viewer), do: viewer.owner? or hosting?(viewer)

  defp holds_any?(viewer, roles) do
    vroles = viewer.roles || []
    Enum.any?(vroles, &(&1 in roles))
  end

  # THE HOSTING TEAM IS ONE, IN THE READ DIRECTION TOO. `own_guard` bypasses for
  # the owner OR a co-host, `host_only` admits both, and every platform host
  # surface shows both the same thing — scopes were the last place that read
  # OWNER alone. Following the doctrine's own two instructions (gate the manage
  # screen on $context.is_host, protect the data with read_roles) therefore gave
  # a co-host a fully rendered screen of empty cells: the same view/enforcement
  # split host_only was added to close, in the other direction. Found by a
  # route-test build for a school trip with four staff. "host" is put in the
  # viewer's roles by `scope_viewer`, so a declared read_roles:["host"] resolves
  # through holds_any?/2 and this covers the undeclared default.
  defp hosting?(viewer), do: "host" in (viewer.roles || [])

  # ------------------------------------------------------------------ default PII
  # SAFE-BY-DEFAULT: even with NO declared scope, a contact field (an email or
  # a phone number) is stripped from list rows for UNTRUSTED viewers, so a page
  # that forgot to scope what its guests typed does not hand every guest's
  # email to every other guest. Launch-party's door list did exactly that.
  #
  # IT NEVER FIRED UNTIL SEP 2026. The trust test was "owner, or holds ANY
  # role" — and every viewer holds one: `scope_viewer` resolves an anonymous
  # guest to "guest", a member of a page with no declared roles to
  # "participant", everyone else to the page's declared default. Only a
  # fallback viewer that no joined socket carries had `roles: []`.
  #
  # WHO IS TRUSTED (`pii_trusted?/1`): the owner, the hosting team, and a
  # viewer whose PRIMARY role is a declared role other than the page's default
  # — staff on a page that declared staff. `guest`, `participant`, `visitor`
  # and the declared default are everyone-who-joined, which is what untrusted
  # means. The primary role, not the effective set, because a default role that
  # inherits another would otherwise read as trusted through its parent.
  # A viewer map that carries no `:role` (older callers) falls back to its role
  # list with the same exclusions.
  #
  # WHAT COUNTS AS CONTACT (`pii_field?/1`): exact names and `_email`/`_phone`
  # suffixes — never a substring. The old substring test matched "address" in
  # every list, so turning it on would have stripped a bar crawl's stop
  # addresses and a trip's places (the EVENT's address has its own gate,
  # `GuestPrivacy`), and matched `email_sent`. Flag-shaped names (`has_email`,
  # `is_phone`) are not contact either.
  #
  # A viewer's OWN rows keep their fields: it is what they typed. Rows anyone
  # else wrote — the host included, because a host types a tenant's number into
  # a roster as readily as a guest types their own — are redacted. A page that
  # MEANS members to see each other's numbers (a carpool) says so with
  # `hide_fields: {"phone": {"read_roles": ["participant"]}}`, which
  # `granted_fields/3` honours.
  # `contact` (F102): "Phone or email" in one box, the name booking boards,
  # order forms and offers give it.
  @pii_exact ~w(email e_mail email_address phone phone_number phonenumber mobile mobile_number mobile_phone telephone whatsapp ssn contact)
  @pii_suffixes ~w(_email _phone _phone_number _email_address _contact)
  @pii_flag_prefixes ~w(has_ is_ show_ needs_ wants_ no_ send_ ask_ asks_ allow_ verified_)
  @doc """
  May this viewer read other people's contact fields by default? The owner or
  the hosting team – nobody else, since a page declares no roles of its own.
  See the default-PII note.
  """
  def pii_trusted?(viewer) when is_map(viewer),
    do: Map.get(viewer, :owner?) == true or hosting?(viewer)

  def pii_trusted?(_), do: false

  @doc "Is this field name a contact field the default redaction strips?"
  def pii_field?(field) do
    f = field |> to_string() |> Macro.underscore() |> String.downcase() |> String.replace(~r/[\s\-]+/, "_")

    cond do
      Enum.any?(@pii_flag_prefixes, &String.starts_with?(f, &1)) -> false
      f in @pii_exact -> true
      true -> Enum.any?(@pii_suffixes, &String.ends_with?(f, &1))
    end
  rescue
    _ -> false
  end

  @doc """
  The `{key, field}` pairs the default redaction would strip for this viewer
  (rows actually carrying a value), excluding fields the page scoped itself.
  Telemetry only — read once per join, never per push.
  """
  def pii_redactions(state, scopes, viewer) when is_map(state) do
    if pii_trusted?(viewer) do
      []
    else
      cid = to_string(Map.get(viewer, :caller_id) || "")
      scopes = if is_map(scopes), do: scopes, else: %{}

      for {key, rows} <- state,
          is_list(rows),
          declared <- [declared_hidden(scopes, key)],
          row <- rows,
          is_map(row),
          not own_row?(row, cid),
          {field, v} <- row,
          v not in [nil, ""],
          pii_field?(field),
          to_string(field) not in declared,
          uniq: true,
          do: {key, to_string(field)}
    end
  rescue
    _ -> []
  end

  def pii_redactions(_state, _scopes, _viewer), do: []

  defp declared_hidden(scopes, key) do
    case get_in(scopes, [key, "hide_fields"]) do
      %{} = h -> Enum.map(Map.keys(h), &to_string/1)
      _ -> []
    end
  end

  defp default_pii_redact(state, scopes, viewer) do
    if pii_trusted?(viewer) do
      state
    else
      cid = to_string(Map.get(viewer, :caller_id) || "")

      Map.new(state, fn
        {key, value} when is_list(value) ->
          granted = granted_fields(scopes, key, viewer)
          # Whose row it is, when the page says (F102): a booked slot is the
          # host's row and the customer's booking.
          owner_field = get_in(scopes, [key, "author_field"])
          {key, Enum.map(value, &redact_row(&1, granted, cid, owner_field))}

        pair ->
          pair
      end)
    end
  end

  defp redact_row(row, granted, cid, owner_field) when is_map(row) do
    if own_row?(row, cid) or (is_binary(owner_field) and cid != "" and to_string(Map.get(row, owner_field) || "") == cid),
      do: row,
      else: Map.reject(row, fn {k, _v} -> pii_field?(k) and to_string(k) not in granted end)
  end

  defp redact_row(other, _granted, _cid, _owner_field), do: other

  defp own_row?(row, cid), do: cid != "" and to_string(Map.get(row, "created_by") || "") == cid

  # Fields the app EXPLICITLY made readable to this viewer via hide_fields — left
  # untouched so a deliberately-shared contact field still reaches them.
  defp granted_fields(scopes, key, viewer) do
    case get_in(scopes, [key, "hide_fields"]) do
      hides when is_map(hides) ->
        for {field, spec} <- hides, is_map(spec), field_readable?(spec, viewer),
            do: to_string(field)

      _ ->
        []
    end
  end
end
