defmodule Autogenesis.WaitCardTest do
  @moduledoc """
  The generation wait: the card that stands in for the event while it is being
  made, and the two questions the platform no longer stops to ask.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Intake
  alias Autogenesis.ShareCard

  describe "the card's title while the event is still building" do
    test "a named event draws its own name" do
      assert ShareCard.card_title(%{title: "Ana's 30th", prompt: "birthday for ana"}) ==
               "Ana's 30th"
    end

    test "the placeholder falls back to the person's own words" do
      for placeholder <- ["Building…", "Building...", "Building your page…"] do
        assert ShareCard.card_title(%{title: placeholder, prompt: "surprise party for ana"}) ==
                 "surprise party for ana"
      end
    end

    test "only the first line, trimmed, and never a runaway" do
      assert ShareCard.card_title(%{title: "Building…", prompt: "  bowling night \n with the team"}) ==
               "bowling night"

      long = ShareCard.card_title(%{title: "Building…", prompt: String.duplicate("long ", 40)})
      assert String.length(long) == 60
    end

    test "nothing to draw is Untitled, never a blank face" do
      assert ShareCard.card_title(%{title: nil, prompt: nil}) == "Untitled"
      assert ShareCard.card_title(%{title: "Building…", prompt: "   "}) == "Untitled"
    end
  end

  describe "the two generation pauses" do
    test "both are off" do
      refute Intake.subject_model_pause?()
      refute Intake.reframe_pause?()
    end

    test "the router is told to READ a request as an occasion instead of asking" do
      prompt = Intake.__system_prompt__(:generate)

      assert prompt =~ "THE EVENT READING"
      assert prompt =~ "world cup 2030"
      refute prompt =~ "REFRAME POLICY"
    end

    test "the reading is GENERATE only — an evolve is an edit, not a reinterpretation" do
      assert Intake.__system_prompt__(:generate) =~ "THE EVENT READING"
      refute Intake.__system_prompt__(:evolve) =~ "THE EVENT READING"
    end

    test "no instruction points at a section that is not there" do
      refute Intake.__system_prompt__(:generate) =~ "REFRAME shape below"
    end

    test "arming the reframe restores its policy AND the pointer at it" do
      Application.put_env(:autogenesis, :reframe_pause, true)
      on_exit(fn -> Application.put_env(:autogenesis, :reframe_pause, false) end)

      prompt = Intake.__system_prompt__(:generate)
      assert prompt =~ "REFRAME POLICY"
      assert prompt =~ "REFRAME shape below"
    end
  end
end
