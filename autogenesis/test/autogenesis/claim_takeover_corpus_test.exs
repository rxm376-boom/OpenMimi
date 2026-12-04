defmodule Autogenesis.ClaimTakeoverCorpusTest do
  @moduledoc """
  CRUD-PLAN §2a.2 — A GUEST MAY NOT TAKE A CLAIM BY CALLING THE ACTION.

  `tutor-schedule grab_slot` wrote the caller into a slot addressed by its id
  alone, so a guest who sent a booked slot's id took it from whoever held it —
  the Book button being hidden on a booked slot is presentation, not a guard.
  The doctrine's claim is a compare-and-set: a compound `match` that includes
  the "still free" half, which the per-build single writer makes atomic.

  Pinned over the corpus AS IT RUNS (after `Templates.materialize_ast/1`, so
  the gates VisitorGateRepair adds count): no action a guest can fire writes
  `$context.caller_id` into a row addressed by one client-supplied value.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, Templates}

  @writes ~w(array_update collection_update)

  defp guest_open?(%{"open_to" => "everyone"}), do: true
  defp guest_open?(_), do: false

  defp steps(%{"type" => "sequence", "steps" => s}) when is_list(s), do: Enum.flat_map(s, &steps/1)

  defp steps(%{"type" => "conditional"} = a),
    do: Enum.flat_map(List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]), &steps/1)

  defp steps(%{} = a), do: [a]
  defp steps(_), do: []

  defp takeover?(%{"type" => t} = step) when t in @writes do
    writes_caller? =
      step
      |> Map.get("update_payload", %{})
      |> then(fn u -> is_map(u) and Enum.any?(u, fn {_k, v} -> v == "$context.caller_id" end) end)

    single_address? = not is_map(step["match"])
    writes_caller? and single_address?
  end

  defp takeover?(_), do: false

  defp offenders(ast) do
    for {name, action} <- Map.get(ast, "actions") || %{},
        is_map(action),
        guest_open?(action),
        Enum.any?(steps(action), &takeover?/1),
        do: name
  end

  test "no template lets a guest take a claim by id" do
    found =
      for t <- Templates.corpus(),
          names = offenders(Templates.materialize_ast(t["ast"])),
          names != [],
          do: {t["slug"], names}

    assert found == [], "claim takeovers: #{inspect(found)}"
  end

  test "negative control: the old grab_slot shape is caught, the new one is not" do
    old = %{
      "actions" => %{
        "grab" => %{
          "type" => "sequence",
          "open_to" => "everyone",
          "steps" => [
            %{
              "type" => "array_update",
              "target" => "slots",
              "match_key" => "id",
              "match_value" => "$action_payload.id",
              "update_payload" => %{"available" => false, "customer_token" => "$context.caller_id"}
            }
          ]
        }
      }
    }

    assert offenders(old) == ["grab"]

    new =
      update_in(old, ["actions", "grab", "steps"], fn [s] ->
        [s |> Map.drop(["match_key", "match_value"]) |> Map.put("match", %{"id" => "$action_payload.id", "available" => true})]
      end)

    assert offenders(new) == []
  end

  test "the compare-and-set form refuses a slot that is already taken" do
    step =
      Templates.get_by_slug("tutor-schedule")["ast"]["actions"]["grab_slot"]["steps"]
      |> hd()

    slots = [%{"id" => "s1", "available" => false, "customer_token" => "first"}]

    {state, _} =
      ActionExecutor.execute(Map.put(step, "payload", %{"id" => "s1"}), %{"slots" => slots}, %{
        "caller_id" => "second"
      })

    assert hd(state["slots"])["customer_token"] == "first"

    free = [%{"id" => "s1", "available" => true}]

    {state, _} =
      ActionExecutor.execute(Map.put(step, "payload", %{"id" => "s1"}), %{"slots" => free}, %{
        "caller_id" => "second"
      })

    assert hd(state["slots"])["customer_token"] == "second"
  end
end
