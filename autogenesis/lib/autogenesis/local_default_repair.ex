defmodule Autogenesis.LocalDefaultRepair do
  @moduledoc """
  Declares every `$local` key the AST actually uses in the top-level `"local"`
  map.

  `$local` keys are null until first written — `Builds.seed_local_defaults`
  seeds only what the `"local"` map declares, and the client `putIfAbsent`s
  those into `_localState`. An undeclared key therefore resolves to nil, which
  is quietly load-bearing in three places:

    * a filter bound to it resolves nil, and BOTH engines treat a nil filter
      value as "no filter" — so a list that should start empty renders every
      row instead;
    * `hidden_when` / `show` on it are false-y, so gates read inverted before
      the first keystroke;
    * an array-typed draft (MultiSelect / TagInput) has no `[]` to push into.

  Doctrine already requires the declaration ("INITIALIZE $local WITH THE
  TOP-LEVEL 'local' MAP"). Nothing enforced it: `StateBindingValidator`
  explicitly skips every `$local.` reference and never reads the `"local"` map,
  and `BindingConsistencyValidator` only fires on write-but-never-read.

  The default is inferred from the component that BINDS the key, because the
  right empty value is type-dependent — and a number input seeds `""`, not `0`,
  so the field renders blank rather than a pre-filled zero the user must clear
  (doctrine's own rule). Keys referenced only from actions get `""`.

  Renderer-owned reserved keys (`__screen__`, `__screen_params__`,
  `__edit_<name>_id`, `__cf_*`) are never declared — the renderer owns their
  lifecycle.

  Idempotent, and never overwrites an author-provided default. Runs inside
  `AstRepair.repair_all`, wrapped in `safe`.
  """

  @array_binders ~w(MultiSelect TagInput MemberPicker)
  @bool_binders ~w(Toggle Checkbox StatusToggle OpenSign)

  @local_ref ~r/\$local\.([A-Za-z_]\w*)/

  def repair(ast) when is_map(ast) do
    declared = map_or_empty(ast["local"])

    bound = bound_defaults(ast)
    referenced = referenced_keys(ast)

    missing =
      referenced
      |> Enum.reject(&reserved?/1)
      |> Enum.reject(&Map.has_key?(declared, &1))
      |> Enum.uniq()

    case missing do
      [] ->
        ast

      keys ->
        additions = Map.new(keys, fn k -> {k, Map.get(bound, k, "")} end)
        Map.put(ast, "local", Map.merge(additions, declared))
    end
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------

  # key => default, inferred from the component whose `bind` names it.
  defp bound_defaults(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> Enum.flat_map(&collect_binds/1)
    |> Map.new()
  end

  defp collect_binds(%{} = node) do
    here =
      case {Map.get(node, "bind"), Map.get(node, "type")} do
        {"$local." <> key, type} when is_binary(type) ->
          [{root_of(key), default_for(type)}]

        _ ->
          []
      end

    here ++ Enum.flat_map(Map.values(node), &collect_binds/1)
  end

  defp collect_binds(list) when is_list(list), do: Enum.flat_map(list, &collect_binds/1)
  defp collect_binds(_), do: []

  defp default_for(type) when type in @array_binders, do: []
  defp default_for(type) when type in @bool_binders, do: false
  defp default_for(_), do: ""

  # Every `$local.x` token anywhere in the serialized AST — binds, action
  # targets and value_sources, gates, derived match_values, screen params.
  defp referenced_keys(ast) do
    case Jason.encode(ast) do
      {:ok, json} ->
        @local_ref
        |> Regex.scan(json, capture: :all_but_first)
        |> List.flatten()
        |> Enum.uniq()

      _ ->
        []
    end
  end

  defp root_of(path), do: path |> String.split(".") |> List.first()

  defp reserved?(key), do: String.starts_with?(key, "__")

  defp map_or_empty(m) when is_map(m), do: m
  defp map_or_empty(_), do: %{}
end
