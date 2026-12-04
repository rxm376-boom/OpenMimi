defmodule Autogenesis.CollectionViews do
  @moduledoc """
  Data-only shorthand for a materialized collection query. The name is the state
  target. Expansion produces ordinary editable actions and never creates a screen.
  """
  import Ecto.Query
  alias Autogenesis.{Repo, Sandbox.Store}

  @options ~w(collection where order_by order limit open_to)
  @query_keys ~w(type collection target where order_by order limit offset joins)
  @id ~r/^[A-Za-z][A-Za-z0-9_]{0,79}$/

  def expand(%{"collection_views" => views} = ast) when is_map(views) do
    {expanded, invalid} =
      Enum.reduce(Enum.sort(views), {ast, %{}}, fn {target, spec}, {tree, rejected} ->
        id = "load_#{target}"

        query =
          if is_map(spec),
            do: Map.merge(spec, %{"type" => "collection_query", "target" => target})

        if valid?(target, spec) and is_map(Map.get(tree, "actions", %{})) and
             is_map(Map.get(tree, "state", %{})) and is_list(Map.get(tree, "on_mount", [])) and
             get_in(tree, ["actions", id]) in [nil, query] and
             not Enum.any?(queries(tree), &(&1["target"] == target and &1 != query)) and
             get_in(tree, ["state", target]) in [nil, []] and
             is_map(Map.get(tree, "derived_keys", %{})) and
             is_nil(get_in(tree, ["derived_keys", target])) do
          tree =
            tree
            |> Map.update("state", %{target => []}, &Map.put_new(&1, target, []))
            |> Map.update("actions", %{id => query}, &Map.put(&1, id, query))
            |> Map.update("on_mount", [id], &Enum.uniq(&1 ++ [id]))

          {tree, rejected}
        else
          {tree, Map.put(rejected, target, spec)}
        end
      end)

    if invalid == %{},
      do: Map.delete(expanded, "collection_views"),
      else: Map.put(expanded, "collection_views", invalid)
  end

  def expand(ast), do: ast

  defp valid?(target, %{"collection" => source} = spec) do
    identifier?(target) and identifier?(source) and Map.keys(spec) -- @options == [] and
      (is_nil(spec["order_by"]) or identifier?(spec["order_by"])) and
      spec["order"] in [nil, "asc", "desc"] and
      (is_nil(spec["limit"]) or (is_integer(spec["limit"]) and spec["limit"] > 0)) and
      spec["open_to"] in [nil, "everyone"] and is_list(Map.get(spec, "where", [])) and
      Enum.all?(Map.get(spec, "where", []), &clause?/1)
  end

  defp valid?(_, _), do: false
  defp identifier?(s), do: is_binary(s) and Regex.match?(@id, s)

  defp clause?(%{"field" => field, "op" => op, "value" => v} = m) do
    map_size(m) == 3 and identifier?(field) and op in ~w(eq neq gt gte lt lte contains) and
      (is_number(v) or is_boolean(v) or (is_binary(v) and not String.contains?(v, "$")))
  end

  defp clause?(_), do: false

  def validate(%{"collection_views" => views}) do
    keys =
      if is_map(views),
        do: views |> Map.keys() |> Enum.sort() |> Enum.join(", "),
        else: "(declaration)"

    {:error,
     [
       "Invalid collection_views at #{keys}. Use a named view with collection, optional static where/order_by/order/limit/open_to and an unused state target and load_<view> action."
     ]}
  end

  def validate(_), do: :ok

  defp references(%{"type" => "collection_query", "target" => target, "collection" => source} = q)
       when is_binary(target) and is_binary(source), do: [q]

  defp references(%{} = map), do: Enum.flat_map(Map.values(map), &references/1)
  defp references(list) when is_list(list), do: Enum.flat_map(list, &references/1)
  defp references(_), do: []

  defp queries(ast),
    do: ast |> Map.take(~w(actions triggers scheduled_actions)) |> references()

  # Each dependency and target has its own row. Independent queries and repeated
  # mounts are idempotent, including when two surfaces load the same names.
  def remember(build, surface, query) do
    source = query["collection"]
    target = query["target"]
    query = Map.take(query, @query_keys)
    related = for %{"collection" => name} <- List.wrap(query["joins"]), is_binary(name), do: name

    for dependency <- Enum.uniq([source | related]) do
      key =
        if dependency == source and target == source,
          do: primary_key(surface, source),
          else: prefix(surface, dependency) <> digest({source, target})

      if Store.get_raw(build, key) != query, do: Store.put_quiet(build, key, query)
    end

    :ok
  end

  def for_write(build, surface, dependency, ast) do
    base = primary_key(surface, dependency)
    prefix = prefix(surface, dependency)

    candidates =
      Repo.all(
        from s in Store,
          where:
            s.build_id == ^build and
              (s.key == ^base or fragment("starts_with(?, ?)", s.key, ^prefix)),
          select: s.value
      )
      |> Enum.filter(
        &match?(%{"type" => "collection_query", "target" => t} when is_binary(t), &1)
      )
      |> Enum.uniq()

    # A published edit can retire a view or change its join dependency. An old
    # remembered query must never overwrite a newly authored target.
    if is_map(ast) do
      declared = ast |> queries() |> MapSet.new(&Map.take(&1, @query_keys))
      active = Enum.filter(candidates, &MapSet.member?(declared, Map.take(&1, @query_keys)))
      # An agent or a scheduled action can write before any browser mounts.
      # Materialize static startup views directly from this surface's document.
      # Keep a later, deliberately selected query for the same target active.
      loaded_targets = MapSet.new(active, & &1["target"])

      startup =
        for id when is_binary(id) <- List.wrap(ast["on_mount"]),
            %{"type" => "collection_query", "target" => target} = q <- [
              get_in(ast, ["actions", id])
            ],
            not MapSet.member?(loaded_targets, target),
            dependency == q["collection"] or
              Enum.any?(List.wrap(q["joins"]), &(is_map(&1) and &1["collection"] == dependency)),
            not String.contains?(Jason.encode!(Map.take(q, @query_keys)), "$"),
            do: Map.take(q, @query_keys)

      active ++ startup
    else
      candidates
    end
  end

  defp primary_key("internal", name), do: "qspec:" <> name
  defp primary_key(surface, name), do: "qview-primary:" <> digest({surface, name})
  defp prefix(surface, dep), do: "qview:" <> digest({surface, dep}) <> ":"

  defp digest(value),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(value)) |> Base.url_encode64(padding: false)

  # An alias is another read of the same rows. Give it the collection's rules
  # before the derived-key and photo-approval cascades are materialized.
  def protect(scopes, ast) do
    Enum.reduce(queries(ast), scopes, fn q, acc ->
      source = q["collection"]
      target = q["target"]
      source_rule = if is_map(scopes[source]), do: scopes[source], else: %{}

      # Membership and sort order themselves can disclose a hidden field.
      fields = [q["order_by"] | for(%{"field" => f} <- List.wrap(q["where"]), do: f)]

      field_gates =
        for field <- Enum.uniq(fields),
            spec when is_map(spec) <- [
              get_in(source_rule, ["hide_fields", field]) ||
                if(Autogenesis.StateProjection.pii_field?(field), do: %{"read_roles" => ["host"]})
            ],
            do: Map.take(spec, ["read_roles"]) |> Map.put_new("read_roles", ["host"])

      # Nested relation rows have their own identity, visibility and seals.
      joins =
        for %{"as" => name, "collection" => coll} <- List.wrap(q["joins"]),
            rule = scopes[coll] || %{},
            do: {name, rule}

      rules = if source != target, do: [source_rule | field_gates], else: field_gates
      rule = Enum.reduce(rules, acc[target] || %{}, &intersect_rules/2)

      rule =
        if joins == [] do
          rule
        else
          Map.update(rule, "view_joins", Map.new(joins), fn existing ->
            Map.merge(existing, Map.new(joins), fn _, a, b -> intersect_rules(a, b) end)
          end)
        end

      if map_size(rule) == 0 do
        acc
      else
        Map.put(acc, target, rule)
      end
    end)
  end

  # Preserve every independent gate when a fork or state target declares its
  # own restrictions. Keep field names visible to the MCP's label checks.
  def intersect_rules(a, b) when a == b, do: a
  def intersect_rules(a, b) when a == %{}, do: b
  def intersect_rules(a, b) when b == %{}, do: a

  def intersect_rules(a, b) do
    rule =
      Map.merge(a, b)
      |> Map.put("view_target_rule", intersect_rules(a, b["view_target_rule"] || %{}))

    if is_map(a["hide_fields"]) and is_map(b["hide_fields"]) do
      Map.put(rule, "hide_fields", Map.merge(a["hide_fields"], b["hide_fields"]))
    else
      rule
    end
  end

  # Row/field/seal inheritance is handled by StateProjection. Whole-key gates
  # must also reach e.g. a computed count over a host-only named view.
  def protect_derived(scopes, ast) do
    sources =
      for query <- queries(ast),
          key = query["target"],
          key != query["collection"] or query["joins"] not in [nil, []],
          do: key

    if sources == [] or not is_map(ast["derived_keys"]) do
      scopes
    else
      affected = Autogenesis.StateProjection.derived_dependents(ast, sources) |> Map.new()
      # A derived key may depend on multiple independently restricted views.
      scopes =
        for key <- Enum.uniq(sources),
            gate <- role_gates(scopes[key]),
            {derived, _} <- Autogenesis.StateProjection.derived_dependents(ast, [key]),
            reduce: scopes do
          acc -> Map.update(acc, derived, gate, &intersect_rules(gate, &1))
        end

      ast
      |> Map.get("derived_keys", %{})
      |> Autogenesis.ActionExecutor.Values.ordered_derivations()
      |> Enum.with_index()
      |> Enum.reduce(scopes, fn {{name, spec}, rank}, acc ->
        if Map.has_key?(affected, name) do
          marker = {rank, spec, Autogenesis.ActionExecutor.Values.derivation_sources(spec)}

          Map.update(
            acc,
            name,
            %{"view_derivation" => marker},
            &Map.put(&1, "view_derivation", marker)
          )
        else
          acc
        end
      end)
    end
  end

  defp role_gates(rule) when is_map(rule) do
    own = if is_list(rule["read_roles"]), do: [Map.take(rule, ["read_roles"])], else: []
    own ++ role_gates(rule["view_target_rule"])
  end

  defp role_gates(_), do: []
end
