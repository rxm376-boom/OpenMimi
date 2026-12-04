defmodule Autogenesis.ActionExecutor.Values do
  @moduledoc """
  Value resolution: resolving an action's value/payload against state, derived-key recomputation, and the text-interpolation stringifier.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # ====================================================================
  # VALUE RESOLUTION
  # ====================================================================

  # Resolve $local UI state.
  #
  # A $local write made EARLIER in this same execution (fetch_data/update_state
  # targeting "$local.x") lands as a flat "$local.x" key in the threaded state
  # (later split out to the client by split_local_writes). Reads must see those,
  # or a step can't use what the previous step just wrote — the bug that left
  # "resolve image -> then insert" sequences (fetch_data "$local.found_image",
  # then read "$local.found_image.url") inserting an EMPTY image_url. So prefer
  # the in-sequence write over the frozen join-time snapshot.
  def resolve_action_value("$local." <> path, state, _payload) do
    resolve_local_read(state, String.split(path, "."))
  end

  # Replace $action_payload with the dispatched payload
  def resolve_action_value("$action_payload." <> path, _state, payload) do
    parts = String.split(path, ".")

    case payload do
      map when is_map(map) -> Autogenesis.ActionExecutor.Eval.deep_get(map, parts)
      _ -> nil
    end
  end

  def resolve_action_value("$action_payload", _state, payload), do: payload

  # Intercept $generate_id and inject a real UUID
  def resolve_action_value("$generate_id", _state, _payload), do: Ecto.UUID.generate()

  # $now → current time as ISO-8601 (server side). Mirrors the client $now path,
  # so actions can stamp real timestamps into state or array items.
  def resolve_action_value("$now", _state, _payload),
    do: Autogenesis.ActionExecutor.Dates.now() |> DateTime.to_iso8601()

  # $today → the CALLER's calendar day as "YYYY-MM-DD". The right stamp for
  # day-granular records (habit logs, streaks, attendance): unlike "$now" it
  # can never roll into tomorrow's UTC date on an evening log, and date-only
  # values pass through every window/streak evaluation without conversion.
  def resolve_action_value("$today", _state, _payload),
    do: Autogenesis.ActionExecutor.Dates.local_today() |> Date.to_iso8601()

  # Resolve $context identity
  def resolve_action_value("$context." <> path, state, _payload) do
    parts = String.split(path, ".")
    Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), parts)
  end

  # PROFILE PRIMITIVE — owner-fill (Phase 3): the BUILD OWNER's platform
  # handle, resolved at execute time from the context's owner_socials
  # snapshot. "" when the owner hasn't filled it (never nil — actions can
  # append/compare safely; the RENDERER owns the needing-action fallback).
  def resolve_action_value("$profile.owner." <> field, state, _payload) do
    Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["owner_socials" | String.split(field, ".")]) || ""
  end

  # CAPABILITY LAYER (Phase 4) — $member.<ref>.<facet>. Resolve <ref> to a
  # member_id held in state/payload/context (e.g. a record's created_by /
  # assigned_to), then project <facet> through the SINGLE authorization codepath
  # (MemberProfile), viewed AS the caller ($context). LIVE by default: reads the
  # reference and resolves NOW, so a renamed user updates old records for free.
  # FROZEN attribution stamps the projected value into a record via value_source.
  # Never raises, never leaks a :mediated value; denied/unknown → the empty
  # convention ("").
  def resolve_action_value("$member." <> rest, state, payload) do
    case String.split(rest, ".") |> Enum.split(-1) do
      {ref_parts, [facet]} when ref_parts != [] ->
        member_id = resolve_member_ref(ref_parts, state, payload)
        viewer = Map.get(state, "$context", %{})
        Autogenesis.Accounts.MemberProfile.project(viewer, member_id, facet)

      _ ->
        ""
    end
  end

  # Replace $state.path with a deep lookup in state
  def resolve_action_value("$state." <> path, state, _payload) do
    parts = String.split(path, ".")
    Autogenesis.ActionExecutor.Eval.deep_get(state, parts)
  end

  # Recursively resolve maps so JSON payloads can contain variables
  def resolve_action_value(map, state, payload) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, resolve_action_value(v, state, payload)} end)
  end

  # ...and lists, for the same reason. This clause was missing while the map
  # clause above was not, so a value_source of
  #   [%{"lat" => "$local.place.lat"}]
  # wrote the literal string "$local.place.lat" into durable state while the
  # identical map one level up resolved correctly. Nothing about a list makes
  # its contents less resolvable -- the asymmetry was an omission, and its
  # sibling resolve_row_value/4 (which handles both) is the proof.
  #
  # Safe by construction: only targets would be dangerous to resolve, and no
  # target ever reaches here. "target" and "clear_bind" are read straight off
  # the action map by put_target/3 and clear_binds/2; every call site of this
  # function passes a VALUE (value_source, match_value, defaults, updates,
  # amount, order_payload). A list of plain literals is unchanged, since each
  # element falls through to the literal clause below.
  def resolve_action_value(list, state, payload) when is_list(list) do
    Enum.map(list, &resolve_action_value(&1, state, payload))
  end

  def resolve_action_value(literal, _state, _payload), do: literal

  # Resolve a $member reference-path to a member_id. A $-prefixed ref
  # ($action_payload / $state / $context / $local) resolves through
  # resolve_action_value; a bare path checks the caller's $local first, then
  # falls back to a shared-state deep lookup (a MemberPicker bind lives in
  # $local, so "$member.funniest_pick.name" must see the picker's draft —
  # mirrors the client resolver's implicit chain). The id keeps its type where possible
  # (integer account id vs binary guest token); a digit-string that
  # round-tripped through JSON is re-typed inside MemberProfile, the single
  # authorization codepath.
  def resolve_member_ref(ref_parts, state, payload) do
    case ref_parts do
      ["$" <> _ | _] ->
        resolve_action_value(Enum.join(ref_parts, "."), state, payload)

      _ ->
        # $local FIRST, shared state as fallback — the same precedence the
        # client resolver uses ($item → $local → $state), so both sides of a
        # bare ref agree when a $local draft and a shared key share a name.
        case resolve_local_read(state, ref_parts) do
          nil -> Autogenesis.ActionExecutor.Eval.deep_get(state, ref_parts)
          v -> v
        end
    end
  end

  # ====================================================================
  # TEXT INTERPOLATION STRINGIFIER
  #
  # scalar/1 renders a LIST as "" — correct for the expression path, where a
  # substitution has to be one grammar-legal token and an empty string is the
  # safe neutral. It is badly wrong for prose. Every list interpolated into an
  # llm_prompt, a toast or a format_string silently VANISHED:
  #
  #   "Allergies to avoid: $state.my_allergies"  ->  "Allergies to avoid: "
  #
  # so an allergy checker asked the model to check a dish against nothing and
  # printed a confident verdict, a tag-aware prompt lost its tags, and a toast
  # naming a selection named none. Nothing logged, nothing validated: the string
  # is still a perfectly good string.
  #
  # Prose gets a prose stringifier — lists read as "a, b and c", maps as JSON so
  # a structured value is at least legible to a model. The expression path keeps
  # scalar/1 untouched: quoting a comma-joined list into Abacus would be a
  # syntax error, which is exactly the injection hazard that path guards.
  # ====================================================================
  def text_scalar(v) when is_list(v) do
    parts = v |> Enum.map(&scalar_item/1) |> Enum.reject(&(&1 == ""))

    case parts do
      [] -> ""
      [one] -> one
      _ -> Enum.join(Enum.drop(parts, -1), ", ") <> " and " <> List.last(parts)
    end
  end

  def text_scalar(%{} = m) do
    case Jason.encode(m) do
      {:ok, json} -> json
      _ -> Autogenesis.ActionExecutor.Derivations.scalar(m)
    end
  end

  # A DATE IN A SENTENCE IS SAID LIKE ONE (walk, Journey 36): a day the page
  # stores as "2026-10-07" (or a night as "2026-10-07T18:00:00", the wall
  # clock of a `$today+Nd@HH:MM` seed) read that way in the host's notice.
  # A bare ISO date is the platform's short date ("Wed, Oct 7"); a zoneless
  # date and time adds its clock ("Wed, Oct 7 at 6 PM"). A zoned instant is
  # left alone – which clock it means is not this sentence's to guess.
  def text_scalar(<<y::binary-size(4), "-", mo::binary-size(2), "-", d::binary-size(2)>> = v) do
    case Date.from_iso8601(y <> "-" <> mo <> "-" <> d) do
      {:ok, date} -> Autogenesis.Announce.long_date(date)
      _ -> v
    end
  end

  def text_scalar(<<day::binary-size(10), "T", hh::binary-size(2), ":", mm::binary-size(2), rest::binary>> = v)
      when rest in ["", ":00"] do
    with {:ok, date} <- Date.from_iso8601(day),
         clock when is_binary(clock) <- Autogenesis.ShareCopy.time_phrase(hh <> ":" <> mm) do
      Autogenesis.Announce.long_date(date) <> " at " <> clock
    else
      _ -> v
    end
  end

  def text_scalar(v), do: Autogenesis.ActionExecutor.Derivations.scalar(v)

  # One element of a list being read as prose: a bare value renders itself, a
  # record renders its most human field rather than its id.
  defp scalar_item(%{} = m) do
    ["name", "label", "title", "text", "value"]
    |> Enum.find_value(fn k ->
      case Map.get(m, k) do
        s when is_binary(s) and s != "" -> s
        _ -> nil
      end
    end)
    |> case do
      nil -> text_scalar(m)
      s -> s
    end
  end

  defp scalar_item(v), do: Autogenesis.ActionExecutor.Derivations.scalar(v)

  # $local read for THIS execution. seed_local_state flattens every client
  # local key into "$local.<key>" state entries up front, and in-run writes
  # overwrite them — so when the flat key EXISTS it is the single source of
  # truth, including nil subpaths. The presence check must be on the KEY, not
  # the resolved value: falling back to the context.local_state snapshot when a
  # subpath is nil mixes a fresh fetch result with stale pre-run values (a
  # placeholder weather blob passing a "timezone" gate via last session's
  # timezone). Snapshot fallback only when the key was never seeded/written.
  def resolve_local_read(state, [first | rest] = parts) do
    key = "$local.#{first}"

    if Map.has_key?(state, key) do
      v = Map.get(state, key)
      if rest == [], do: v, else: Autogenesis.ActionExecutor.Eval.deep_get(v, rest)
    else
      Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["local_state" | parts])
    end
  end

  def resolve_local_read(state, parts) do
    Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["local_state" | parts])
  end

  # Format a resolved value for Abacus syntax.
  #   - nil / empty: substitute "0" so numeric comparisons don't fail.
  #     This preserves the existing inject_state_into_string behavior.
  #   - numbers: bare numeric literal.
  #   - booleans: "1" or "0".
  #   - strings: wrapped in double quotes. Internal quotes escaped.
  def format_for_abacus(nil), do: "0"
  def format_for_abacus(""), do: "0"
  def format_for_abacus(true), do: "1"
  def format_for_abacus(false), do: "0"
  def format_for_abacus(n) when is_number(n), do: to_string(n)

  def format_for_abacus(s) when is_binary(s) do
    # Is this string actually a number in disguise? (e.g., "35.5" from a JSON
    # source that doesn't typecheck). Treat numeric strings as numbers so
    # threshold comparisons keep working.
    case Float.parse(s) do
      {_n, ""} ->
        s

      _ ->
        # Real string. Quote it and escape internal quotes.
        escaped = String.replace(s, "\"", "\\\"")
        "\"#{escaped}\""
    end
  end

  def format_for_abacus(m) when is_map(m) or is_list(m), do: "0"

  # Catch-all. Route through the binary clause rather than to_string/1 directly:
  # every substitution this function emits must be exactly ONE grammar-legal
  # token (a bare number, a quoted string, or "0"). to_string/1 on an unexpected
  # term could emit operator characters straight into the expression, which is
  # the injection this function exists to prevent.
  def format_for_abacus(other), do: format_for_abacus(to_string(other))

  def do_derive_for_viewer(state, entries, viewer_context) do
    original = Map.get(state, "$context")

    base =
      Map.put(
        state,
        "$context",
        Map.merge(if(is_map(original), do: original, else: %{}), viewer_context)
      )

    computed =
      Enum.reduce(entries, base, fn
        %{key: key, spec: spec, sources: srcs}, acc when is_map(spec) ->
          # A lookup may already exist while its primary rows have not yet
          # materialized. An empty result here would mask that missing source.
          inputs =
            case spec["source"] do
              primary when is_binary(primary) -> [String.replace_prefix(primary, "$state.", "")]
              _ -> srcs
            end

          cond do
            # The source never reached this viewer at all (audience narrowing
            # dropped it). A key derived from nothing is not a key.
            inputs != [] and not Enum.any?(inputs, &Map.has_key?(acc, &1)) ->
              Map.delete(acc, key)

            true ->
              case Autogenesis.ActionExecutor.Derivations.compute_derivation(spec, acc) do
                {:ok, value} -> Map.put(acc, key, value)
                :error -> Map.delete(acc, key)
              end
          end

        _entry, acc ->
          acc
      end)

    if is_map(original),
      do: Map.put(computed, "$context", original),
      else: Map.delete(computed, "$context")
  end

  def recompute_derived_keys(state, nil), do: state

  def recompute_derived_keys(state, ast) when is_map(ast) do
    derived = Map.get(ast, "derived_keys") || Map.get(ast, :derived_keys)

    case derived do
      nil ->
        state

      derived when is_map(derived) ->
        derived
        |> ordered_derivations()
        |> Enum.reduce(state, fn {key, spec}, acc ->
          case Autogenesis.ActionExecutor.Derivations.compute_derivation(spec, acc) do
            {:ok, value} -> Map.put(acc, key, value)
            # On error, leave the existing value alone — never overwrite with garbage.
            :error -> acc
          end
        end)

      _ ->
        state
    end
  end

  def recompute_derived_keys(state, _), do: state

  # DEPENDENCY-ORDERED evaluation. A derivation may read another derived key
  # (chained: filter → sum, lookup → compute_field → count_where). Reducing in
  # raw map order made a chain's consumer see the PREVIOUS recompute's value —
  # or nil on first run — depending on how the key names happened to sort.
  # Kahn topo-sort on the reference graph fixes that; on a cycle (or any
  # unresolvable remainder) the leftover keys are appended in map order, so
  # behavior degrades to exactly the old semantics instead of crashing.
  @doc false
  def ordered_derivations(derived) do
    names = derived |> Map.keys() |> MapSet.new()

    deps =
      Map.new(derived, fn {k, spec} ->
        {k, spec |> derivation_sources() |> MapSet.new() |> MapSet.intersection(names) |> MapSet.delete(k)}
      end)

    derived
    |> Map.keys()
    |> topo_order(deps)
    |> Enum.map(fn k -> {k, Map.get(derived, k)} end)
  end

  defp topo_order(keys, deps), do: do_topo(keys, deps, [])

  defp do_topo([], _deps, acc), do: acc

  defp do_topo(remaining, deps, acc) do
    remaining_set = MapSet.new(remaining)

    {ready, blocked} =
      Enum.split_with(remaining, fn k ->
        deps |> Map.get(k, MapSet.new()) |> MapSet.disjoint?(remaining_set)
      end)

    case ready do
      # Cycle: nothing is ready — emit the rest in declared (map) order.
      [] -> acc ++ remaining
      _ -> do_topo(blocked, deps, acc ++ ready)
    end
  end

  # The derived keys a spec reads: its "source"/"lookup_source" (bare state
  # keys), plus any "$state.<name>" embedded in a string anywhere in the spec
  # (compute expressions, match_values, where clauses). Over-matching is safe:
  # a false dependency only tightens ordering, and a false cycle falls back to
  # map order.
  @doc false
  def derivation_sources(spec) when is_map(spec) do
    # array_concat's "sources" is a LIST of bare keys — each is a dependency,
    # or a concat sourcing a derived key would race the topo order.
    plural =
      case Map.get(spec, "sources") do
        l when is_list(l) -> Enum.filter(l, &is_binary/1)
        _ -> []
      end

    bare =
      (["source", "lookup_source"]
       |> Enum.map(&Map.get(spec, &1))
       |> Kernel.++(plural))
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.replace_prefix(&1, "$state.", ""))

    embedded =
      spec
      |> collect_spec_strings([])
      |> Enum.flat_map(fn s ->
        Regex.scan(~r/\$state\.([A-Za-z0-9_]+)/, s) |> Enum.map(fn [_, n] -> n end)
      end)

    Enum.uniq(bare ++ embedded)
  end

  def derivation_sources(_), do: []

  defp collect_spec_strings(v, acc) when is_binary(v), do: [v | acc]

  defp collect_spec_strings(v, acc) when is_map(v),
    do: Enum.reduce(v, acc, fn {_k, val}, a -> collect_spec_strings(val, a) end)

  defp collect_spec_strings(v, acc) when is_list(v),
    do: Enum.reduce(v, acc, &collect_spec_strings/2)

  defp collect_spec_strings(_v, acc), do: acc
end
