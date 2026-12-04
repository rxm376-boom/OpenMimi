defmodule Autogenesis.FrontDoorOccasionTest do
  @moduledoc """
  CREATE-PLAN §16 — a new event starts from the gallery occasion intake matched,
  when intake is sure; otherwise from its archetype's shell, as before.

  Owner, Sep 21 2026: "intake can take this one and just use the template as
  the base if it decides it's like over a 90% match."

  Driven through the public decision (`AI.front_door_shell/2`) and the intake
  normalizer, with no model anywhere.
  """
  use ExUnit.Case

  alias Autogenesis.{AI, Intake, Templates}

  setup do
    door = Application.get_env(:autogenesis, :shell_front_door, true)
    occ = Application.get_env(:autogenesis, :occasion_front_door, true)
    bar = Application.get_env(:autogenesis, :occasion_match_threshold, 0.9)
    Application.put_env(:autogenesis, :shell_front_door, true)
    Application.delete_env(:autogenesis, :occasion_front_door)
    Application.delete_env(:autogenesis, :occasion_match_threshold)
    Process.delete(:gen_archetype)

    on_exit(fn ->
      Application.put_env(:autogenesis, :shell_front_door, door)
      Application.put_env(:autogenesis, :occasion_front_door, occ)
      Application.put_env(:autogenesis, :occasion_match_threshold, bar)
    end)

    :ok
  end

  defp intake(slug, confidence, archetype \\ "gathering"),
    do: %{archetype: archetype, clone_slug: slug, clone_confidence: confidence}

  describe "which page a new event starts from" do
    test "a sure match starts from the occasion" do
      doc = AI.front_door_shell(intake("potluck", 0.95), [])
      assert doc["slug"] == "potluck"
    end

    test "exactly the bar counts as sure" do
      assert AI.front_door_shell(intake("potluck", 0.9), [])["slug"] == "potluck"
    end

    test "below the bar, or no confidence at all, starts from the shell" do
      shell = Templates.shell_slug("gathering")
      assert AI.front_door_shell(intake("potluck", 0.89), [])["slug"] == shell
      assert AI.front_door_shell(intake("potluck", nil), [])["slug"] == shell
      assert AI.front_door_shell(intake(nil, 0.99), [])["slug"] == shell
      assert AI.front_door_shell(intake("", 0.99), [])["slug"] == shell
    end

    test "an occasion of another shape never overrides the build's archetype" do
      # run-club is a series; this build settled on gathering.
      assert Templates.get_by_slug("run-club")["category"] == "series"
      doc = AI.front_door_shell(intake("run-club", 0.99, "gathering"), [])
      assert doc["slug"] == Templates.shell_slug("gathering")
    end

    test "a slug that is not a routable occasion is refused" do
      shell = Templates.shell_slug("gathering")
      assert AI.front_door_shell(intake("no-such-occasion", 0.99), [])["slug"] == shell
      # A shell is server-owned: never reachable as an "occasion".
      assert AI.front_door_shell(intake("shell-gathering", 0.99), [])["slug"] == shell
    end

    test "the bar is configurable" do
      Application.put_env(:autogenesis, :occasion_match_threshold, 0.5)
      assert AI.front_door_shell(intake("potluck", 0.6), [])["slug"] == "potluck"
    end

    test "the kill switch puts every new event back on its shell" do
      Application.put_env(:autogenesis, :occasion_front_door, false)
      assert AI.front_door_shell(intake("potluck", 0.99), [])["slug"] ==
               Templates.shell_slug("gathering")
    end

    test "an audience surface still generates, occasion or not" do
      assert AI.front_door_shell(intake("potluck", 0.99), audience: "external") == nil
    end
  end

  describe "intake's confidence" do
    defp norm(extra) do
      {:ok, out} =
        Intake.__normalize__(
          Map.merge(%{"decision" => "build", "title" => "Friendsgiving", "icon" => "🦃"}, extra)
        )

      out
    end

    test "is read as a 0..1 score beside its slug" do
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => 0.93}).clone_confidence == 0.93
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => 1}).clone_confidence == 1.0
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => "0.91"}).clone_confidence == 0.91
      # A percentage is read as one.
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => 95}).clone_confidence == 0.95
    end

    test "unreadable, out of range, or without a slug is nil" do
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => "very"}).clone_confidence == nil
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => -0.2}).clone_confidence == nil
      assert norm(%{"clone_slug" => "potluck", "clone_confidence" => 250}).clone_confidence == nil
      assert norm(%{"clone_slug" => "potluck"}).clone_confidence == nil
      assert norm(%{"clone_slug" => "", "clone_confidence" => 0.99}).clone_confidence == nil
    end
  end

  describe "the occasion's own words are rewritten" do
    test "its name and pitch are offered to the words pass" do
      # `AI.copy_doc/1` gives an occasion without `copy_slots` the two keys the
      # corpus carries its voice in; this is the premise it relies on.
      doc = Templates.get_by_slug("potluck")
      ast = Templates.materialize_ast(doc["ast"])

      ids =
        ast
        |> Autogenesis.CopyPass.slots(Map.put(doc, "copy_slots", ~w(event_name pitch)))
        |> Enum.map(&elem(&1, 0))

      assert "event_name" in ids
      assert "pitch" in ids
    end
  end
end
