defmodule Autogenesis.AstRepair.Synonyms do
  @moduledoc """
  Vocabulary repairs: component and topic synonyms, bound AudioPlayer to MediaCard, gate expressions, swipe twins, money literals.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  import Autogenesis.AstRepair.Walk

  # Conservative synonym table — only non-valid names the LLM reinvents, each
  # mapping to a real component type. (Keys must never be valid types.)
  @component_aliases %{
    "Dropdown" => "Select",
    "DropDown" => "Select",
    "ComboBox" => "Select",
    "DataTable" => "Table",
    "DataGrid" => "Table",
    "TextField" => "TextInput",
    "Input" => "TextInput",
    "Textarea" => "TextArea",
    "Switch" => "Toggle",
    "Label" => "Text",
    "Paragraph" => "Text",
    "Title" => "Heading",
    "Picture" => "Image",
    "Img" => "Image",
    "Btn" => "Button"
  }

  @topic_aliases %{
    "image" => "images",
    "photo" => "images",
    "photos" => "images",
    "stock_photos" => "images",
    "stock" => "markets",
    "stocks" => "markets",
    "weather_forecast" => "weather"
  }

  # ====================================================================
  # GATE EXPRESSIONS — an operator in show/visible_when/hidden_when is
  # ALWAYS-TRUE garbage (the $path interpolates, the operator stays literal).
  # App-level conditions ($state/$local/$context roots only) are hoisted into a
  # synthesized all_of/any_of derived key — same condition grammar as every
  # other server condition, validated downstream by ExpressionValidator — and
  # the gate is rewritten to read that key. Deterministic name from the
  # expression hash makes the pass idempotent (a rewritten gate has no
  # operator, so a second run is a no-op). Row-scoped expressions and mixed
  # &&/|| are left for UiExpressionValidator → fix_code (a Match restructure
  # needs intent).
  # ====================================================================

  # "disabled_when" and "disabled" are gates too, and were missing: that is
  # exactly how a Button carrying "disabled_when": "$item.stock == 0" shipped
  # with every row's button permanently dead (the gate read as the truthy
  # literal "24 == 0"). $item-rooted gates still fall through to the renderer's
  # closed comparison vocabulary -- gate_spec/1 below refuses to hoist them
  # because no top-level derived key can evaluate a per-row condition.
  @gate_props ~w(show visible_when hidden_when disabled_when disabled)
  @gate_op ~r/==|!=|&&|\|\||[<>]=?/
  @gate_root ~r/\$([a-zA-Z_]\w*)/u

  # `$state.flag == true` is just `$state.flag`, and the expression tokenizer has
  # no `true`/`false` literal — so without this the term is unparseable and the
  # whole gate declines to hoist. Rewriting it is exact, not a guess.
  # `== false` has no equivalent (the grammar has no negation), so it declines.
  @true_compare ~r/^\s*(\$[a-zA-Z_][\w.]*)\s*(?:==\s*true|!=\s*false)\s*$/

  # `$state.status == open` -> `$state.status == "open"`. The gate grammar takes
  # a bare word on the right; the expression grammar needs a string literal, and
  # a bare word tokenizes as an unexpected character. Only fires on a lone
  # unquoted identifier — a number, a $path, or an already-quoted value is left
  # exactly as it is.
  @bare_rhs ~r/^(\s*\$[a-zA-Z_][\w.]*\s*(?:==|!=)\s*)([A-Za-z_][A-Za-z0-9_-]*)\s*$/

  # ====================================================================
  # MONEY LITERALS — "price": "$3.50" baked as a display string breaks every
  # numeric read (array_sum, avg, revenue stats) and bypasses locale currency.
  # Coerce whole-string currency literals to numbers on money-named fields in
  # BAKED state, then pipe the bare inline reads of exactly those fields
  # through `| currency` so the display keeps its symbol (now locale-aware).
  # Only fields coerced in THIS pass get the display rewrite; already-piped
  # reads are left alone. Idempotent: numeric values don't match the literal
  # regex, so a second run coerces nothing and rewrites nothing.
  # ====================================================================

  @money_fields ~w(price unit_price from_price cost fee)
  @money_literal ~r/^[$€£]\s*(\d{1,7}(?:\.\d{1,2})?)$/
  # Display-only props. Deliberately excludes "value": EditInline/inputs read
  # and WRITE through it — piping a formatter there would round-trip junk.
  @money_props ~w(content title subtitle label caption text meta unit message
                  footer delta trailing trailing_badge tagline)

  # ====================================================================
  # COMPONENT SYNONYMS — only within the UI trees (screens/ui), never in
  # the actions map (action "type" values are a different vocabulary).
  # ====================================================================
  # ====================================================================
  # BOUND AUDIOPLAYER -> MEDIACARD
  #
  # AudioPlayer's bind mode WAS the "song of the moment" slot, and its owner
  # flow offered exactly two things: upload a file, or paste a DIRECT audio
  # url. The two links a person actually has — Spotify and YouTube — silently
  # did nothing, because neither is an audio file. That job now belongs to
  # MediaCard, which resolves any link server-side into art + title + artist +
  # a playable preview.
  #
  # This migrates the NODE, never the data. The bound key keeps its name and
  # its stored value, so a page that already has a plain url string keeps
  # working — MediaCard reads a bare string as a direct file. Only bind-mode
  # nodes move: an AudioPlayer with src/url is a hosted audio file, which is
  # still exactly what AudioPlayer is for.
  # ====================================================================
  def migrate_bound_audio_to_media_card(ast) do
    repair_ui_roots(ast, fn
      %{"type" => "AudioPlayer", "bind" => bind} = node when is_binary(bind) and bind != "" ->
        node
        |> Map.put("type", "MediaCard")
        |> Map.put("kind", "music")
        # src/url are meaningless once a bind wins, and "duration" is resolved
        # from the track now rather than authored.
        |> Map.drop(["src", "url", "duration"])

      node ->
        node
    end)
  end

  def alias_components(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", Map.new(screens, fn {k, root} -> {k, alias_node(root)} end))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", alias_node(ui))
          _ -> ast
        end
    end
  end

  defp alias_node(node) when is_map(node) do
    node =
      case Map.get(@component_aliases, node["type"]) do
        nil -> node
        canon -> Map.put(node, "type", canon)
      end

    Map.new(node, fn {k, v} -> {k, alias_node(v)} end)
  end

  defp alias_node(list) when is_list(list), do: Enum.map(list, &alias_node/1)
  defp alias_node(other), do: other

  # ====================================================================
  # TOPIC SYNONYMS — "topic" only appears on data actions, so a deep walk of
  # the actions map renaming matching topic strings is safe.
  # ====================================================================
  def alias_topics(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) -> Map.put(ast, "actions", deep_topic(actions))
      _ -> ast
    end
  end

  defp deep_topic(node) when is_map(node) do
    node =
      case node["topic"] do
        t when is_binary(t) ->
          case Map.get(@topic_aliases, t) do
            nil -> node
            canon -> Map.put(node, "topic", canon)
          end

        _ ->
          node
      end

    Map.new(node, fn {k, v} -> {k, deep_topic(v)} end)
  end

  defp deep_topic(list) when is_list(list), do: Enum.map(list, &deep_topic/1)
  defp deep_topic(other), do: other

  def gate_expression_repair(ast) when is_map(ast) do
    rewrites =
      ast
      |> gate_roots()
      |> Enum.reduce(MapSet.new(), &collect_gate_exprs/2)
      |> MapSet.to_list()
      |> Enum.flat_map(fn expr ->
        case gate_spec(expr) do
          nil -> []
          spec -> [{expr, gate_key(expr), spec}]
        end
      end)

    case rewrites do
      [] ->
        ast

      _ ->
        derived =
          Enum.reduce(rewrites, Map.get(ast, "derived_keys") || %{}, fn {_e, name, spec}, acc ->
            Map.put_new(acc, name, spec)
          end)

        lookup = Map.new(rewrites, fn {e, name, _} -> {e, "$state.#{name}"} end)

        ast
        |> Map.put("derived_keys", derived)
        |> repair_ui_roots(fn node ->
          Enum.reduce(@gate_props, node, fn key, n ->
            case Map.get(n, key) do
              v when is_binary(v) ->
                case Map.get(lookup, v) do
                  nil -> n
                  path -> Map.put(n, key, path)
                end

              _ ->
                n
            end
          end)
        end)
    end
  end

  def gate_expression_repair(ast), do: ast

  defp collect_gate_exprs(%{} = node, acc) do
    acc =
      Enum.reduce(@gate_props, acc, fn key, a ->
        case Map.get(node, key) do
          v when is_binary(v) ->
            if Regex.match?(@gate_op, v), do: MapSet.put(a, v), else: a

          _ ->
            a
        end
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_gate_exprs(v, a) end)
  end

  defp collect_gate_exprs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_gate_exprs/2)

  defp collect_gate_exprs(_other, acc), do: acc

  # nil = not mechanically fixable here (row-scoped roots, payload reads, or a
  # mixed &&/|| expression whose precedence needs intent).
  defp gate_spec(expr) do
    roots =
      @gate_root
      |> Regex.scan(expr)
      |> Enum.map(fn [_, r] -> r end)
      |> Enum.uniq()

    has_and = String.contains?(expr, "&&")
    has_or = String.contains?(expr, "||")

    cond do
      roots == [] -> nil
      not Enum.all?(roots, &(&1 in ~w(state local context))) -> nil
      has_and and has_or -> nil
      has_or -> hoist("any_of", split_gate(expr, "||"))
      has_and -> hoist("all_of", split_gate(expr, "&&"))
      true -> hoist("all_of", [String.trim(expr)])
    end
  end

  # A hoisted condition stops being a GATE and becomes an EXPRESSION, and the
  # two grammars are not the same. The gate grammar (UiExpressionValidator /
  # StateResolver.tryGate) allows a leading `!` and an unquoted right-hand side;
  # ExpressionValidator's tokenizer allows neither. Emitting terms verbatim
  # therefore manufactured errors that nothing downstream could fix —
  # expression_repair runs SEVEN steps before this one, so it never sees what
  # this synthesizes, and the model is then asked to repair a key it never
  # wrote. `"!$state.submitted && $state.is_open"` was a hard build failure.
  #
  # So: normalize what is mechanically decidable (quote a bare-word comparison
  # value), then REFUSE to hoist anything still unparseable. Declining is safe —
  # the gate stays where it was and UiExpressionValidator reports it against the
  # node the author actually wrote, which is the better error anyway.
  defp hoist(kind, conditions) do
    normalized = Enum.map(conditions, &normalize_hoisted/1)

    if Enum.all?(normalized, &(Autogenesis.ExpressionValidator.validate(&1) == :ok)),
      do: %{"from" => kind, "conditions" => normalized},
      else: nil
  end

  defp normalize_hoisted(term), do: term |> drop_boolean_compare() |> quote_bare_rhs()

  defp drop_boolean_compare(term) when is_binary(term) do
    case Regex.run(@true_compare, term) do
      [_, path] -> path
      _ -> term
    end
  end

  defp drop_boolean_compare(term), do: term

  defp quote_bare_rhs(term) when is_binary(term) do
    case Regex.run(@bare_rhs, term) do
      [_, lhs, word] when word not in ~w(true false null) -> lhs <> "\"" <> word <> "\""
      _ -> term
    end
  end

  defp quote_bare_rhs(term), do: term

  defp split_gate(expr, sep),
    do: expr |> String.split(sep) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  # ====================================================================
  # SWIPE TWIN — a gesture is additive, never the only path.
  #
  # A List with `swipe_action` and nothing in its row template wired to that
  # action is rejected by InteractionValidator, and there was no repair: the
  # row's only delete path was a gesture, so the action was undiscoverable and
  # unreachable by keyboard or screen reader. The catalog used to actively teach
  # it ("the native swipe-to-delete, so you can drop a per-row ✕ button") and
  # four shipped templates demonstrated it, which made it a guaranteed three
  # fix_code passes on the single most common archetype on the platform — to-do,
  # packing, shopping, chores.
  #
  # The fix has exactly one correct shape, so mechanize it: give the row a
  # visible control wired to the SAME action. On a ListRow that is an actions:[]
  # entry (the slot built for it); on any other row shape, a Flex pairing the
  # original row with a ghost Delete button.
  #
  # Idempotent: keyed on the swipe action being absent from the template, which
  # stops being true the moment this runs.
  # ====================================================================

  def synthesize_swipe_twin(ast) when is_map(ast), do: repair_ui_roots(ast, &add_swipe_twin/1)
  def synthesize_swipe_twin(ast), do: ast

  defp add_swipe_twin(%{"type" => "List"} = node) do
    swipe = Map.get(node, "swipe_action")
    tmpl = Map.get(node, "template")

    with true <- is_binary(swipe) and swipe != "",
         true <- is_map(tmpl),
         false <- action_id_present?(tmpl, swipe) do
      Map.put(node, "template", attach_swipe_twin(tmpl, swipe, list_iterator(node)))
    else
      _ -> node
    end
  end

  defp add_swipe_twin(node), do: node

  defp list_iterator(node) do
    case Map.get(node, "iterator") do
      it when is_binary(it) and it != "" -> it
      _ -> "item"
    end
  end

  # Mirrors InteractionValidator.collect_action_ids/2 — `action_id` anywhere in
  # the template subtree counts, including inside `actions`/`menu` prop lists,
  # which are not UI child nodes.
  defp action_id_present?(node, id) when is_map(node) do
    Map.get(node, "action_id") == id or
      Enum.any?(Map.values(node), &action_id_present?(&1, id))
  end

  defp action_id_present?(list, id) when is_list(list),
    do: Enum.any?(list, &action_id_present?(&1, id))

  defp action_id_present?(_other, _id), do: false

  defp attach_swipe_twin(%{"type" => "ListRow"} = row, swipe, iter) do
    existing = if is_list(row["actions"]), do: row["actions"], else: []

    Map.put(row, "actions", existing ++ [swipe_twin_action(swipe, iter)])
  end

  defp attach_swipe_twin(row, swipe, iter) do
    %{
      "type" => "Flex",
      "direction" => "row",
      "align" => "center",
      "gap" => "snug",
      "children" => [Map.put(row, "expanded", true), swipe_twin_button(swipe, iter)]
    }
  end

  # The swipe fires with the ROW'S ID (the renderer passes rowId), so the twin
  # must send the same payload or the two paths would not be the same action.
  defp swipe_twin_action(swipe, iter) do
    %{
      "action_id" => swipe,
      "action_payload" => "$#{iter}.id",
      "icon" => "trash",
      "label" => "Delete",
      "tone" => "danger"
    }
  end

  defp swipe_twin_button(swipe, iter) do
    %{
      "type" => "Button",
      "variant" => "ghost",
      "size" => "sm",
      "icon" => "trash",
      "label" => "Delete",
      "tone" => "danger",
      "action_id" => swipe,
      "action_payload" => "$#{iter}.id"
    }
  end

  defp gate_key(expr),
    do: "gate_" <> Integer.to_string(:erlang.phash2(expr, 1_679_616), 36)

  def money_literal_repair(ast) when is_map(ast) do
    {state, coerced} = coerce_money(Map.get(ast, "state") || %{}, MapSet.new())
    ast = Map.put(ast, "state", state)

    case MapSet.to_list(coerced) do
      [] ->
        ast

      fields ->
        re = ~r/(\$[a-zA-Z_][\w.]*\.(?:#{Enum.join(fields, "|")}))\b(?!\s*\|)/

        repair_ui_roots(ast, fn node ->
          Enum.reduce(@money_props, node, fn key, n ->
            case Map.get(n, key) do
              v when is_binary(v) ->
                Map.put(n, key, Regex.replace(re, v, "\\1 | currency"))

              _ ->
                n
            end
          end)
        end)
    end
  end

  def money_literal_repair(ast), do: ast

  defp coerce_money(%{} = m, acc) do
    Enum.reduce(m, {%{}, acc}, fn {k, v}, {out, a} ->
      if k in @money_fields and is_binary(v) do
        case Regex.run(@money_literal, String.trim(v)) do
          [_, num | _] -> {Map.put(out, k, parse_money(num)), MapSet.put(a, k)}
          _ -> {Map.put(out, k, v), a}
        end
      else
        {v2, a2} = coerce_money(v, a)
        {Map.put(out, k, v2), a2}
      end
    end)
  end

  defp coerce_money(list, acc) when is_list(list),
    do: Enum.map_reduce(list, acc, &coerce_money/2)

  defp coerce_money(other, acc), do: {other, acc}

  defp parse_money(s) do
    if String.contains?(s, "."), do: String.to_float(s), else: String.to_integer(s)
  end
end
