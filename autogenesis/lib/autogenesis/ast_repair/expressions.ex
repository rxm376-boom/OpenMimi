defmodule Autogenesis.AstRepair.Expressions do
  @moduledoc """
  Expression repairs: JS ternaries, boolean conditions, derived-key prefixes, Wikimedia SVG images.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  import Autogenesis.AstRepair.Walk

  # ====================================================================
  # THE JS TERNARY  ("A ? B : C")
  # ====================================================================
  # Not in ANY grammar this platform has. ExpressionValidator's tokenizer
  # rejects `?`; the gate grammar rejects it; a binding can only interpolate
  # $paths and literal text, so in a "label" it renders as visible junk. It is
  # nonetheless the single most reflexive thing a code-trained model writes,
  # and on a real build (a classroom points auction) it was BOTH retries — one
  # in a compute action, one in a Button label — for a prompt that otherwise
  # passed clean.
  #
  # Three landing sites, one correct rewrite each:
  #
  #   1. A compute ACTION.
  #      {"type":"compute","target":"t","expression":"C ? A : B"}
  #        -> {"type":"conditional","condition":"C",
  #            "on_true":[<write t = A>],"on_false":[<write t = B>]}
  #      The branch write is update_state for a literal/path arm and compute
  #      for an arm that still carries an operator ("$state.n * 2"), because
  #      update_state does not evaluate arithmetic.
  #
  #   2. A compute DERIVED KEY.
  #   3. A UI STRING PROP (label / content / title / ...).
  #      Both become map_lookup, the spelling the catalog already teaches for
  #      "value -> label":
  #        "$state.phase == \"open\" ? \"Close\" : \"Open\""
  #          -> {"from":"map_lookup","value":"$state.phase",
  #              "cases":{"open":"Close"},"default":"Open"}
  #      For a prop, the key is synthesized and the prop becomes "$state.<key>"
  #      — one node, no duplication. This matters for UX, not just latency:
  #      left to fix_code the label case comes back as a Match wrapping three
  #      near-identical Buttons plus three copy keys, two of which hold the
  #      same string. Same pixels, three times the tree, and every later edit
  #      has to be made in three places.
  #
  # NARROW BY CONSTRUCTION. 2 and 3 require the whole value to be exactly
  # `$path ==|!= <literal> ? <literal> : <literal>` — anchored, one `?`, one
  # unquoted `:`, no $paths in the arms (map_lookup returns its case values
  # RAW, so a path arm would render as the literal text "$state.x"). Prose that
  # happens to contain " ? " cannot match. Gate props are skipped: they belong
  # to gate_expression_repair. Anything outside this still goes to fix_code,
  # reported against the node the author wrote.
  # ====================================================================

  # Props whose ternary is gate_expression_repair's problem, not ours (kept in
  # sync with @gate_props by hand — attributes must be defined before use and
  # that one lives further down the file).
  @ternary_skip_props ~w(show visible_when hidden_when disabled_when disabled
                         nid type action_id id)

  # `$path ==|!= <literal>` — the only condition shape map_lookup can express.
  @ternary_cond ~r/^\s*\$(state|local|context)\.([\w.]+)\s*(==|!=)\s*(.+?)\s*$/

  # ====================================================================
  # BOOLEAN CONDITIONS -> NESTED CONDITIONALS
  # ====================================================================
  # A conditional whose condition joins two tests with `&&` or `||` is a
  # guaranteed build failure — ExpressionValidator rejects it with "unexpected
  # character: &" — and it is worse than it looks if it ever slips past:
  # evaluate_condition/1's bare_literal? guard excludes `+ * ^ < > = ( ) ! %`
  # but NOT `&`, so an injected "1 && 0" reaches Abacus, fails to parse, and
  # degrades to truthy_literal?("1 && 0") — a non-empty string, which is TRUE.
  # An always-true guard on a spend/bid path is the worst kind of silent bug.
  #
  # The rewrite has exactly one correct answer, which is why it belongs here:
  #
  #   {"condition":"A && B","on_true":[X],"on_false":[Y]}
  #     -> A ? (B ? X : Y) : Y
  #   {"condition":"A || B","on_true":[X],"on_false":[Y]}
  #     -> A ? X : (B ? X : Y)
  #
  # The duplicated branch is a copy of the SAME steps, and only one path ever
  # executes, so effects still happen exactly once. Observed on a real build
  # (a classroom points auction: "$local.bid_amount > $state.item.high_bid &&
  # $state.me.points >= $local.bid_amount"), where it cost a full fix_code pass.
  #
  # DELIBERATELY NARROW: only a single operator kind, only at the top level, and
  # only when neither side contains parentheses. Mixed `&&`/`||` and anything
  # parenthesised has ambiguous precedence and stays an error — the same line
  # gate_expression_repair draws.
  @bool_split_max_depth 4

  # ====================================================================
  # WIKIMEDIA SVG IMAGES — models hand-write upload.wikimedia.org URLs for
  # logos/marks, and those files are usually SVG, which the raster image
  # pipeline can't always serve well. Wikimedia serves a rasterized PNG
  # thumbnail of every SVG at a deterministic /thumb/ URL — rewrite to it.
  # Idempotent: thumb URLs have "/thumb/" after the project segment, which
  # the pattern can't match.
  # ====================================================================
  @wikimedia_svg ~r|https://upload\.wikimedia\.org/wikipedia/([\w\-]+)/([0-9a-fA-F])/([0-9a-fA-F]{2})/([^/\s"']+?\.svg)|

  def ternary_repair(ast) when is_map(ast) do
    ast
    |> ternary_actions()
    |> ternary_derived()
    |> ternary_props()
  end

  def ternary_repair(ast), do: ast

  # ---- 1. compute ACTION -> conditional ------------------------------------

  defp ternary_actions(ast) do
    ast
    |> update_present("actions", fn
      actions when is_map(actions) ->
        Map.new(actions, fn {id, a} -> {id, ternary_action_node(a)} end)

      other ->
        other
    end)
    |> update_present("triggers", fn
      triggers when is_list(triggers) ->
        Enum.map(triggers, fn
          %{} = trig -> update_present(trig, "do", &ternary_action_steps/1)
          other -> other
        end)

      other ->
        other
    end)
  end

  defp ternary_action_steps(steps) when is_list(steps), do: Enum.map(steps, &ternary_action_node/1)
  defp ternary_action_steps(other), do: other

  defp ternary_action_node(node) when is_map(node) do
    node =
      node
      |> update_present("steps", &ternary_action_steps/1)
      |> update_present("on_true", &ternary_action_steps/1)
      |> update_present("on_false", &ternary_action_steps/1)
      |> update_present("on_fire", &ternary_action_steps/1)
      |> update_present("do", &ternary_action_steps/1)
      |> update_present("cases", fn
        cases when is_map(cases) ->
          Map.new(cases, fn
            {k, steps} when is_list(steps) -> {k, ternary_action_steps(steps)}
            {k, other} -> {k, other}
          end)

        other ->
          other
      end)

    case node do
      %{"type" => "compute", "target" => target, "expression" => expr}
      when is_binary(target) and is_binary(expr) ->
        case split_ternary(expr) do
          {:ok, cond_str, left, right} ->
            node
            |> Map.drop(["expression"])
            |> Map.put("type", "conditional")
            |> Map.put("condition", cond_str)
            |> Map.put("on_true", [ternary_write(target, left)])
            |> Map.put("on_false", [ternary_write(target, right)])
            |> Map.delete("target")

          :error ->
            node
        end

      _ ->
        node
    end
  end

  defp ternary_action_node(node), do: node

  # A quoted string, a number, a boolean or a single $path is a plain WRITE.
  # Anything else still carries operators ("$state.n * 2") and has to be
  # COMPUTED, because update_state does not evaluate arithmetic. Tested on the
  # value's SHAPE, never on "does it contain a dash" — "Non-member" is a string.
  defp ternary_write(target, arm) do
    t = String.trim(arm)

    plain? =
      String.starts_with?(t, "\"") or String.starts_with?(t, "'") or
        t in ["true", "false"] or
        Regex.match?(~r/^-?\d+(?:\.\d+)?$/, t) or
        Regex.match?(~r/^\$[\w.]+$/, t)

    if plain? do
      %{"type" => "update_state", "target" => target, "value_source" => unquote_literal(t)}
    else
      %{"type" => "compute", "target" => target, "expression" => t}
    end
  end

  # ---- 2. compute DERIVED KEY -> map_lookup --------------------------------

  defp ternary_derived(ast) do
    update_present(ast, "derived_keys", fn
      derived when is_map(derived) ->
        Map.new(derived, fn
          {name, %{"from" => "compute", "expression" => expr} = spec} when is_binary(expr) ->
            case map_lookup_spec(expr) do
              nil -> {name, spec}
              built -> {name, built}
            end

          other ->
            other
        end)

      other ->
        other
    end)
  end

  # ---- 3. UI STRING PROP -> synthesized map_lookup key ---------------------

  defp ternary_props(ast) do
    rewrites =
      ast
      |> gate_roots()
      |> Enum.reduce(MapSet.new(), &collect_ternary_props/2)
      |> MapSet.to_list()
      |> Enum.flat_map(fn expr ->
        case map_lookup_spec(expr) do
          nil -> []
          spec -> [{expr, ternary_key(expr), spec}]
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
          Map.new(node, fn
            {k, v} when is_binary(v) ->
              if k in @ternary_skip_props,
                do: {k, v},
                else: {k, Map.get(lookup, v, v)}

            other ->
              other
          end)
        end)
    end
  end

  defp collect_ternary_props(%{} = node, acc) do
    acc =
      Enum.reduce(node, acc, fn
        {k, v}, a when is_binary(v) ->
          if k in @ternary_skip_props or map_lookup_spec(v) == nil, do: a, else: MapSet.put(a, v)

        {_k, _v}, a ->
          a
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_ternary_props(v, a) end)
  end

  defp collect_ternary_props(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_ternary_props/2)

  defp collect_ternary_props(_other, acc), do: acc

  defp ternary_key(expr),
    do: "label_" <> Integer.to_string(:erlang.phash2(expr, 1_679_616), 36)

  # ---- shared ---------------------------------------------------------------

  # nil unless the WHOLE string is `$path ==|!= <literal> ? <literal> : <literal>`
  # with literal (never $path) arms — the only shape map_lookup reproduces
  # exactly. `!=` simply swaps which arm is the case and which is the default.
  defp map_lookup_spec(expr) when is_binary(expr) do
    with {:ok, cond_str, left, right} <- split_ternary(expr),
         [_, ns, rest, op, rhs] <- Regex.run(@ternary_cond, cond_str) || :error,
         false <- String.starts_with?(rhs, "$"),
         key when is_binary(key) <- unquote_string(rhs),
         hit when is_binary(hit) <- unquote_string(left),
         miss when is_binary(miss) <- unquote_string(right) do
      {c, d} = if op == "==", do: {hit, miss}, else: {miss, hit}

      %{
        "from" => "map_lookup",
        "value" => "$#{ns}.#{rest}",
        "cases" => %{key => c},
        "default" => d
      }
    else
      _ -> nil
    end
  end

  defp map_lookup_spec(_), do: nil

  # One `?`, and exactly one `:` outside quotes. Anything else is ambiguous and
  # stays an error.
  defp split_ternary(str) when is_binary(str) do
    case String.split(str, "?") do
      [c, rest] ->
        case unquoted_colon_split(rest) do
          {:ok, l, r} ->
            {left, right} = {String.trim(l), String.trim(r)}
            cond_str = String.trim(c)

            if cond_str == "" or left == "" or right == "",
              do: :error,
              else: {:ok, cond_str, left, right}

          :error ->
            :error
        end

      _ ->
        :error
    end
  end

  defp split_ternary(_), do: :error

  defp unquoted_colon_split(str) do
    {idxs, _} =
      str
      |> String.graphemes()
      |> Enum.reduce({[], {0, nil}}, fn ch, {hits, {i, quote}} ->
        cond do
          quote != nil and ch == quote -> {hits, {i + 1, nil}}
          quote != nil -> {hits, {i + 1, quote}}
          ch in ["\"", "'"] -> {hits, {i + 1, ch}}
          ch == ":" -> {[i | hits], {i + 1, nil}}
          true -> {hits, {i + 1, nil}}
        end
      end)

    case idxs do
      [i] -> {:ok, String.slice(str, 0, i), String.slice(str, (i + 1)..-1//1)}
      _ -> :error
    end
  end

  # A quoted literal -> its contents. A bare word -> itself. Anything carrying a
  # $path or an operator -> nil (not a literal).
  defp unquote_string(s) do
    t = String.trim(s)

    cond do
      String.length(t) >= 2 and String.starts_with?(t, "\"") and String.ends_with?(t, "\"") ->
        String.slice(t, 1..-2//1)

      String.length(t) >= 2 and String.starts_with?(t, "'") and String.ends_with?(t, "'") ->
        String.slice(t, 1..-2//1)

      Regex.match?(~r/^[\w .\-–—+%#!?()\/]+$/u, t) and not String.contains?(t, "$") ->
        t

      true ->
        nil
    end
  end

  # For an action WRITE the arm keeps its type: a quoted literal loses the
  # quotes, a number becomes a number, a $path stays a path.
  defp unquote_literal(s) do
    t = String.trim(s)

    cond do
      String.starts_with?(t, "$") ->
        t

      Regex.match?(~r/^-?\d+$/, t) ->
        String.to_integer(t)

      Regex.match?(~r/^-?\d*\.\d+$/, t) ->
        String.to_float(t)

      t in ["true", "false"] ->
        t == "true"

      true ->
        case unquote_string(t) do
          nil -> t
          lit -> lit
        end
    end
  end

  def split_boolean_conditions(ast) when is_map(ast) do
    ast
    |> update_present("actions", fn
      actions when is_map(actions) ->
        Map.new(actions, fn {id, a} -> {id, split_bool_node(a, 0)} end)

      other ->
        other
    end)
    |> update_present("triggers", fn
      triggers when is_list(triggers) ->
        Enum.map(triggers, fn
          %{} = trig -> update_present(trig, "do", &split_bool_steps(&1, 0))
          other -> other
        end)

      other ->
        other
    end)
  end

  def split_boolean_conditions(ast), do: ast

  defp split_bool_steps(steps, depth) when is_list(steps),
    do: Enum.map(steps, &split_bool_node(&1, depth))

  defp split_bool_steps(other, _depth), do: other

  defp split_bool_node(node, depth) when is_map(node) and depth <= @bool_split_max_depth do
    node =
      node
      |> update_present("steps", &split_bool_steps(&1, depth + 1))
      |> update_present("on_true", &split_bool_steps(&1, depth + 1))
      |> update_present("on_false", &split_bool_steps(&1, depth + 1))
      |> update_present("on_fire", &split_bool_steps(&1, depth + 1))
      |> update_present("do", &split_bool_steps(&1, depth + 1))
      |> update_present("cases", fn
        cases when is_map(cases) ->
          Map.new(cases, fn
            {k, steps} when is_list(steps) -> {k, split_bool_steps(steps, depth + 1)}
            {k, other} -> {k, other}
          end)

        other ->
          other
      end)

    case node do
      %{"type" => "conditional", "condition" => cond_str} when is_binary(cond_str) ->
        split_conditional(node, cond_str, depth)

      _ ->
        node
    end
  end

  defp split_bool_node(node, _depth), do: node

  defp split_conditional(node, cond_str, depth) do
    case split_boolean_operands(cond_str) do
      {:ok, op, left, right} ->
        on_true = List.wrap(node["on_true"])
        on_false = List.wrap(node["on_false"])

        # The inner conditional inherits BOTH branches unchanged; only the outer
        # keeps the original nid (the inner is new and NodeIdentity stamps it).
        inner =
          node
          |> Map.drop(["nid"])
          |> Map.put("condition", right)

        rebuilt =
          case op do
            # A && B  ->  A ? (B ? X : Y) : Y
            :and ->
              node
              |> Map.put("condition", left)
              |> Map.put("on_true", [inner])
              |> Map.put("on_false", on_false)

            # A || B  ->  A ? X : (B ? X : Y)
            :or ->
              node
              |> Map.put("condition", left)
              |> Map.put("on_true", on_true)
              |> Map.put("on_false", [inner])
          end

        # The inner half may itself be "B && C" — recurse, bounded.
        split_bool_node(rebuilt, depth + 1)

      :error ->
        node
    end
  end

  # Split on ONE top-level operator kind. Refuses mixed operators, parentheses,
  # more than one operator kind, and an empty side.
  defp split_boolean_operands(str) do
    has_and? = String.contains?(str, "&&")
    has_or? = String.contains?(str, "||")

    cond do
      String.contains?(str, "(") or String.contains?(str, ")") -> :error
      has_and? and has_or? -> :error
      has_and? -> halves(str, "&&", :and)
      has_or? -> halves(str, "||", :or)
      true -> :error
    end
  end

  defp halves(str, sep, op) do
    case String.split(str, sep, parts: 2) do
      [l, r] ->
        left = String.trim(l)
        right = String.trim(r)

        if left == "" or right == "", do: :error, else: {:ok, op, left, right}

      _ ->
        :error
    end
  end

  # NOTE — deliberately NOT repaired: literal UI copy hoisted into $state
  # ("event_name": "Bake Sale" bound from a Heading). It LOOKS like junk
  # indirection, but a Text/Heading/Button/Link bound to a top-level $state key
  # is owner tap-to-editable in Edit Mode (__owner_field_update__, a platform
  # writer invisible to the AST) — templates hoist copy into state ON PURPOSE
  # so owners can personalize it. Inlining the literal would silently strip
  # that affordance, and "junk label key" vs "deliberate editable copy" cannot
  # be told apart mechanically. Fails this pipeline's bar (exactly one correct
  # answer), so it stays.

  # ====================================================================
  # DERIVED-KEY PREFIX — models sometimes bind to "$state.derived_<k>" when the
  # derived key is stored under its PLAIN name "<k>" (no prefix). That binding
  # resolves empty (broken-on-first-load) and otherwise costs a fix_code pass.
  # Unambiguous to repair: rewrite "$state.derived_<k>" -> "$state.<k>" ONLY when
  # <k> is a declared derived_key AND "derived_<k>" is not itself a real key.
  # Word-boundary anchored so a longer key (derived_<k>_extra) is never mangled.
  # ====================================================================
  def fix_derived_prefix_bindings(ast) do
    case Map.get(ast, "derived_keys") do
      d when is_map(d) and map_size(d) > 0 ->
        existing =
          MapSet.new(state_key_names(ast) ++ Map.keys(d))

        renames =
          d
          |> Map.keys()
          |> Enum.reject(&MapSet.member?(existing, "derived_" <> &1))
          |> Enum.map(fn k ->
            {Regex.compile!("\\$state\\.derived_#{Regex.escape(k)}\\b"), "$state.#{k}"}
          end)

        if renames == [], do: ast, else: rewrite_strings(ast, renames)

      _ ->
        ast
    end
  end

  def fix_wikimedia_svg_images(ast) do
    rewrite_strings(ast, [
      {@wikimedia_svg,
       "https://upload.wikimedia.org/wikipedia/\\1/thumb/\\2/\\3/\\4/512px-\\4.png"}
    ])
  end
end
