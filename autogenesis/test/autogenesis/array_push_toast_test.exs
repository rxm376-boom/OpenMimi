defmodule Autogenesis.ArrayPushToastTest do
  @moduledoc """
  AN array_push SAYS ITS TOAST (Oct 1 2026).

  `toast` was honoured on array_add and collection_insert and silently dropped
  on array_push, where twenty-three exemplar actions declare one – every
  shell's "add" among them. The contract fixtures found it: the potluck's
  "Course added" never reached the app.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  defp push(extra) do
    Map.merge(
      %{
        "type" => "array_push",
        "target" => "courses",
        "value_source" => %{"id" => "$generate_id", "label" => "$local.new_course"},
        "clear_bind" => "$local.new_course"
      },
      extra
    )
  end

  defp toasts({_state, effects}), do: for({:toast, msg, _} <- effects, do: msg)

  test "the toast it declares comes back as an effect" do
    result = ActionExecutor.execute(push(%{"toast" => "Course added"}), %{"courses" => [], "$local" => %{"new_course" => "Desserts"}})
    assert toasts(result) == ["Course added"]
    assert [%{"label" => _}] = elem(result, 0)["courses"]
  end

  test "no toast declared, no toast" do
    assert toasts(ActionExecutor.execute(push(%{}), %{"courses" => []})) == []
  end

  test "a refused push (the slot is taken) says the refusal, not the toast" do
    state = %{"courses" => [%{"id" => "a", "label" => "Desserts"}]}
    action = push(%{"toast" => "Course added", "unique_by" => "label", "value_source" => %{"id" => "b", "label" => "Desserts"}})
    refute "Course added" in toasts(ActionExecutor.execute(action, state))
  end
end
