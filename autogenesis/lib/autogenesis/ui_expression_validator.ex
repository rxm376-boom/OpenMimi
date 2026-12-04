defmodule Autogenesis.UiExpressionValidator do
  @moduledoc """
  Catches EXPRESSIONS smuggled into UI BINDINGS — the one hole the platform's
  declarative-tree rule leaves that renders as garbage.

  The renderer interpolates each `$path` token in a display string and leaves
  everything else LITERAL. So a JS-ish expression in a binding doesn't compute —
  it prints its own punctuation. e.g. a ListRow trailing of
    "$log.calories ? $log.calories + ' cal' : $log.amount + ' cups'"
  renders as  "200 ? 200 + ' cal' : ..."  — visible junk.

  `ExpressionValidator` only guards the ACTION / derived_key layer; UI bindings
  were unguarded. This flags the three garbage-producers so the fix-code loop can
  rewrite them (into a derived_key, a formatter pipe like `| currency`, or a
  denormalized display field):
    • ternary        ` … ? … : … `
    • string concat  `… + '…'` / `'…' + …`
    • method calls   `.toFixed(`, `.map(`, `.slice(`, …

  Deliberately narrow: plain inline interpolation ("Score: $a - $b", "$a / $b")
  is VALID and never flagged — only ternary / concat / method syntax is.
  """

  # Display props the renderer interpolates. Scanning only these avoids
  # false-positives on regex `pattern`s, option lists, action wiring, etc.
  # Every prop whose value is a STRING the renderer reads literally. The check
  # driven by this list looks only for ternaries, quote-adjacent concatenation
  # and method calls — none of which can occur in a legitimate value — so the
  # list can safely cover style/enum props too.
  #
  # It did NOT, and that was a hole with the same shape as the one @gate_props
  # had: a build shipped {"tone":"$state.over_limit ? 'danger' : 'accent'"} and
  # {"variant":"$state.over_limit ? 'danger' : 'primary'"} through every
  # validator with ZERO retries. The renderer resolves neither — _resolveTone
  # falls back to "neutral", buttonColors to "primary" — so the app renders in
  # the calm styling forever and the alarm state it was built for never shows.
  # A ternary is a ternary wherever it lands.
  @string_props ~w(content title subtitle label value meta caption text eyebrow
                   overline footer delta unit message tagline trailing
                   tone variant size icon align weight background)

  # GATES speak a CLOSED conditional vocabulary, mirrored exactly by the
  # renderer's StateResolver.tryGate/2:
  #
  #   • a truthy $path            "$state.published"
  #   • a negated path            "!$item.done"
  #   • ONE bounded comparison    "$item.stock == 0"   (== != > >= < <=)
  #   • joined by a SINGLE level of && or ||, never both mixed
  #
  # That is precisely the expressive power of the all_of / any_of derived kinds,
  # so a condition means the same thing in either vocabulary and can be moved
  # between them freely.
  #
  # Anything OUTSIDE that grammar is the platform's nastiest silent failure: the
  # renderer interpolates the $path and leaves the rest literal, so
  # "$row.status == quoted" became the non-empty string "quoted == quoted" —
  # ALWAYS TRUTHY. Nothing crashes; the gate just never gates. The renderer now
  # fails an unparseable gate SAFE (treats it as absent) and this validator
  # rejects it so it cannot ship in the first place.
  #
  # GateExpressionRepair (AstRepair) still hoists $state/$local/$context-rooted
  # comparisons into a synthesized all_of derived key BEFORE this runs — those
  # are server-computed, so actions can read the same flag. What legitimately
  # reaches here is the row-scoped case ($item / iterator paths), which no
  # top-level derived key can evaluate per-row and which the renderer grammar
  # now covers directly.
  #
  # "disabled_when"/"disabled" are gates too. Omitting them from this list is
  # exactly how a Button carrying "disabled_when": "$item.stock == 0" shipped
  # with every row's button permanently dead.
  @gate_props ~w(show visible_when hidden_when disabled_when disabled)
  @gate_operator ~r/==|!=|&&|\|\||[<>]=?/

  # One term of the closed grammar: optional "!", a $path, optionally compared
  # against a non-empty right-hand side.
  @gate_term ~r/^!?\s*\$[a-zA-Z_]\w*(?:\.\w+)*(?:\s*(?:==|!=|>=|<=|>|<)\s*\S.*)?$/
  @gate_cmp ~r/(==|!=|>=|<=|>|<)/

  # Action value slots that are RESOLVED AS PATHS, never evaluated. The same
  # garbage-expression detectors apply here as in the UI, and used not to run:
  # this validator walked only AstRoots.roots/1, so `ast["actions"]` — a sibling
  # key — was never visited by anything. That is how
  #   {"type":"update_state","target":"$local.draft","value_source":"$local.draft + ' 📍'"}
  # shipped, and the bound input then displayed its own binding.
  #
  # Only these two props, and only strings: `label`/`message`/`value` carry
  # author copy that can legitimately contain a quote next to a plus.
  # AstRepair.ActionShapeRepair has already rewritten the one unambiguous case
  # (a self-append) into append_string, so what reaches here genuinely needs
  # restructuring.
  @action_value_props ~w(value_source match_value)

  # ====================================================================
  # FABRICATED FORMATTERS — the pipe is a CLOSED menu, and inventing a
  # segment produces confident nonsense rather than a failure.
  #
  # Mirrors StateResolver.Formatters.names in the renderer. Keep in step.
  #
  # THE FAILURE. A build wrote a ListRow title of
  #   "$state.students | find:id=$item.student_id | get:name"
  # reaching for a join the pipe does not offer. The renderer's whole-string
  # branch correctly refuses it (every tail segment must be a known formatter),
  # so the string falls through to INLINE INTERPOLATION — and there the damage
  # is done silently. The inline regex's formatter class stops at "=", splitting
  # the fake call in two: "$state.students | find:id" resolves the LIST, hits the
  # unknown-formatter default, and renders `value.length` — while the leftover
  # "=" stays literal and "$item.student_id | get:name" passes the raw uuid
  # through. On screen: "1=29970cd7-a251-...". A row that looks like data.
  #
  # The same string in an ACTION is worse than cosmetic. That build also used it
  # for array_increment_field's "by", so every read logged fine, toasted
  # success, appended a row — and incremented nobody's score. The app was
  # unwinnable and nothing anywhere reported an error.
  #
  # WHY IT REACHED PRODUCTION. This validator screens ternaries, concatenation
  # and method calls; a pipe chain is none of those. ExpressionValidator guards
  # the action layer but is equally formatter-blind. The names lived ONLY in
  # Dart, so no Elixir pass could tell `| currency` from `| find:id=…`.
  @formatters ~w(currency number percent round date relative_time relative
                 truncate pluralize uppercase lowercase capitalize count
                 array_count length duration)

  # A segment written as `name:args` — the unambiguous shape of a formatter
  # CALL. `find:id=$item.book_id` and `get:title` both match; so would a typo
  # like `curency:USD`.
  @fmt_call ~r/^([a-zA-Z_][a-zA-Z0-9_]*)\s*:/
  # A whole-string single path — the head of a deliberate formatter chain.
  # Mirrors StateResolver._barePath.
  @bare_path ~r/^\$[a-zA-Z_]\w*(?:\.\w+)*$/
  # A bare formatter TOKEN: one identifier, nothing else. Rule A fires only on
  # this shape. Anything with spaces or punctuation is prose, not a mistyped
  # formatter — the renderer's own comment names
  # "$item.price | currency · $item.stock in stock" as legitimate inline text,
  # and an earlier draft of this check rejected it.
  @fmt_token ~r/^[a-zA-Z_][a-zA-Z0-9_]*$/
  # A PURE formatter call: the whole segment is name:arg[:arg] and nothing else.
  # The argument check below is restricted to this shape on purpose. In the
  # INLINE spelling — "$sh.start | date:time · $sh.hours h" — the renderer
  # formats the embedded path and prints the rest as text, so what follows the
  # argument is not an argument; reading it as one would reject fifteen correct
  # corpus bindings, which is how a check earns a reputation for being wrong.
  @pure_call ~r/^[a-zA-Z_][a-zA-Z0-9_]*(?::[A-Za-z0-9_.\-]+)+$/

  def validate(ast) when is_map(ast) do
    errors =
      ast
      |> Autogenesis.AstRoots.roots()
      |> Enum.reduce([], fn root, acc -> walk(root, acc) end)
      |> then(&walk_actions(Map.get(ast, "actions"), &1))
      |> Enum.uniq()

    case errors do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  @doc """
  The display props a binding may occupy — the exact slots this validator
  rejects a ternary in. Exposed so `TernaryMatchRepair` repairs precisely the
  set enforced here: two hand-kept copies of this list would drift, and a prop
  the repair missed would fail validation for a reason the repair exists to
  prevent.
  """
  def string_props, do: @string_props

  defp walk(%{} = node, acc) do
    acc =
      Enum.reduce(@gate_props, acc, fn key, a ->
        case Map.get(node, key) do
          v when is_binary(v) ->
            if Regex.match?(@gate_operator, v) and not gate_supported?(v) do
              [
                "UI gate \"#{key}\": \"#{v}\" is outside the gate vocabulary, so it " <>
                  "cannot be evaluated — the $path interpolates and the rest stays literal, " <>
                  "leaving a non-empty string that reads as ALWAYS TRUE. A gate accepts a " <>
                  "truthy $path (\"$state.open\"), a negated path (\"!$item.done\"), or ONE " <>
                  "comparison (\"$item.stock == 0\" — ops == != > >= < <=), joined by a " <>
                  "SINGLE level of && or || (never both mixed). Anything richer belongs in " <>
                  "derived_keys (all_of/any_of, or a computed field) which the gate then " <>
                  "reads by name; for an enum/value branch on row data use " <>
                  "{\"type\":\"Match\",\"value\":\"$row.field\",\"cases\":{...}}."
                | a
              ]
            else
              a
            end

          _ ->
            a
        end
      end)

    acc =
      Enum.reduce(@string_props, acc, fn key, a ->
        case Map.get(node, key) do
          v when is_binary(v) ->
            a =
              if garbage_expression?(v) do
                [
                  "UI binding \"#{key}\": \"#{v}\" is an expression, not a binding — the " <>
                    "tree can't compute it, so it renders as literal junk. Move the logic to " <>
                    "a derived_key (or a denormalized field), or use a formatter pipe " <>
                    "(e.g. \"$x | currency\"); a binding may only interpolate $paths + literal text."
                  | a
                ]
              else
                a
              end

            a =
              case unknown_formatter(v) do
                nil -> a
                bad -> [formatter_error("UI binding \"#{key}\"", v, bad) | a]
              end

            case bad_formatter_arg(v) do
              nil -> a
              bad -> [formatter_arg_error("UI binding \"#{key}\"", v, bad) | a]
            end

          _ ->
            a
        end
      end)

    Enum.reduce(node, acc, fn {_k, v}, a -> walk(v, a) end)
  end

  defp walk(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn item, a -> walk(item, a) end)

  defp walk(_other, acc), do: acc

  # Recurses through sequence steps / conditional branches / dispatch cases so a
  # nested step is checked too.
  defp walk_actions(%{} = actions, acc) do
    Enum.reduce(actions, acc, fn {_id, action}, a -> walk_action(action, a) end)
  end

  defp walk_actions(_other, acc), do: acc

  defp walk_action(%{} = action, acc) do
    acc =
      Enum.reduce(@action_value_props, acc, fn key, a ->
        case Map.get(action, key) do
          v when is_binary(v) ->
            if garbage_expression?(v) do
              [
                "Action \"#{key}\": \"#{v}\" is an expression. Action values are resolved as " <>
                  "$paths, never evaluated — this is stored verbatim (or as nil) instead of " <>
                  "being computed. To append text use append_string or format_string; for " <>
                  "arithmetic use compute; for a branch use a conditional or an all_of/any_of " <>
                  "derived_key. A value_source may name exactly one $path, or be a literal."
                | a
              ]
            else
              a
            end

          _ ->
            a
        end
      end)

    # EVERY string in the action tree, not just @action_value_props. The
    # increment that silently scored nothing lived in "by", and the matching
    # garbage lived in a FIELD of a value_source map (one recursion level down,
    # where the prop-name check no longer applies). A fabricated formatter is
    # wrong in any slot — and unlike the expression heuristics above, this test
    # is exact, so it is safe to apply everywhere.
    acc =
      Enum.reduce(action, acc, fn
        {key, v}, a when is_binary(v) ->
          a =
            case unknown_formatter(v) do
              nil -> a
              bad -> [formatter_error("Action \"#{key}\"", v, bad) | a]
            end

          case bad_formatter_arg(v) do
            nil -> a
            bad -> [formatter_arg_error("Action \"#{key}\"", v, bad) | a]
          end

        _kv, a ->
          a
      end)

    Enum.reduce(action, acc, fn {_k, v}, a -> walk_action(v, a) end)
  end

  defp walk_action(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn item, a -> walk_action(item, a) end)

  defp walk_action(_other, acc), do: acc

  @doc """
  The closed formatter menu — mirrors `Formatters.names` in state_resolver.dart.
  """
  def formatters, do: @formatters

  # The first fabricated formatter in `v`, or nil.
  #
  # TWO RULES, both deliberately narrow, because a false positive costs a
  # fix_code round-trip on an app that was correct:
  #
  #   A. The string is SHAPED like a formatter chain — head is a bare $path and
  #      it has pipe segments — but a segment is not a formatter. This is the
  #      renderer's own discrimination (`_barePath.hasMatch(head) &&
  #      tail.every(isKnown)`) read backwards: the author plainly meant a chain,
  #      and the renderer is about to silently reinterpret it as prose.
  #
  #   B. ANY segment written `name:args` whose name is unknown — the
  #      unmistakable shape of a formatter CALL, wherever it sits. Catches the
  #      `find:id=…` half of the failure (whose head is a bare path) AND a plain
  #      typo like `curency:USD`.
  #
  # Prose keeps working: "Home | Away" has no bare-path head and no `name:`
  # segment; a regex `pattern` like "^(a|b)$" satisfies neither; and
  # "$item.price | currency · in stock" is inline text whose only call-shaped
  # segment names a real formatter.
  defp unknown_formatter(v) when is_binary(v) do
    if String.contains?(v, "|") do
      segs = v |> String.split("|") |> Enum.map(&String.trim/1)
      [head | tail] = segs

      chain? = Regex.match?(@bare_path, head) and tail != []

      Enum.find_value(tail, fn seg ->
        name =
          case Regex.run(@fmt_call, seg) do
            [_, n] -> n
            _ -> nil
          end

        cond do
          # Rule B — a call-shaped segment naming nothing real.
          is_binary(name) and name not in @formatters ->
            seg

          # Rule A — a chain whose segment is a bare token that names no
          # formatter. Restricted to @fmt_token so prose after a legitimate
          # pipe stays legal.
          chain? and is_nil(name) and Regex.match?(@fmt_token, seg) and
              seg not in @formatters ->
            seg

          true ->
            nil
        end
      end)
    end
  end

  defp unknown_formatter(_), do: nil

  # THE ARGUMENT half of the same failure, and the quieter one. Every check in
  # the pipeline read the NAME before the colon and nothing after it, while
  # Formatters.apply/2 hands each formatter its own args and each one falls
  # back to a default it does not recognise. So "date:full" renders a medium
  # date, "duration:h" reads seconds as seconds, "percent:two" rounds to zero
  # places — the value renders, looks plausible, and is not what was asked for.
  # Nothing reports it, and nobody reading the screen can tell.
  #
  # Deliberately NARROW, same discipline as the two rules above: only a PURE
  # call segment, only formatters whose argument set is genuinely closed, and
  # only where the argument is a count that plainly is not one. An open
  # argument (a currency code, the words in a pluralize) is never judged.
  defp bad_formatter_arg(v) when is_binary(v) do
    if String.contains?(v, "|") do
      case v |> String.split("|") |> Enum.map(&String.trim/1) do
        [_head | tail] ->
          Enum.find_value(tail, fn seg ->
            with true <- Regex.match?(@pure_call, seg),
                 [name | args] <- String.split(seg, ":"),
                 reason when is_binary(reason) <- arg_problem(name, args) do
              {seg, reason}
            else
              _ -> nil
            end
          end)

        _ ->
          nil
      end
    end
  end

  defp bad_formatter_arg(_), do: nil

  defp arg_problem(name, args) do
    enums = Autogenesis.ComponentReference.formatter_enum_args()
    ints = Autogenesis.ComponentReference.formatter_int_args()
    legal = Map.get(enums, name)
    idx = Map.get(ints, name)

    cond do
      # An unknown NAME is rule B's finding, not this one — one error per fault.
      name not in @formatters ->
        nil

      is_list(legal) and args != [] and hd(args) not in legal ->
        "#{name} takes #{Enum.join(legal, " / ")}"

      name == "pluralize" and length(args) != 2 ->
        "pluralize takes BOTH halves — pluralize:singular:plural — or every count prints the singular"

      is_integer(idx) and length(args) >= idx and not integer_string?(Enum.at(args, idx - 1)) ->
        "#{name}'s argument #{idx} must be a whole number (decimal places for " <>
          "number/percent/round/currency, a character count for truncate)"

      true ->
        nil
    end
  end

  defp integer_string?(s) when is_binary(s), do: match?({_, ""}, Integer.parse(s))
  defp integer_string?(_), do: false

  defp formatter_arg_error(where, value, {seg, reason}) do
    "#{where}: \"#{value}\" pipes through \"#{seg}\", and that argument is not one the " <>
      "formatter knows — #{reason}. An unknown ARGUMENT does not fail: the formatter falls " <>
      "back to its default, so the value renders and looks right while saying something " <>
      "else. The argument menu is as closed as the name menu."
  end

  defp formatter_error(where, value, bad) do
    "#{where}: \"#{value}\" pipes through \"#{bad}\", which is not a formatter. " <>
      "The pipe is a CLOSED display menu — #{Enum.join(@formatters, ", ")} — and nothing " <>
      "else. It formats ONE already-resolved value; it cannot search, join, or read a " <>
      "field off another list, so an invented segment does not fail loudly: the renderer " <>
      "falls back to inline interpolation and prints confident nonsense (a list piped " <>
      "through an unknown name renders as its LENGTH, so \"$state.books | find:id=$item.book_id\" " <>
      "shows \"7\"), and in an action it resolves to nothing at all — an increment that " <>
      "silently adds zero forever. " <>
      "TO SHOW A NAME FOR AN ID, denormalize it onto the row with a derived key and bind " <>
      "the new field: {\"from\":\"array_lookup_field\",\"source\":\"logs\"," <>
      "\"lookup_source\":\"students\",\"lookup_key\":\"id\",\"source_key\":\"student_id\"," <>
      "\"field\":\"name\",\"as\":\"student_name\"} — then the row reads \"$item.student_name\". " <>
      "For a value an ACTION needs, stamp it at write time (put it in the value_source) or " <>
      "read it from the payload; do not look it up in a binding."
  end

  # Mirrors StateResolver.tryGate/2 in the renderer — keep the two in step. A
  # gate the renderer can evaluate is legal here; anything else is rejected.
  defp gate_supported?(v) do
    expr = String.trim(v)
    has_and = String.contains?(expr, "&&")
    has_or = String.contains?(expr, "||")

    cond do
      expr == "" ->
        false

      # Mixed && and || has no unambiguous reading without parentheses, and
      # parentheses are not in the vocabulary. AstRepair.Synonyms gate_spec/1 refuses it
      # for the same reason.
      has_and and has_or ->
        false

      has_and or has_or ->
        parts =
          expr
          |> String.split(if(has_and, do: "&&", else: "||"))
          |> Enum.map(&String.trim/1)

        parts != [] and Enum.all?(parts, &gate_term?/1)

      true ->
        gate_term?(expr)
    end
  end

  defp gate_term?(t) do
    t = String.trim(t)

    Regex.match?(@gate_term, t) and
      not String.contains?(t, "&&") and
      not String.contains?(t, "||") and
      # "!$a == b" has no unambiguous reading; the renderer refuses it too.
      not (String.starts_with?(t, "!") and Regex.match?(@gate_cmp, t))
  end

  # Only the syntaxes that render as visible garbage; plain interpolation passes.
  defp garbage_expression?(s) do
    ternary?(s) or concat?(s) or method_call?(s)
  end

  defp ternary?(s),
    do: String.contains?(s, "$") and String.contains?(s, " ? ") and String.contains?(s, " : ")

  defp concat?(s), do: Regex.match?(~r/\+\s*['"]|['"]\s*\+/, s)

  defp method_call?(s), do: Regex.match?(~r/\.\w+\(/, s)
end
