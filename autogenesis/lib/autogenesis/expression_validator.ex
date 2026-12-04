defmodule Autogenesis.ExpressionValidator do
  @moduledoc """
  Validates that expressions emitted by the LLM (in compute and conditional
  actions) belong to a strictly declarative subset:

    - Numeric literals (integers and decimals)
    - Path references like $state.foo.bar or $action_payload
    - Binary operators: + - * / % == != < <= > >=
    - Parentheses for grouping
    - String literals (only on the right-hand side of == or !=)

  Anything else is rejected: method calls (.reduce, .filter, .length),
  ternaries, arrow functions, identifiers, array indexing, object literals.

  This is the principle-enforcement layer: anything the LLM emits is either
  recognizable and executable, or rejected loudly so the fix-code loop can
  try again.
  """

  @doc """
  Validate an expression string. Returns :ok or {:error, reason}.
  """
  def validate(expression) when is_binary(expression) do
    tokens = tokenize(expression)

    case tokens do
      {:error, reason} -> {:error, reason}
      list when is_list(list) -> validate_token_sequence(list)
    end
  end

  def validate(_), do: {:error, "expression must be a string"}

  @doc """
  Walks an entire AST and validates every compute.expression and
  conditional.condition string. Returns :ok or {:error, [reasons]}.
  """
  def validate_ast(ast) when is_map(ast) do
    actions = Map.get(ast, "actions", %{})
    errors = collect_errors(actions, [])
    # Also validate compute expressions declared in derived_keys (e.g. a ratio
    # like "$state.a / $state.b * 100") — they run through the same engine and
    # must obey the same strictly-declarative grammar.
    errors = collect_derived_errors(Map.get(ast, "derived_keys", %{}), errors)
    # Triggers: validate each "when" condition and recurse into the inline "do".
    errors = collect_trigger_errors(Map.get(ast, "triggers", []), errors)
    # A SCHEDULED ACTION'S "only_if" IS A CONDITION and was never validated, which
    # is how momentum-habits shipped "$state.reminder_enabled &&
    # $state.logged_today_count == 0": the "&" this tokenizer refuses everywhere
    # else, in the one condition-shaped slot nothing walked. It read FALSE on every
    # run (the server's equality fast path matched the whole string and compared
    # "true && 0" against "0"), so the daily reminder could not fire at all — a
    # guard that never fires is as quiet as one that always does.
    errors = collect_schedule_errors(Map.get(ast, "scheduled_actions", []), errors)

    case errors do
      [] -> :ok
      _ -> {:error, errors}
    end
  end

  defp collect_schedule_errors(schedules, errors) when is_list(schedules) do
    Enum.reduce(schedules, errors, fn sched, acc ->
      case sched do
        %{"only_if" => expr} when is_binary(expr) and expr != "" ->
          case validate(expr) do
            :ok ->
              acc

            {:error, reason} ->
              id = Map.get(sched, "id") || Map.get(sched, "action_id") || "scheduled_action"

              [
                {id, "scheduled 'only_if' invalid: #{reason} (got: #{expr})"}
                | acc
              ]
          end

        _ ->
          acc
      end
    end)
  end

  defp collect_schedule_errors(_, errors), do: errors

  defp collect_trigger_errors(triggers, errors) when is_list(triggers) do
    Enum.reduce(triggers, errors, fn trig, acc ->
      acc = check_trigger_when(trig, acc)
      do_steps = if is_map(trig), do: List.wrap(Map.get(trig, "do") || []), else: []
      Enum.reduce(do_steps, acc, fn step, a -> check_action("trigger.do", step, a) end)
    end)
  end

  defp collect_trigger_errors(_, errors), do: errors

  defp check_trigger_when(%{"when" => expr}, acc) when is_binary(expr) do
    case validate(expr) do
      :ok -> acc
      {:error, reason} -> [{"trigger", "trigger 'when' invalid: #{reason} (got: #{expr})"} | acc]
    end
  end

  defp check_trigger_when(_trig, acc), do: acc

  def validate_ast(_), do: :ok

  defp collect_derived_errors(derived, errors) when is_map(derived) do
    Enum.reduce(derived, errors, fn
      {key, %{"from" => "compute", "expression" => expr}}, acc ->
        case validate(expr) do
          :ok -> acc
          {:error, reason} -> [{key, "derived compute expression invalid: #{reason} (got: #{expr})"} | acc]
        end

      {key, %{"from" => combinator, "conditions" => conds}}, acc
      when combinator in ["all_of", "any_of", "none_of"] and is_list(conds) ->
        Enum.reduce(conds, acc, fn
          c, a when is_binary(c) ->
            case validate(c) do
              :ok -> a
              {:error, reason} -> [{key, "derived #{combinator} condition invalid: #{reason} (got: #{c})"} | a]
            end

          _, a ->
            [{key, "derived #{combinator} conditions must be expression strings"} | a]
        end)

      _, acc ->
        acc
    end)
  end

  defp collect_derived_errors(_, errors), do: errors

  # ====================================================================
  # AST WALKING
  # ====================================================================

  defp collect_errors(actions, errors) when is_map(actions) do
    Enum.reduce(actions, errors, fn {action_id, action}, acc ->
      check_action(action_id, action, acc)
    end)
  end

  defp collect_errors(_, errors), do: errors

  defp check_action(action_id, %{"type" => "compute", "expression" => expr}, errors) do
    case validate(expr) do
      :ok -> errors
      {:error, reason} -> [{action_id, "compute expression invalid: #{reason} (got: #{expr})"} | errors]
    end
  end

  defp check_action(action_id, %{"type" => "conditional", "condition" => cond_expr} = action, errors) do
    errors =
      case validate(cond_expr) do
        :ok -> errors
        {:error, reason} -> [{action_id, "conditional condition invalid: #{reason} (got: #{cond_expr})"} | errors]
      end

    # Semantic guard: comparing a path to an empty-string literal silently
    # misfires, because empty/nil values resolve to "0" before the condition is
    # evaluated (so `$x == ""` is never true). Steer to the working patterns:
    # gate submit buttons with "disabled_when_empty", or test presence with
    # `$x != 0` / emptiness with `$x == 0`.
    errors =
      if is_binary(cond_expr) and Regex.match?(~r/(==|!=)\s*""|""\s*(==|!=)/, cond_expr) do
        [{action_id,
          "condition compares to an empty string (#{cond_expr}); this never matches because empty values resolve to 0. " <>
            "Use \"disabled_when_empty\" on the button for form validation, or test \"$path != 0\" (present) / \"$path == 0\" (empty)."}
         | errors]
      else
        errors
      end

    # Recurse into branches — they're action lists.
    on_true = Map.get(action, "on_true") || []
    on_false = Map.get(action, "on_false") || []

    errors =
      Enum.reduce(on_true, errors, fn step, acc ->
        check_action("#{action_id}.on_true", step, acc)
      end)

    Enum.reduce(on_false, errors, fn step, acc ->
      check_action("#{action_id}.on_false", step, acc)
    end)
  end

  defp check_action(action_id, %{"type" => "sequence", "steps" => steps}, errors) do
    Enum.reduce(steps || [], errors, fn step, acc ->
      check_action("#{action_id}.sequence", step, acc)
    end)
  end

  # A monitor's on_fire actions run server-side when it fires — validate them.
  defp check_action(action_id, %{"type" => "subscribe_notification", "on_fire" => on_fire}, errors)
       when is_list(on_fire) do
    Enum.reduce(on_fire, errors, fn step, acc ->
      check_action("#{action_id}.on_fire", step, acc)
    end)
  end

  defp check_action(_, _, errors), do: errors

  # ====================================================================
  # TOKENIZER — character-by-character scan
  # ====================================================================

  defp tokenize(expression), do: tokenize(expression, [])

  defp tokenize("", acc), do: Enum.reverse(acc)

  defp tokenize(<<c::utf8, rest::binary>>, acc) when c in [?\s, ?\t, ?\n] do
    tokenize(rest, acc)
  end

  defp tokenize("(" <> rest, acc), do: tokenize(rest, [{:lparen} | acc])
  defp tokenize(")" <> rest, acc), do: tokenize(rest, [{:rparen} | acc])

  defp tokenize("==" <> rest, acc), do: tokenize(rest, [{:op, "=="} | acc])
  defp tokenize("!=" <> rest, acc), do: tokenize(rest, [{:op, "!="} | acc])
  defp tokenize("<=" <> rest, acc), do: tokenize(rest, [{:op, "<="} | acc])
  defp tokenize(">=" <> rest, acc), do: tokenize(rest, [{:op, ">="} | acc])
  defp tokenize("<" <> rest, acc), do: tokenize(rest, [{:op, "<"} | acc])
  defp tokenize(">" <> rest, acc), do: tokenize(rest, [{:op, ">"} | acc])

  defp tokenize("+" <> rest, acc), do: tokenize(rest, [{:op, "+"} | acc])
  defp tokenize("-" <> rest, acc), do: tokenize(rest, [{:op, "-"} | acc])
  defp tokenize("*" <> rest, acc), do: tokenize(rest, [{:op, "*"} | acc])
  defp tokenize("/" <> rest, acc), do: tokenize(rest, [{:op, "/"} | acc])
  defp tokenize("%" <> rest, acc), do: tokenize(rest, [{:op, "%"} | acc])

  defp tokenize("$" <> rest, acc) do
    case read_path(rest) do
      {:ok, path, remaining} -> tokenize(remaining, [{:path, path} | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  # BOTH quote styles. The client tokenizer that actually evaluates these —
  # build_channel_service.dart `_tokenize`, `if (c == '"' || c == "'")` — takes
  # either, and so does the gate grammar (StateResolver: `"quoted" | 'quoted'`).
  # `from: "compute"` sits in @client_only_derivations, so that tokenizer is the
  # ONLY evaluator: the server never touches the expression.
  #
  # Accepting double quotes alone made a working, client-evaluated,
  # gate-grammar-consistent expression a build-time error. Inside JSON the
  # single-quoted spelling is also the readable one — "$state.x.status ==
  # 'open'" against escaping every quote — so it is what a model naturally
  # reaches for, and five derived keys across two shipped exemplars use it.
  defp tokenize("\"" <> rest, acc) do
    case read_string(rest, [], ?") do
      {:ok, str, remaining} -> tokenize(remaining, [{:str, str} | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  defp tokenize("'" <> rest, acc) do
    case read_string(rest, [], ?') do
      {:ok, str, remaining} -> tokenize(remaining, [{:str, str} | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  defp tokenize(<<c::utf8, _rest::binary>> = input, acc) when c in ?0..?9 do
    case read_number(input, []) do
      {:ok, num, remaining} -> tokenize(remaining, [{:num, num} | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  defp tokenize(<<c::utf8, _rest::binary>>, _acc) do
    {:error, "unexpected character: #{<<c::utf8>>}"}
  end

  # Read a path like "state.foo.bar" or "action_payload"
  defp read_path(input), do: read_path(input, [])

  defp read_path(<<c::utf8, rest::binary>>, acc)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_ or c == ?. do
    read_path(rest, [<<c::utf8>> | acc])
  end

  defp read_path(rest, acc) do
    path = acc |> Enum.reverse() |> Enum.join()

    if path == "" do
      {:error, "expected path after $"}
    else
      {:ok, path, rest}
    end
  end

  # Read a quoted string. Backslash escapes are passed through literally —
  # the LLM's prompt only quotes plain values like "0", "active", etc.
  # `q` is the opening quote byte, so a literal terminates only on its OWN
  # delimiter — 'it"s fine' and "it's fine" both read as one string, matching
  # the client tokenizer's `expr.indexOf(c, i + 1)`.
  defp read_string(<<c::utf8, rest::binary>>, acc, q) when c == q do
    {:ok, acc |> Enum.reverse() |> Enum.join(), rest}
  end

  defp read_string(<<"\\", c::utf8, rest::binary>>, acc, q) do
    read_string(rest, [<<c::utf8>> | acc], q)
  end

  defp read_string(<<c::utf8, rest::binary>>, acc, q) do
    read_string(rest, [<<c::utf8>> | acc], q)
  end

  defp read_string("", _acc, _q), do: {:error, "unterminated string literal"}

  # Read a number — integer or decimal, no scientific notation.
  defp read_number(<<c::utf8, rest::binary>>, acc) when c in ?0..?9 do
    read_number(rest, [<<c::utf8>> | acc])
  end

  defp read_number(<<".", rest::binary>>, acc) do
    read_number_decimal(rest, ["." | acc])
  end

  defp read_number(rest, acc) do
    {:ok, acc |> Enum.reverse() |> Enum.join(), rest}
  end

  defp read_number_decimal(<<c::utf8, rest::binary>>, acc) when c in ?0..?9 do
    read_number_decimal(rest, [<<c::utf8>> | acc])
  end

  defp read_number_decimal(rest, acc) do
    {:ok, acc |> Enum.reverse() |> Enum.join(), rest}
  end

  # ====================================================================
  # TOKEN-SEQUENCE VALIDATION
  # Once we know all tokens are individually valid, check they form a
  # plausible expression: operands and operators alternating, parens
  # balanced.
  # ====================================================================

  defp validate_token_sequence([]), do: {:error, "expression is empty"}

  defp validate_token_sequence(tokens) do
    with :ok <- check_balanced_parens(tokens, 0),
         :ok <- check_alternation(tokens, :expect_operand) do
      :ok
    end
  end

  defp check_balanced_parens([], 0), do: :ok
  defp check_balanced_parens([], n) when n > 0, do: {:error, "unbalanced parentheses (#{n} unclosed)"}
  defp check_balanced_parens([{:lparen} | rest], depth), do: check_balanced_parens(rest, depth + 1)
  defp check_balanced_parens([{:rparen} | _], 0), do: {:error, "unbalanced parentheses (extra closing)"}
  defp check_balanced_parens([{:rparen} | rest], depth), do: check_balanced_parens(rest, depth - 1)
  defp check_balanced_parens([_ | rest], depth), do: check_balanced_parens(rest, depth)

  defp check_alternation([], :expect_operator), do: :ok
  defp check_alternation([], :expect_operand), do: {:error, "expression ends with an operator"}

  defp check_alternation([{:lparen} | rest], :expect_operand), do: check_alternation(rest, :expect_operand)
  defp check_alternation([{:lparen} | _], :expect_operator), do: {:error, "operator expected, got '('"}

  defp check_alternation([{:rparen} | rest], :expect_operator), do: check_alternation(rest, :expect_operator)
  defp check_alternation([{:rparen} | _], :expect_operand), do: {:error, "operand expected, got ')'"}

  defp check_alternation([{:op, op} | rest], :expect_operator), do: check_alternation(rest, :expect_operand) |> tag(op)
  defp check_alternation([{:op, op} | _], :expect_operand), do: {:error, "operand expected, got operator '#{op}'"}

  defp check_alternation([{kind, _} | rest], :expect_operand) when kind in [:num, :path, :str],
    do: check_alternation(rest, :expect_operator)

  defp check_alternation([{kind, _} | _], :expect_operator) when kind in [:num, :path, :str],
    do: {:error, "operator expected, got #{kind}"}

  # Pass-through for tagging errors with context (used to annotate which
  # operator caused a problem if needed).
  defp tag(:ok, _op), do: :ok
  defp tag(err, _op), do: err
end