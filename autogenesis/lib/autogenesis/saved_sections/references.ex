defmodule Autogenesis.SavedSections.References do
  @moduledoc false
  @binding ~r/\$(state|local)\.([A-Za-z_][A-Za-z0-9_]*)/
  @name ~r/^[A-Za-z_][A-Za-z0-9_]*$/
  @state_fields ~w(target source lookup_source answer_source bind data_source votes sealed_until)
  @action_fields ~w(action action_id submit on_submit on_tap on_change on_mount steps do on_true on_false)

  # The same traversal reads and rewrites references. Field names, arbitrary
  # user-facing strings and enum values must survive even if one equals an ID.
  def refs(term), do: term |> walk(nil, %{}) |> elem(1)
  def rewrite(term, mapping), do: term |> walk(nil, mapping) |> elem(0)

  defp walk(%{} = term, _, mapping) do
    Enum.reduce(term, {%{}, MapSet.new()}, fn {k, v}, {map, refs} ->
      {value, found} =
        cond do
          k == "fields" and term["type"] == "set_local_fields" and is_map(v) ->
            Enum.reduce(v, {%{}, MapSet.new()}, fn {local, val}, {fields, buffer} ->
              {name, key_refs} = name("local", local, mapping)
              {val, value_refs} = walk(val, nil, mapping)

              {Map.put(fields, name, val),
               buffer |> MapSet.union(key_refs) |> MapSet.union(value_refs)}
            end)

          k in [
            "fields",
            "value_source",
            "update_payload",
            "action_payload",
            "params",
            "hide_fields"
          ] and is_map(v) ->
            # Row/payload keys are data, including legitimate fields named "target" or "action".
            data(v, mapping)

          k == "cases" and term["type"] == "dispatch" and is_map(v) ->
            Enum.reduce(v, {%{}, MapSet.new()}, fn {case_key, spec}, {cases, seen} ->
              {spec, found} = walk(spec, "steps", mapping)
              {Map.put(cases, case_key, spec), MapSet.union(seen, found)}
            end)

          true ->
            walk(v, k, mapping)
        end

      {Map.put(map, k, value), MapSet.union(refs, found)}
    end)
  end

  defp walk(list, key, mapping) when is_list(list) do
    Enum.map_reduce(list, MapSet.new(), fn item, refs ->
      {value, found} = walk(item, key, mapping)
      {value, MapSet.union(refs, found)}
    end)
  end

  defp walk(text, key, mapping) when is_binary(text) do
    family =
      cond do
        key == "collection" -> "collection"
        key in @action_fields or suffix?(key, "_action") or suffix?(key, "_action_id") -> "action"
        key in @state_fields or suffix?(key, "_source") or suffix?(key, "_target") -> "state"
        true -> nil
      end

    if family != nil and Regex.match?(@name, text) do
      name(family, text, mapping)
    else
      refs =
        for [_, family, key] <- Regex.scan(@binding, text), into: MapSet.new(), do: {family, key}

      text =
        Regex.replace(@binding, text, fn _, family, key ->
          "$" <> family <> "." <> Map.get(mapping, {family, key}, key)
        end)

      {text, refs}
    end
  end

  defp walk(other, _, _), do: {other, MapSet.new()}

  defp data(%{} = map, mapping) do
    Enum.reduce(map, {%{}, MapSet.new()}, fn {key, val}, {out, refs} ->
      {val, found} = data(val, mapping)
      {Map.put(out, key, val), MapSet.union(refs, found)}
    end)
  end

  defp data(list, mapping) when is_list(list) do
    Enum.map_reduce(list, MapSet.new(), fn val, refs ->
      {val, found} = data(val, mapping)
      {val, MapSet.union(refs, found)}
    end)
  end

  defp data(term, mapping), do: walk(term, nil, mapping)
  defp suffix?(key, suffix), do: is_binary(key) and String.ends_with?(key, suffix)

  defp name(family, key, mapping),
    do: {Map.get(mapping, {family, key}, key), MapSet.new([{family, key}])}
end
