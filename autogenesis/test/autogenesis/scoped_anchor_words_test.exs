defmodule Autogenesis.ScopedAnchorWordsTest do
  @moduledoc """
  THE ADD LANE NAMES SECTIONS BY THEIR WORDS (edit-chain test, Sep 30 2026).
  On a hoisted page a section's title is a binding ("$state._c9"); the add
  lane's list of places to put a new block handed the model that binding, so
  "add a carpool after the bring list" could not tell which section was the
  bring list. The list now carries the words the host sees.
  """
  use ExUnit.Case

  alias Autogenesis.{NodeIdentity, ScopedEdit}

  setup do
    on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)
    :ok
  end

  test "an anchor bound to a word slot is listed by its words" do
    ast =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "state" => %{"_c9" => "What are you bringing?"},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Section", "title" => "$state._c9", "children" => [%{"type" => "Text", "content" => "Pick a course."}]}]
          }
        }
      })

    me = self()

    Application.put_env(:autogenesis, :tool_call_fixture, fn _tool, _system, user ->
      send(me, {:user, user})
      {:error, :stop}
    end)

    ScopedEdit.attempt_fragment(Jason.encode!(ast), "add a carpool after the bring list")

    assert_received {:user, user}
    text = if is_binary(user), do: user, else: inspect(user)
    assert text =~ "What are you bringing?"
    refute text =~ "$state._c9"
  end
end
