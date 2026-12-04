defmodule Autogenesis.BuildNoteTest do
  @moduledoc """
  THE NOTE (owner, Sep 30 2026): the builder's 1–3 lines to the host, on a new
  event and after an edit. The cleaner holds it to house style and three lines;
  a new event's note is kept until the host puts it away or asks something.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, AI, Builds, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  describe "clean_note/1" do
    test "a list keeps at most three trimmed lines, en dashes only" do
      assert AI.clean_note(["  Set it up — pace groups first. ", "", "Seeded dates", "Texts – not yet", "a fourth"]) ==
               ["Set it up – pace groups first.", "Seeded dates", "Texts – not yet"]
    end

    test "a string splits on lines and drops list bullets" do
      assert AI.clean_note("- Built the bring list\n- Swap the dates") == ["Built the bring list", "Swap the dates"]
    end

    test "anything else is no note" do
      assert AI.clean_note(nil) == []
      assert AI.clean_note(%{"text" => "x"}) == []
      assert AI.clean_note([1, nil]) == []
    end

    test "a runaway line is cut at a word, never mid-word, and says so" do
      [line] = AI.clean_note([String.duplicate("word ", 60)])
      assert String.length(line) <= 200
      assert String.ends_with?(line, "word…")
    end

    test "a line within the cap is left whole" do
      line = String.duplicate("a", 200)
      assert AI.clean_note([line]) == [line]
    end
  end

  describe "a new event's note" do
    setup do
      {:ok, owner} = Accounts.register_user(%{email: "note-#{System.unique_integer([:positive])}-#{System.os_time(:microsecond)}@example.com"})
      {:ok, build} = Sandbox.create_build(%{prompt: "Dinner", raw_code: nil, owner_id: owner.id, title: "Dinner"})
      %{build: build}
    end

    test "is kept until cleared", %{build: build} do
      assert Builds.build_note(build.id) == nil
      Builds.put_build_note(build.id, ["Built it.", "Texts – not yet."])
      assert Builds.build_note(build.id) == %{"lines" => ["Built it.", "Texts – not yet."]}
      Builds.clear_build_note(build.id)
      assert Builds.build_note(build.id) == nil
    end

    test "carries the desk's part, in the host's words", %{build: build} do
      Builds.put_build_note(build.id, ["Built it.", "Removing a guest is one for the desk."], "remove Theo's sister from the guest list")
      assert %{"desk" => "remove Theo's sister from the guest list"} = Builds.build_note(build.id)
    end

    test "an empty note stores nothing", %{build: build} do
      Builds.put_build_note(build.id, [])
      assert Builds.build_note(build.id) == nil
    end
  end
end
