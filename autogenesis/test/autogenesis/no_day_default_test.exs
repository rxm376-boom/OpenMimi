defmodule Autogenesis.NoDayDefaultTest do
  @moduledoc """
  A SENTENCE THAT NAMES NO DAY (owner, Sep 26 2026). The create sheet no
  longer asks when, so "birthday dinner for Sam" arrives with no day at all.
  It used to become "the group picks the day" – a vote on the page and an
  occasion read as a group decision – because that was intake's default.
  Now: one day, date to come; a repeat with no rhythm is the host's to set;
  and a vote only when the sentence asks for one.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AI, Intake, SetupFacts}

  describe "what intake is taught" do
    setup do: %{prompt: Intake.__system_prompt__(:generate)}

    test "no day named is one day, date to come – not a vote", %{prompt: p} do
      assert p =~ "THE DEFAULT when the request names no day and no rhythm"
      assert p =~ "request that simply names no day is NOT tbd"
      refute p =~ "THE DEFAULT when nothing points"
    end

    test "a vote only when the sentence asks for one", %{prompt: p} do
      assert p =~ "ONLY when the request SAYS the date is still to be settled"
    end

    test "a club, a league, a class read as a repeat", %{prompt: p} do
      assert p =~ "a club, a league"
    end
  end

  describe "who sets a day that is not fixed" do
    test "a repeat with no rhythm named is the host's to set" do
      assert AI.intake_day_by(%{lifecycle: "recurring", lifecycle_param: nil}, nil) == "host"
      assert AI.intake_day_by(%{lifecycle: "recurring", lifecycle_param: "fortnightly-ish"}, nil) == "host"
    end

    test "what the sentence said wins" do
      assert AI.intake_day_by(%{lifecycle: "recurring", lifecycle_param: nil, day_by: "guests"}, nil) == "guests"
      assert AI.intake_day_by(%{lifecycle: "tbd", day_by: "guests"}, nil) == "guests"
    end

    test "nothing to say otherwise" do
      assert AI.intake_day_by(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"}, nil) == nil
      assert AI.intake_day_by(%{lifecycle: "dated", lifecycle_param: nil}, nil) == nil
      assert AI.intake_day_by(%{lifecycle: "tbd"}, nil) == nil
      assert AI.intake_day_by(nil, nil) == nil
      # A declared time shape is the host's own answer.
      assert AI.intake_day_by(%{lifecycle: "recurring", lifecycle_param: nil}, {"recurring", nil}) == nil
    end
  end

  describe "what Make it yours says about it" do
    test "a day the host will announce is not called a vote" do
      announced = %{lifecycle: "tbd", lifecycle_param: "recurring", day_by: "host", title: "Game night"}
      voted = %{announced | day_by: "guests"}

      assert %{"label" => "Date to be announced"} = Enum.find(SetupFacts.facts(announced), &(&1["key"] == "when"))
      assert %{"label" => "The group picks the day"} = Enum.find(SetupFacts.facts(voted), &(&1["key"] == "when"))
    end

    test "the name comes first, is never chased, and waits while the page is made" do
      named = SetupFacts.facts(%{lifecycle: "dated", lifecycle_param: nil, title: "Sam's birthday"})
      assert [%{"key" => "name", "label" => "Sam's birthday", "optional" => true} | _] = named
      refute "name" in SetupFacts.missing(%{lifecycle: "dated", title: "Sam's birthday"})

      refute Enum.any?(SetupFacts.facts(%{lifecycle: nil, title: "Building…"}), &(&1["key"] == "name"))
    end
  end
end
