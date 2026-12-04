defmodule Autogenesis.ClaimsValidator do
  @moduledoc """
  Checks the optional top-level `"claims"` pointer — the page's declared
  bring list, read by the platform for the brief's "N still unclaimed", the
  unclaimed blast, coverage and the d1 push (see `Autogenesis.Claims` for
  the contract).

  WHY. Like `agenda`, the pointer is consumed OUTSIDE the page, where a
  wrong field name has no error boundary — the desk just says nothing and
  the coverage watcher goes quiet, and nothing looks broken. That silence is
  exactly what the heuristics this pointer replaces were doing on potluck
  and gift-exchange for months. So the shape is checked at build time
  against the tree.

  Checks (base tree only, like `AgendaValidator` and `PulseValidator`):

    * `"claims"` is a map with a non-empty string `source` – or a LIST of
      such maps (DAYS-AND-SLOTS-PLAN §B7), each checked on its own, and no
      two naming the same `source`;
    * `at`, when given, is a non-empty field name (§B6: when each item
      happens) and, under a schema, a field the rows have;
    * `source` is a BARE name — a seeded state key, a derived key, or a
      collection/schema name — never a `$state.` binding;
    * EXACTLY ONE of `holder` (one-per-row) or `via` (quota with fills in a
      second list) — neither is not a claim list, both is ambiguous;
    * `item` / `holder` / `needed` / `category` / `holder_key`, when given,
      are non-empty strings;
    * GOOD-CASE §0: `holder_key` (and `via.who_key`) name the field storing
      who claimed a row as an IDENTITY, so they may not name the same field
      as `holder` / `via.who`, which is the display NAME. One field cannot be
      both, and a page declaring it that way would have the platform address
      people by a string it read off the screen;
    * `via`, when given, is a map with non-empty `source` / `key` / `who`
      (and an optional `match` / `who_key`), and its `source` is a real list
      too;
    * when `schemas[source]` declares fields, the named fields exist on it;
      same for the `via` source's own schema.
  """

  def validate(%{} = ast) do
    case Map.get(ast, "claims") do
      nil ->
        :ok

      %{} = c ->
        check(c, ast)

      [_ | _] = list ->
        errors =
          list
          |> Enum.with_index()
          |> Enum.flat_map(fn
            {%{} = c, i} ->
              case check(c, ast) do
                :ok -> []
                {:error, errs} -> Enum.map(errs, &String.replace_prefix(&1, "claims:", "claims[#{i}]:"))
              end

            {other, i} ->
              [~s(claims[#{i}]: must be a map like {"source":"jobs","item":"title","holder":"claimed_by"}, got #{inspect(other)})]
          end)

        sources = list |> Enum.filter(&is_map/1) |> Enum.map(& &1["source"])

        dupes =
          sources
          |> Enum.frequencies()
          |> Enum.filter(fn {s, n} -> is_binary(s) and n > 1 end)
          |> Enum.map(fn {s, _} -> ~s|claims: two lists both name "#{s}" – one pointer per list| end)

        case errors ++ dupes do
          [] -> :ok
          errs -> {:error, errs}
        end

      other ->
        {:error,
         [
           ~s(claims: must be a map like {"source":"jobs","item":"title","holder":"claimed_by"}, got #{inspect(other)})
         ]}
    end
  end

  def validate(_), do: :ok

  defp check(c, ast) do
    source = c["source"]
    known = known_lists(ast)

    source_errors = source_check("source", source, known)

    shape_errors = shape_check(c)

    field_errors =
      ~w(item holder needed category holder_key diet at)
      |> Enum.flat_map(fn k ->
        case Map.fetch(c, k) do
          :error -> []
          {:ok, v} when is_binary(v) and v != "" -> []
          {:ok, v} -> [~s|claims: "#{k}" must be a non-empty field name, got #{inspect(v)}|]
        end
      end)

    via_errors = via_check(c["via"], known)

    # The identity field and the display field cannot be the same column.
    identity_errors = identity_check(c)

    schema_errors =
      if source_errors == [] and shape_errors == [] and field_errors == [] and via_errors == [] and
           identity_errors == [] do
        spec = Autogenesis.Claims.spec(%{"claims" => c}) || %{}
        row_schema_errors(ast, source, spec) ++ via_schema_errors(ast, spec)
      else
        []
      end

    case source_errors ++ shape_errors ++ field_errors ++ via_errors ++ identity_errors ++ schema_errors do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  # ── the one rule that matters: exactly one claim shape ─────────────────────

  defp shape_check(c) do
    holder? = is_binary(c["holder"]) and String.trim(c["holder"]) != ""
    via? = is_map(c["via"])

    cond do
      holder? and via? ->
        [
          ~s|claims: declare EITHER "holder" (the field on the row naming who claimed it) OR "via" (the fills list, when the row carries a "needed" count) — not both|
        ]

      not holder? and not via? ->
        [
          ~s|claims: needs "holder" (a field on the row naming who claimed it) or "via" (the list the fills live in) — without one there is nothing to claim|
        ]

      true ->
        []
    end
  end

  # GOOD-CASE §0: the identity field is the one holding a member key, beside
  # the one holding the name. Declaring the same field for both says the name
  # IS the key, which is the name-matching the platform refuses everywhere.
  defp identity_check(c) do
    # `via` is checked for shape elsewhere; here it may still be anything at
    # all, so it is read defensively rather than through Access.
    via = if is_map(c["via"]), do: c["via"], else: %{}

    pairs = [
      {"holder_key", c["holder_key"], "holder", c["holder"]},
      {"via.who_key", via["who_key"], "via.who", via["who"]}
    ]

    Enum.flat_map(pairs, fn {kl, kv, nl, nv} ->
      if is_binary(kv) and is_binary(nv) and String.trim(kv) != "" and String.trim(kv) == String.trim(nv),
        do: [~s|claims: "#{kl}" and "#{nl}" both name "#{String.trim(kv)}" — "#{nl}" is the field holding the display NAME and "#{kl}" the one holding $context.caller_id, and they are different fields|],
        else: []
    end)
  end

  defp via_check(nil, _known), do: []

  defp via_check(%{} = v, known) do
    required =
      ~w(source key who)
      |> Enum.flat_map(fn k ->
        case Map.get(v, k) do
          s when is_binary(s) and s != "" -> []
          other -> [~s|claims: "via.#{k}" is required and must be a non-empty field name, got #{inspect(other)}|]
        end
      end)

    match =
      ~w(match who_key diet qty)
      |> Enum.flat_map(fn k ->
        case Map.fetch(v, k) do
          :error -> []
          {:ok, s} when is_binary(s) and s != "" -> []
          {:ok, other} -> [~s|claims: "via.#{k}" must be a non-empty field name, got #{inspect(other)}|]
        end
      end)

    source = if required == [], do: source_check("via.source", v["source"], known), else: []

    required ++ match ++ source
  end

  defp via_check(other, _known),
    do: [~s|claims: "via" must be a map like {"source":"dishes","key":"course_id","who":"name"}, got #{inspect(other)}|]

  # ── shared source rules ────────────────────────────────────────────────────

  defp source_check(label, source, known) do
    cond do
      not is_binary(source) or String.trim(source) == "" ->
        [~s|claims: "#{label}" is required — the bare name of the list the claim rows live in|]

      String.starts_with?(source, "$") ->
        [~s|claims: "#{label}" is a BARE key ("jobs"), not a binding ("#{source}") — same rule as a derived key's source|]

      source not in known ->
        [~s|claims: "#{label}" "#{source}" is not a seeded state key, derived key or collection on this page|]

      true ->
        []
    end
  end

  # ── schema field checks ────────────────────────────────────────────────────

  defp row_schema_errors(ast, source, spec) do
    case schema_fields(ast, source) do
      nil ->
        []

      fields ->
        [
          {"item", spec[:item]},
          {"holder", spec[:holder]},
          {"holder_key", spec[:holder_key]},
          {"needed", spec[:needed]},
          {"category", spec[:category]},
          {"at", spec[:at]},
          # DOCTRINE-AUDIT §10a. On a one-per-row list the tags sit on the row
          # itself; on a quota list they sit on the FILL, and via_schema_errors
          # checks them against that schema instead.
          {"diet", if(spec[:via], do: nil, else: spec[:diet])}
        ]
        |> Enum.reject(fn {_, f} -> is_nil(f) end)
        |> Enum.flat_map(fn {k, f} ->
          if f in fields,
            do: [],
            else: [~s|claims: "#{k}" names field "#{f}" but the "#{source}" schema has #{inspect(fields)}|]
        end)
    end
  end

  defp via_schema_errors(_ast, %{via: nil}), do: []
  defp via_schema_errors(_ast, %{via: via}) when not is_map(via), do: []

  defp via_schema_errors(ast, %{via: via} = spec) do
    case schema_fields(ast, via.source) do
      nil ->
        []

      fields ->
        [
          {"via.key", via.key},
          {"via.who", via.who},
          {"via.who_key", Map.get(via, :who_key)},
          {"via.diet", Map.get(spec, :diet)}
        ]
        |> Enum.reject(fn {_, f} -> is_nil(f) end)
        |> Enum.flat_map(fn {k, f} ->
          if f in fields,
            do: [],
            else: [~s|claims: "#{k}" names field "#{f}" but the "#{via.source}" schema has #{inspect(fields)}|]
        end)
    end
  end

  defp via_schema_errors(_ast, _spec), do: []

  defp known_lists(ast) do
    map_keys(ast, "state") ++ map_keys(ast, "derived_keys") ++ map_keys(ast, "collections") ++ map_keys(ast, "schemas")
  end

  defp schema_fields(ast, source) do
    case get_in(ast, ["schemas", source, "fields"]) do
      %{} = f -> Map.keys(f)
      _ -> nil
    end
  end

  defp map_keys(ast, key) do
    case Map.get(ast, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end
end
