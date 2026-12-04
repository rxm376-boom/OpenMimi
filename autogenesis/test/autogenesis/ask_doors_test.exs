defmodule Autogenesis.AskDoorsTest do
  @moduledoc """
  ONE VOCABULARY FOR BOTH ASK BOXES (AI-DOOR audit, Sep 29 2026). Every card
  kind the desk's Ask Mimi can offer is placed in `AskDoors`, so a card added
  to the desk is routed from Make it yours' box the day it ships – and what
  the edit intake is taught about the desk's part is rendered from that
  table, not written a second time.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AskDoors, Intake}

  test "every desk card kind has a door" do
    missing = AutogenesisWeb.BuildChannel.Editing.card_kinds() -- AskDoors.kinds()
    assert missing == [], "place these desk card kinds in AskDoors: #{inspect(missing)}"
  end

  test "the edit intake is taught every part the desk owns, from the table" do
    prompt = Intake.__system_prompt__(:evolve)
    assert prompt =~ AskDoors.desk_words()
    assert AskDoors.desk_words() =~ "co-hosts"
    assert AskDoors.desk_words() =~ "a blast to everyone"
    # The panel's own lanes are not handed to the desk.
    refute AskDoors.desk_words() =~ "artwork"
  end

  test "the doors" do
    assert AskDoors.door("artwork") == :artwork
    assert AskDoors.door("look") == :look
    assert AskDoors.door("change") == :facts
    assert AskDoors.door("cohost") == :desk
    assert AskDoors.door("nope") == nil
  end

  describe "the edit intake's new answers" do
    test "a patch, the name as a fact, artwork and the desk's part survive normalizing; junk does not" do
      {:ok, i} =
        Intake.__normalize__(
          %{
            "decision" => "proceed",
            "edit_scope" => "look",
            "edits" => [%{"nid" => "n1", "set" => %{"content" => "Hi"}}, %{"nid" => "", "set" => %{}}, "junk"],
            "edit_summary" => "Said hi",
            "fact_change" => %{"title" => "Autumn Supper"},
            "artwork" => "pumpkins",
            "elsewhere" => "invite my sister"
          },
          :evolve
        )

      assert i.edit_scope == "look"
      assert i.edits == [%{"nid" => "n1", "set" => %{"content" => "Hi"}}]
      assert i.edit_summary == "Said hi"
      assert i.fact_change == %{"title" => "Autumn Supper"}
      assert i.artwork == "pumpkins"
      assert i.elsewhere == "invite my sister"

      {:ok, w} = Intake.__normalize__(%{"decision" => "proceed", "edit_scope" => "words"}, :evolve)
      assert w.edit_scope == "words"
      assert w.edits == []
      assert w.artwork == nil
    end

    test "the edit prompt teaches the lanes, the patch and what is not the page" do
      prompt = Intake.__system_prompt__(:evolve)

      for words <- ["\"block\" — ONE existing block REBUILT in place", "block_nid", "\"look\" — the page's LOOK", "\"words\" — the page's WORDS", "THE PATCH", "NOT THE PAGE", "title       the event's NAME", "RECENT ASKS"] do
        assert prompt =~ words, "the edit prompt lost: #{words}"
      end

      # The patch rules are the splice lane's own, not a copy.
      assert prompt =~ Autogenesis.TargetedEdit.patch_rules()
    end
  end

  describe "the look lane's answer" do
    test "only sanitized theme tokens, or a saved look by name" do
      looks = [%{id: 7, name: "Garden"}]

      assert {:ok, %{"theme" => %{"accent" => "#7A3E1D"} = t}, "Autumn"} =
               Autogenesis.LookEdit.read_answer(
                 %{"decision" => "look", "theme" => %{"accent" => "#7A3E1D", "screens" => %{}, "surface" => "nonsense"}, "summary" => "Autumn"},
                 looks
               )

      refute Map.has_key?(t, "screens")
      assert {:ok, %{"look_id" => 7}, _} = Autogenesis.LookEdit.read_answer(%{"decision" => "look", "saved_look" => "garden"}, looks)
      assert :escalate = Autogenesis.LookEdit.read_answer(%{"decision" => "escalate"}, looks)
      assert :escalate = Autogenesis.LookEdit.read_answer(%{"decision" => "look", "theme" => %{}}, looks)
    end
  end
end
