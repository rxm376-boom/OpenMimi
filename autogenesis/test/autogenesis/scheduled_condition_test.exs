defmodule Autogenesis.ScheduledConditionTest do
  @moduledoc """
  A SCHEDULED ACTION'S "only_if" IS A CONDITION.

  `ExpressionValidator.validate_ast/1` walked actions, derived_keys and triggers
  — and not `scheduled_actions`. momentum-habits shipped
  `"$state.reminder_enabled && $state.logged_today_count == 0"` in that slot: the
  "&" this tokenizer refuses in every other condition, in the one nothing looked
  at. It never fired. The server's equality fast path (which exists because the
  arithmetic engine cannot compare strings) matches the whole substituted string,
  so "true && 0 == 0" compares "true && 0" against "0" and answers FALSE on every
  run. A guard that can never fire is as quiet as one that always does.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ExpressionValidator, Templates}

  defp with_only_if(expr) do
    %{
      "state" => %{"on" => true, "count" => 0},
      "actions" => %{"ping" => %{"type" => "notify", "to" => "$owner", "message" => "hi"}},
      "scheduled_actions" => [
        %{"id" => "daily", "action_id" => "ping", "every_minutes" => 1440, "only_if" => expr}
      ]
    }
  end

  test "an only_if carrying && is refused, naming the schedule" do
    assert {:error, errors} =
             ExpressionValidator.validate_ast(with_only_if("$state.on && $state.count == 0"))

    assert Enum.any?(errors, fn {id, msg} ->
             id == "daily" and msg =~ "only_if" and msg =~ "unexpected character: &"
           end),
           "the && in a scheduled only_if was not reported: #{inspect(errors)}"
  end

  test "an ordinary only_if still passes" do
    assert :ok = ExpressionValidator.validate_ast(with_only_if("$state.count == 0"))
    assert :ok = ExpressionValidator.validate_ast(with_only_if("$state.count < $state.target"))
  end

  test "a blank or absent only_if is not an expression and is left alone" do
    assert :ok = ExpressionValidator.validate_ast(with_only_if(""))

    bare = %{
      "actions" => %{"ping" => %{"type" => "notify", "to" => "$owner", "message" => "hi"}},
      "scheduled_actions" => [%{"id" => "daily", "action_id" => "ping", "every_minutes" => 1440}]
    }

    assert :ok = ExpressionValidator.validate_ast(bare)
  end

  test "every scheduled only_if in the corpus passes the grammar it is held to" do
    # THE GREEN HALF, and the reason this test exists: the corpus had exactly one
    # offender in 129 expression sites, and nothing was looking at its slot.
    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          sched <- List.wrap(ast["scheduled_actions"]),
          is_map(sched),
          expr = sched["only_if"],
          is_binary(expr),
          expr != "",
          # A GENERATOR, NOT AN ASSIGNMENT: `{:error, r} = validate(expr)` inside a
          # comprehension raises MatchError the moment an expression is valid,
          # which is every row in a green corpus. `<-` over a one-element list
          # filters instead, which is what this needs.
          {:error, reason} <- [ExpressionValidator.validate(expr)],
          do: "#{slug}: #{sched["id"]} — #{reason} (#{expr})"

    assert bad == [], Enum.join(bad, "\n")
  end
end
