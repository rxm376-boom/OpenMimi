defmodule Autogenesis.Notifications.Trigger do
  @moduledoc """
  Trigger clause evaluation engine. Replaces the old Abacus-based string
  expression model.

  ## Clause shape

  Each clause is a map:

      %{
        "op" => "eq" | "neq" | "lt" | "lte" | "gt" | "gte" | "in" | "contains" | "changed" | "has",
        "left" => "$state.X.Y.Z" | literal,
        "right" => literal | list (for `in`)
      }

  ## Rule shape

      %{
        "trigger_clauses" => [clause, clause, ...],
        "trigger_combinator" => "and" | "or"
      }

  ## Special: $changed semantics

  A rule that should fire "on any change" uses a single clause:

      %{"op" => "changed", "left" => "$state.<target>", "right" => nil}

  The evaluator compares the value's content hash to the rule's last-known
  hash and fires when they differ.

  ## Path resolution

  String values starting with "$" are treated as paths to resolve against
  the current state map. Other values are treated as literals.

      "$state.live_activity.latest_event.username" → resolves
      "sarah"                                       → literal string
      42                                            → literal number
      true                                          → literal bool

  Numeric and boolean literals are never strings; they go through as-is.
  """

  # `has` (EVENT-ALERTS-PLAN §3.2): the LEFT side is a list and contains the
  # right, case-insensitive and trimmed — "when Sam answers" is
  # `answered_names has "Sam"`. The mirror image of `in`.
  @valid_ops ~w(eq neq lt lte gt gte in contains changed has)

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  EVENT-ALERTS-PLAN §3.1 — fire once per CROSSING. The one decision both
  evaluation lanes make (the sweeper's poll and push, and RuleEvaluator), so
  they cannot come to disagree about when an alert fires.

  `matched?` is `fires?/5` for this evaluation; `last_matched?` is the rule's
  stored `last_matched`. Returns `{fire?, last_matched_to_store}`.

  A comparison rule fires when its clauses go from not matching to matching,
  and never while they stay matched — "tell me when 20 are going" is one push,
  not one every poll for as long as 20 are going. It re-arms when they stop
  matching. A `changed` rule is already an edge (a new hash), so it keeps
  firing on every change.
  """
  def crossing(clauses, matched?, last_matched?) do
    matched? = matched? == true

    if Enum.any?(List.wrap(clauses), &match?(%{"op" => "changed"}, &1)) do
      {matched?, matched?}
    else
      {matched? and last_matched? != true, matched?}
    end
  end

  @doc """
  The `last_matched` to store after a rule FIRED. A baseline rule ("drops 10%
  from now") re-anchors on fire (`Notifications.rebaseline_after_fire/2`) to a
  new threshold the current value does not meet, so it is stored as not
  matching — armed for the next full move. Everything else keeps `matched`.
  """
  def matched_after_fire(rule, matched) do
    case Map.get(rule, :baseline) do
      %{"pct" => pct} when is_number(pct) -> false
      _ -> matched == true
    end
  end

  @doc """
  Evaluate a rule against a state map. Returns true if the rule's
  combined clauses are satisfied.

  state is a flat map keyed by target (same shape RuleEvaluator builds).
  current_hash + previous_hash drive the "changed" operator.
  """
  def fires?(clauses, combinator, state, current_hash \\ nil, previous_hash \\ nil)

  def fires?([], _combinator, _state, _curr, _prev), do: false

  def fires?(clauses, combinator, state, current_hash, previous_hash) when is_list(clauses) do
    results = Enum.map(clauses, &eval_clause(&1, state, current_hash, previous_hash))

    case combinator do
      "or" -> Enum.any?(results)
      _ -> Enum.all?(results)
    end
  end

  def fires?(_clauses, _combinator, _state, _curr, _prev), do: false

  @doc """
  Validate a list of clauses for structural correctness. Used by the
  notifications module before saving a rule. Returns :ok or {:error, reason}.
  """
  def validate_clauses(clauses) when is_list(clauses) do
    clauses
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {clause, idx}, _acc ->
      case validate_clause(clause) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, "Clause #{idx}: #{reason}"}}
      end
    end)
  end

  def validate_clauses(_), do: {:error, "Trigger clauses must be a list."}

  defp validate_clause(%{"op" => op}) when op not in @valid_ops do
    {:error, "Unknown operator '#{op}'. Allowed: #{Enum.join(@valid_ops, ", ")}"}
  end

  defp validate_clause(%{"op" => "changed"}), do: :ok

  defp validate_clause(%{"op" => "in", "left" => left, "right" => right})
       when is_binary(left) and is_list(right),
       do: :ok

  defp validate_clause(%{"op" => "in"}),
    do: {:error, "'in' requires a list for right operand."}

  defp validate_clause(%{"op" => "has", "left" => left, "right" => right})
       when is_binary(left) and is_binary(right) and right != "",
       do: :ok

  defp validate_clause(%{"op" => "has"}),
    do: {:error, "'has' requires a text right operand."}

  defp validate_clause(%{"op" => _op, "left" => left, "right" => _right}) when is_binary(left),
    do: :ok

  defp validate_clause(%{"op" => _op, "left" => _left}),
    do: {:error, "Left operand must be a string path."}

  defp validate_clause(_),
    do: {:error, "Clause must have 'op', 'left', and (for non-changed ops) 'right'."}

  @doc """
  Validate that any action_id references in the clauses exist in the
  build's AST. Returns :ok or {:error, friendly_msg}.

  Looks for clauses where left ends in ".action_id" — those reference
  AST action IDs that should exist.
  """
  def validate_action_ids(clauses, build) do
    references =
      clauses
      |> Enum.flat_map(&extract_action_id_refs/1)
      |> Enum.uniq()

    if references == [] do
      :ok
    else
      case Jason.decode(build.raw_code || "{}") do
        {:ok, ast} ->
          valid =
            Map.get(ast, "actions", %{}) |> Map.keys() |> Enum.map(&to_string/1) |> MapSet.new()

          invalid = Enum.reject(references, &MapSet.member?(valid, &1))

          if invalid == [] do
            :ok
          else
            valid_list = valid |> MapSet.to_list() |> Enum.sort() |> Enum.join(", ")

            {:error,
             "I tried to filter on action(s) #{Enum.join(invalid, ", ")} but this app doesn't have those. Available actions: #{valid_list}. Try rephrasing using something this app actually does."}
          end

        _ ->
          :ok
      end
    end
  end

  defp extract_action_id_refs(%{"left" => left, "right" => right}) do
    if is_binary(left) and String.ends_with?(left, ".action_id") do
      case right do
        s when is_binary(s) -> [s]
        l when is_list(l) -> Enum.filter(l, &is_binary/1)
        _ -> []
      end
    else
      []
    end
  end

  defp extract_action_id_refs(_), do: []

  # ====================================================================
  # CLAUSE EVALUATION
  # ====================================================================

  defp eval_clause(%{"op" => "changed"}, _state, current_hash, previous_hash) do
    current_hash != previous_hash and not is_nil(current_hash)
  end

  defp eval_clause(%{"op" => op, "left" => left, "right" => right}, state, _curr, _prev) do
    left_val = resolve_operand(left, state)
    right_val = resolve_operand(right, state)
    apply_op(op, left_val, right_val)
  end

  defp eval_clause(_, _state, _curr, _prev), do: false

  # ---- Operand resolution ----
  defp resolve_operand("$" <> _ = path, state), do: resolve_path(path, state)
  defp resolve_operand(literal, _state), do: literal

  defp resolve_path(path, state) do
    # Strip the leading $ and split. Paths look like "$state.X.Y.Z".
    # The first segment after $ is a namespace (state/local/context).
    # We only support state for triggers.
    parts = String.trim_leading(path, "$") |> String.split(".")

    case parts do
      ["state" | rest] -> deep_get(state, rest)
      _ -> nil
    end
  end

  @doc """
    Render an alert message from a template using event data.

    Template uses ${field} placeholders. For user_activity, placeholders are
    resolved against the latest_event submap; for other topics, against the
    top-level data.

    Missing fields render as their original placeholder text so authoring
    errors are visible.
    """
    def render_message(template, _value, _topic) when is_nil(template) or template == "" do
    "Alert fired"
    end

    def render_message(template, value, topic) when is_binary(template) do
    Regex.replace(~r/\$\{([a-zA-Z_][\w\.]*)\}/, template, fn full, path ->
        case resolve_template_path(path, value, topic) do
        nil -> full
        v -> to_string(v)
        end
    end)
    end

    defp resolve_template_path(path, value, "user_activity") do
    parts = String.split(path, ".")
    latest = Map.get(value || %{}, "latest_event") || %{}
    template_deep_get(latest, parts)
    end

    defp resolve_template_path(path, value, _topic) do
    parts = String.split(path, ".")
    template_deep_get(value || %{}, parts)
    end

    defp template_deep_get(data, []), do: data
    defp template_deep_get(data, [key | rest]) when is_map(data) do
    case Map.get(data, key) do
        nil -> nil
        next -> template_deep_get(next, rest)
    end
    end
    defp template_deep_get(_data, _keys), do: nil

  defp deep_get(data, []), do: data

  defp deep_get(data, [key | rest]) when is_map(data) do
    case Map.get(data, key) do
      nil -> nil
      next -> deep_get(next, rest)
    end
  end

  defp deep_get(_data, _keys), do: nil

  # ---- Operator dispatch ----
  defp apply_op("eq", a, b), do: equal_loose?(a, b)
  defp apply_op("neq", a, b), do: not equal_loose?(a, b)
  defp apply_op("lt", a, b), do: numeric_compare(a, b, &</2)
  defp apply_op("lte", a, b), do: numeric_compare(a, b, &<=/2)
  defp apply_op("gt", a, b), do: numeric_compare(a, b, &>/2)
  defp apply_op("gte", a, b), do: numeric_compare(a, b, &>=/2)

  defp apply_op("in", a, list) when is_list(list), do: Enum.any?(list, &equal_loose?(a, &1))
  defp apply_op("in", _a, _b), do: false

  # Case-insensitive: the model writes lowercase keywords ("rain") while
  # providers emit Title-case values ("Rain", "Rain showers"), so a
  # case-sensitive match would look correct yet silently never fire.
  defp apply_op("contains", a, b) when is_binary(a) and is_binary(b),
    do: String.contains?(String.downcase(a), String.downcase(b))

  defp apply_op("contains", _, _), do: false

  defp apply_op("has", list, want) when is_list(list) and is_binary(want) do
    want = want |> String.trim() |> String.downcase()
    Enum.any?(list, &(is_binary(&1) and String.downcase(String.trim(&1)) == want))
  end

  defp apply_op("has", _, _), do: false

  defp apply_op(_, _, _), do: false

  # Loose equality: string "5" == number 5 if both coerce to the same number.
  # Otherwise string == string, etc.
  defp equal_loose?(a, b) when a == b, do: true

  # Two strings compare case-insensitively (same reasoning as `contains`):
  # "Rain" should equal "rain". Backs eq / neq / in on text values.
  defp equal_loose?(a, b) when is_binary(a) and is_binary(b),
    do: String.downcase(a) == String.downcase(b)

  defp equal_loose?(a, b) when is_binary(a) and is_number(b) do
    case Float.parse(a) do
      {n, ""} -> n == b * 1.0
      _ -> false
    end
  end

  defp equal_loose?(a, b) when is_number(a) and is_binary(b), do: equal_loose?(b, a)
  defp equal_loose?(_, _), do: false

  defp numeric_compare(a, b, fun) do
    a_num = to_number(a)
    b_num = to_number(b)

    if is_nil(a_num) or is_nil(b_num) do
      false
    else
      fun.(a_num, b_num)
    end
  end

  defp to_number(n) when is_number(n), do: n

  defp to_number(s) when is_binary(s) do
    case Float.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_number(_), do: nil
end
