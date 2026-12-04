defmodule Autogenesis.ReservedKeyValidator do
  @moduledoc """
  The "$state.<target>_pending" / "$state.<target>_error" flags that ride every
  llm_prompt / ai_extract action are RUNTIME-OWNED: the executor raises the
  pending flag when the call starts, and the channel writes (or clears) the
  error flag when the result lands. The doctrine tells the model to BIND them
  ("show":"$state.<t>_pending", the one-line failure Alert) and explicitly
  never to declare or write them — but nothing enforced it.

  Found via build 133 (the "2048" build): the model declared
  `move_result_error` BOTH as a state seed AND as a client-only `compute`
  derived key returning 0. Derived keys overlay `$state` in the client's
  merged view, so the runtime's real error value was permanently shadowed by
  0 — the failure Alert could never show — while every existing validator
  passed: the root existed (StateBindingValidator exempts the reserved
  suffixes from its must-be-written check, which is exactly what made the
  collision invisible), the binding was well-formed, and `compute` is a real
  derivation kind.

  Three checks, all positive-evidence: a key ending _pending/_error that does
  NOT belong to an AI action's target ("payment_error" as app vocabulary) is
  never flagged.

    1. a `state` seed for a reserved flag — the runtime owns the key, and a
       seed defeats "absent = never ran"
    2. a `derived_keys` entry named like a reserved flag — the shadowing bug;
       this is the fatal one
    3. an action step writing (or clearing) a reserved flag — fighting the
       runtime for ownership

  `repair/1` (wired into AstRepair, AFTER state_binding_repair so a seeded
  key from any earlier pass is also caught) silently drops cases 1 and 2:
  deleting a declaration the runtime owns has exactly one correct answer, and
  any UI bound to the key keeps working because the runtime still writes it.
  Case 3 stays validator-only — rewriting what an action MEANT to do needs
  fix_code, not mechanics.
  """

  # The two action types whose targets grow runtime-owned flags. The executor
  # raises "#{target}_pending" for exactly these (action_executor.ex, the
  # llm_prompt and ai_extract clauses); the channel's apply_llm_result owns
  # "#{target}_error". Keep in step with those sites.
  @ai_action_types ~w(llm_prompt ai_extract)
  @reserved_suffixes ~w(_pending _error)

  # ---- validate ------------------------------------------------------

  def validate(%{} = ast) do
    reserved = reserved_keys(ast)

    if MapSet.size(reserved) == 0 do
      :ok
    else
      errors =
        declared_errors(ast, "state", reserved, fn key, base ->
          "state seeds \"#{key}\" — \"<target>_pending\"/\"<target>_error\" are " <>
            "runtime-owned flags for the AI action targeting \"#{base}\"; remove " <>
            "the seed (the UI may BIND \"$state.#{key}\", never declare it)"
        end) ++
          declared_errors(ast, "derived_keys", reserved, fn key, base ->
            "derived_keys declares \"#{key}\", which SHADOWS the runtime-owned " <>
              "flag for AI target \"#{base}\" — the real value can never display; " <>
              "remove the derived key and bind \"$state.#{key}\" directly"
          end) ++
          action_write_errors(ast, reserved)

      if errors == [], do: :ok, else: {:error, errors}
    end
  end

  def validate(_), do: :ok

  # ---- repair (cases 1 + 2 only; see moduledoc) ----------------------

  def repair(%{} = ast) do
    reserved = reserved_keys(ast)

    if MapSet.size(reserved) == 0 do
      ast
    else
      ast
      |> drop_reserved("state", reserved)
      |> drop_reserved("derived_keys", reserved)
    end
  end

  def repair(ast), do: ast

  defp drop_reserved(ast, section, reserved) do
    case Map.get(ast, section) do
      %{} = m -> Map.put(ast, section, Map.drop(m, MapSet.to_list(reserved)))
      _ -> ast
    end
  end

  # ---- reserved-key discovery ----------------------------------------

  # Every "#{target}_pending" / "#{target}_error" for every llm_prompt /
  # ai_extract anywhere in the actions map — including ones nested inside
  # sequence steps, conditional branches, and dispatch cases, which is why
  # this walks values recursively instead of pattern-matching top levels.
  defp reserved_keys(ast) do
    ast
    |> Map.get("actions", %{})
    |> collect_ai_targets([])
    |> Enum.flat_map(fn base -> Enum.map(@reserved_suffixes, &(base <> &1)) end)
    |> MapSet.new()
  end

  defp collect_ai_targets(%{} = node, acc) do
    acc =
      if Map.get(node, "type") in @ai_action_types do
        case strip_ns(Map.get(node, "target")) do
          base when is_binary(base) and base != "" -> [base | acc]
          _ -> acc
        end
      else
        acc
      end

    Enum.reduce(Map.values(node), acc, &collect_ai_targets/2)
  end

  defp collect_ai_targets(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_ai_targets/2)

  defp collect_ai_targets(_other, acc), do: acc

  # ---- case 3: action writes -----------------------------------------

  defp action_write_errors(ast, reserved) do
    ast
    |> Map.get("actions", %{})
    |> Enum.flat_map(fn {action_id, action} ->
      action
      |> collect_write_targets([])
      |> Enum.filter(&(&1 in reserved))
      |> Enum.uniq()
      |> Enum.map(fn key ->
        "action \"#{action_id}\" writes \"#{key}\" — a runtime-owned AI flag; " <>
          "the platform sets and clears it, so this write either lies about a " <>
          "run in flight or clobbers a real failure. Drop the step (bind " <>
          "\"$state.#{key}\" in the UI instead)"
      end)
    end)
  end

  # "target" and "clear_bind" are the two spellings a step writes state
  # through. An AI action's OWN "target" is the base key (not reserved), so
  # no self-exclusion is needed — an llm_prompt whose target is literally
  # "x_error" is aiming at another action's flag and should be flagged.
  defp collect_write_targets(%{} = node, acc) do
    acc =
      ["target", "clear_bind"]
      |> Enum.reduce(acc, fn field, a ->
        case strip_ns(Map.get(node, field)) do
          key when is_binary(key) and key != "" -> [key | a]
          _ -> a
        end
      end)

    Enum.reduce(Map.values(node), acc, &collect_write_targets/2)
  end

  defp collect_write_targets(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_write_targets/2)

  defp collect_write_targets(_other, acc), do: acc

  defp strip_ns("$state." <> rest), do: rest
  defp strip_ns("$local." <> rest), do: rest
  defp strip_ns(v) when is_binary(v), do: v
  defp strip_ns(_), do: nil

  # ---- declared-key check --------------------------------------------

  defp declared_errors(ast, section, reserved, message_fun) do
    case Map.get(ast, section) do
      %{} = m ->
        m
        |> Map.keys()
        |> Enum.filter(&(&1 in reserved))
        |> Enum.sort()
        |> Enum.map(fn key -> message_fun.(key, base_of(key)) end)

      _ ->
        []
    end
  end

  defp base_of(key) do
    Enum.reduce(@reserved_suffixes, key, fn suffix, k ->
      String.replace_suffix(k, suffix, "")
    end)
  end
end
