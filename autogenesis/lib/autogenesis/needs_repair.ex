defmodule Autogenesis.NeedsRepair do
  @moduledoc """
  CARE-PLAN §1g — mechanical repair: a HAND-ROLLED dietary/allergy input
  becomes nothing, because the platform collects needs inside the Rsvp.

  Before the primitive, a potluck page would grow a "Dietary needs"
  MultiSelect (vegetarian / vegan / gluten-free / nut allergy …) bound to a
  `$local` draft that an insert copied into a row field. That duplicates
  what the Rsvp step now asks once, and it puts a health-adjacent fact into
  generated state where the privacy gate can't reach it.

  DELIBERATELY NARROW (a repair that guesses is worse than a fix_code
  round-trip). It removes an input node only when ALL of these hold:

    * its type is a pick control (Select / MultiSelect / ChipGroup /
      RadioGroup / TagInput / SegmentedControl) whose options name at least
      two dietary needs from the vocabulary (labels or keys, any case);
    * it binds a `$local.<key>` draft;
    * every reference to that draft is part of the copy-into-the-row pattern —
      the control's own `bind`, a `value_source` field, a `clear_bind` entry,
      a `requires` entry — and no row template reads the stored field back
      (`$item.<field>`).

  Then: the node goes, the `value_source` fields fed by the draft go, its
  `clear_bind` and `requires` entries go, the `local` seed goes. A reference
  ANYWHERE ELSE (a `visible_when`, a Text binding, a condition) means the draft
  is doing more than the pattern — that is intent, and the AST is untouched.

  ## Why sites and not a count

  This used to compare a COUNT of `"$local.<key>"` occurrences in the encoded
  AST against `1 + length(value_source fields)`. `clear_bind` is part of the
  same pattern and is not in that sum, so a correctly-written insert — which is
  what the doctrine teaches and what the corpus contains — silently failed the
  guard and the repair never fired. Worse, `detect/1` skipped the arithmetic and
  so disagreed with `repair/1` about the same AST. Both now run the same site
  analysis, so they cannot come apart, and a new legitimate site is one clause
  in `site/2` rather than an off-by-one nobody can see.

  ## The one dietary input a page MAY build

  A pick control feeding the field a `claims` pointer declares as `"diet"` is
  the DISH's tags, not a guest's needs, and is never touched — see
  `feeds_declared_diet?/2`. The two are indistinguishable on shape; the pointer
  is what tells them apart.
  """

  alias Autogenesis.AstWalker

  @pick_types ~w(Select MultiSelect ChipGroup RadioGroup TagInput SegmentedControl)

  # Anything that reads as a dietary option, lower-cased.
  @synonyms ~w(vegetarian vegan pescatarian gluten-free gluten_free glutenfree
               dairy-free dairy_free dairyfree nut nuts nut-free nut_allergy
               shellfish halal kosher no-alcohol alcohol-free veggie)

  def repair(ast) when is_map(ast) do
    case ast |> candidates() |> Enum.filter(&removable?(ast, &1)) do
      [] -> ast
      cands -> Enum.reduce(cands, ast, &remove/2)
    end
  rescue
    _ -> ast
  end

  def repair(other), do: other

  @doc """
  The `$local` keys this repair WOULD remove from this AST (for tests/corpus).

  Runs the same predicate `repair/1` does, so the two agree by construction.
  """
  def detect(ast) when is_map(ast),
    do: ast |> candidates() |> Enum.filter(&removable?(ast, &1)) |> Enum.map(& &1.key)

  def detect(_), do: []

  defp candidates(ast) do
    AstWalker.reduce_nodes(ast, [], fn node, acc ->
      with type when type in @pick_types <- node["type"],
           true <- dietary_options?(node["options"]),
           "$local." <> key <- to_string(node["bind"] || ""),
           true <- key != "" and not String.contains?(key, ".") do
        [%{key: key, nid: node["nid"], type: type} | acc]
      else
        _ -> acc
      end
    end)
    |> Enum.uniq_by(& &1.key)
    |> Enum.reject(&feeds_declared_diet?(ast, &1))
  end

  # DOCTRINE-AUDIT §10a. A pick control over the DISH vocabulary, feeding the
  # field the claims pointer declares as "diet", is the SANCTIONED dietary
  # input -- the one this repair must never touch. The ban it enforces is about
  # collecting a GUEST's needs, which the Rsvp owns; what a PLATE is remains the
  # page's to ask, and the coverage watcher reads exactly this field.
  #
  # Without this the two are indistinguishable: both are a pick control over
  # diet words, bound to $local, copied into a row on insert.
  defp feeds_declared_diet?(ast, %{key: key}) do
    fed = fed_fields(ast, "$local." <> key)

    ast
    |> Autogenesis.Claims.declared_specs()
    |> Enum.any?(fn
      %{diet: f} when is_binary(f) -> f in fed
      _ -> false
    end)
  end

  defp dietary_options?(list) when is_list(list) do
    hits =
      list
      |> Enum.flat_map(fn
        %{} = o -> [o["value"], o["label"]]
        s when is_binary(s) -> [s]
        _ -> []
      end)
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&(&1 |> String.downcase() |> String.trim()))
      |> Enum.filter(fn s -> Enum.any?(@synonyms, &String.contains?(s, &1)) end)
      |> Enum.uniq()

    length(hits) >= 2
  end

  defp dietary_options?(_), do: false

  # Every reference to the draft is part of the pattern, and nothing displays
  # what it stored.
  defp removable?(ast, %{key: key}) do
    ref = "$local." <> key
    sites = sites(ast, ref)
    json = Jason.encode!(ast)
    fields = fed_fields(ast, ref)

    read_back? = Enum.any?(fields, fn f -> String.contains?(json, "$item." <> f) end)

    sites != [] and :other not in sites and :copy in sites and not read_back?
  end

  defp remove(%{key: key} = cand, ast) do
    ref = "$local." <> key

    ast
    |> drop_node(cand)
    |> drop_fed_fields(ref)
    |> drop_list_entries(ref)
    |> drop_local_seed(key)
  end

  # Where in the tree each occurrence of the draft sits. `ctx` is the key of the
  # enclosing map, which is how a value_source FIELD (whose own key is the field
  # name, not "value_source") is recognised.
  defp sites(node, ref), do: node |> scan(nil, ref, []) |> Enum.reverse()

  defp scan(%{} = m, ctx, ref, acc) do
    Enum.reduce(m, acc, fn {k, v}, a ->
      if is_binary(v) and v == ref, do: [site(k, ctx) | a], else: scan(v, k, ref, a)
    end)
  end

  defp scan(l, ctx, ref, acc) when is_list(l) do
    Enum.reduce(l, acc, fn v, a ->
      if is_binary(v) and v == ref, do: [site(ctx, ctx) | a], else: scan(v, ctx, ref, a)
    end)
  end

  defp scan(v, ctx, ref, acc) when is_binary(v),
    do: if(v == ref, do: [site(ctx, ctx) | acc], else: acc)

  defp scan(_, _, _, acc), do: acc

  defp site("bind", _), do: :control
  defp site("clear_bind", _), do: :clear
  defp site("requires", _), do: :requires
  defp site(_field, "value_source"), do: :copy
  defp site(_, _), do: :other

  # Field names whose value_source value IS the draft.
  defp fed_fields(ast, ref) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&sources/1)
    |> Enum.flat_map(fn vs -> for {f, v} <- vs, v == ref, do: f end)
    |> Enum.uniq()
  end

  defp sources(%{"value_source" => %{} = vs} = a),
    do: [vs | Enum.flat_map(Map.delete(a, "value_source"), fn {_k, v} -> sources(v) end)]

  defp sources(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> sources(v) end)
  defp sources(l) when is_list(l), do: Enum.flat_map(l, &sources/1)
  defp sources(_), do: []

  defp drop_node(ast, %{nid: nid, key: key}) do
    AstWalker.map_ast(ast, fn node ->
      case node["children"] do
        list when is_list(list) ->
          Map.put(
            node,
            "children",
            Enum.reject(list, fn
              %{} = c ->
                (is_binary(nid) and c["nid"] == nid) or
                  (c["type"] in @pick_types and to_string(c["bind"] || "") == "$local." <> key)

              _ ->
                false
            end)
          )

        _ ->
          node
      end
    end)
  end

  defp drop_fed_fields(ast, ref) do
    actions =
      (Map.get(ast, "actions") || %{})
      |> Map.new(fn {id, a} -> {id, strip_sources(a, ref)} end)

    Map.put(ast, "actions", actions)
  end

  defp strip_sources(%{"value_source" => %{} = vs} = a, ref) do
    a
    |> Map.put("value_source", vs |> Enum.reject(fn {_f, v} -> v == ref end) |> Map.new())
    |> Map.new(fn {k, v} -> if k == "value_source", do: {k, v}, else: {k, strip_sources(v, ref)} end)
  end

  defp strip_sources(%{} = m, ref), do: Map.new(m, fn {k, v} -> {k, strip_sources(v, ref)} end)
  defp strip_sources(l, ref) when is_list(l), do: Enum.map(l, &strip_sources(&1, ref))
  defp strip_sources(v, _ref), do: v

  # The pattern's OTHER two sites. Leaving the draft in a clear_bind is dead
  # noise; leaving it in a `requires` is worse -- the submit button would wait
  # forever on a control that is no longer on the page.
  defp drop_list_entries(ast, ref) do
    AstWalker.map_ast(ast, &strip_entries(&1, ref))
    |> strip_actions(ref)
  end

  defp strip_actions(ast, ref) do
    case Map.get(ast, "actions") do
      %{} = actions -> Map.put(ast, "actions", Map.new(actions, fn {id, a} -> {id, deep_strip(a, ref)} end))
      _ -> ast
    end
  end

  defp deep_strip(%{} = m, ref), do: m |> strip_entries(ref) |> Map.new(fn {k, v} -> {k, deep_strip(v, ref)} end)
  defp deep_strip(l, ref) when is_list(l), do: Enum.map(l, &deep_strip(&1, ref))
  defp deep_strip(v, _ref), do: v

  defp strip_entries(%{} = node, ref) do
    Enum.reduce(~w(clear_bind requires), node, fn k, acc ->
      case Map.get(acc, k) do
        ^ref -> Map.delete(acc, k)
        l when is_list(l) -> put_or_drop(acc, k, Enum.reject(l, &(&1 == ref)))
        _ -> acc
      end
    end)
  end

  defp strip_entries(other, _ref), do: other

  defp put_or_drop(node, k, []), do: Map.delete(node, k)
  defp put_or_drop(node, k, list), do: Map.put(node, k, list)

  defp drop_local_seed(ast, key) do
    case Map.get(ast, "local") do
      %{} = l -> Map.put(ast, "local", Map.delete(l, key))
      _ -> ast
    end
  end
end
