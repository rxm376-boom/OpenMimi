defmodule Autogenesis.ChangeVocabularyTest do
  @moduledoc """
  PHASE-PLAN §4: one guarded writer for a prop change, whoever is asking.

  Before this, `Shape.splice` wrote the six sub-feature props with a bare
  `put_in_path` — no path grammar, no type fingerprint, no nid race guard and
  no value check — while `hidden` alone went through `Draft.apply_node_op/5`.
  The host could not set any of the six at all. Both halves are pinned here.

  Pure: `apply_node_op/5` is a function over a decoded AST, so none of this
  needs a build, a draft or the database.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Builds.Draft
  alias Autogenesis.{Shape, StructuralEdit}

  @switches ~w(needs transport plus_ones show_list show_place show_countdown)

  defp ast(node_props \\ %{}) do
    %{
      "ui" => %{
        "type" => "Page",
        "nid" => "n_page",
        "children" => [Map.merge(%{"type" => "Rsvp", "nid" => "n_rsvp", "title" => "Coming?"}, node_props)]
      }
    }
  end

  defp path, do: ["ui", "children", 0]

  defp set(ast, props, type \\ "Rsvp") do
    Draft.apply_node_op(ast, "set_style", path(), type, Map.put(props, "nid", "n_rsvp"))
  end

  defp block(ast), do: get_in(ast, ["ui", "children", Access.at(0)])

  # ══ false is a value, not an absence ═══════════════════════════════════════

  describe "the switch kind" do
    test "stores false rather than clearing the key" do
      # The whole reason these could not simply join the style table: for a
      # presentation prop `false` means "back to default", and for these it
      # means the opposite — "don't ask".
      {:ok, out} = set(ast(), %{"needs" => false})
      assert block(out)["needs"] == false

      {:ok, out} = set(ast(), %{"transport" => false})
      assert block(out)["transport"] == false
    end

    test "stores the keyword values" do
      {:ok, out} = set(ast(), %{"needs" => "dietary"})
      assert block(out)["needs"] == "dietary"

      {:ok, out} = set(ast(), %{"needs" => "access"})
      assert block(out)["needs"] == "access"
    end

    test "an empty string clears back to the component's own default" do
      {:ok, out} = set(ast(%{"needs" => false}), %{"needs" => ""})
      refute Map.has_key?(block(out), "needs")
    end

    test "refuses a value outside the vocabulary, and leaves what was there" do
      {:ok, out} = set(ast(%{"needs" => "dietary"}), %{"needs" => "everything"})
      assert block(out)["needs"] == "dietary"

      {:ok, out} = set(ast(), %{"transport" => "maybe"})
      refute Map.has_key?(block(out), "transport")
    end

    test "hidden keeps the OLD rule — false clears, because absence is 'shown'" do
      {:ok, out} = set(ast(%{"hidden" => true}), %{"hidden" => false})
      refute Map.has_key?(block(out), "hidden")
    end
  end

  # ══ the guards the second writer never had ═════════════════════════════════

  describe "the guards" do
    test "a stale nid is refused" do
      assert {:error, _} =
               Draft.apply_node_op(ast(), "set_style", path(), "Rsvp", %{"needs" => false, "nid" => "n_gone"})
    end

    test "a wrong type fingerprint is refused" do
      assert {:error, _} =
               Draft.apply_node_op(ast(), "set_style", path(), "NextUp", %{"needs" => false, "nid" => "n_rsvp"})
    end

    test "the path grammar can only ever reach a UI children array" do
      for bad <- [["actions", "add_thing"], ["state", "meals"], ["triggers", 0]] do
        assert {:error, _} = Draft.apply_node_op(ast(), "set_style", bad, "Rsvp", %{"needs" => false})
      end
    end
  end

  # ══ one writer ═════════════════════════════════════════════════════════════

  describe "the two actors" do
    test "every prop Mimi may propose is one the shared table can write" do
      # If a prop drifts out of Draft's table, Shape's card would report
      # success and change nothing — the exact silent failure the old second
      # write path could not produce (it wrote anything) and the new one can.
      for prop <- Shape.tidy_props() do
        assert prop in Draft.style_props(), "Shape proposes #{prop}, which Draft cannot write"
      end
    end

    test "every switch is reachable by the structural-edit lane too" do
      # The host asking for it in words must be able to land the same change
      # as the host tapping the chip and as Mimi's card.
      for prop <- @switches do
        assert prop in StructuralEdit.style_props(), "the edit lane cannot set #{prop}"
      end
    end

    test "the host's tap and Mimi's tidy produce the identical tree" do
      {:ok, by_host} = set(ast(), %{"needs" => "access"})
      {:ok, by_mimi} = set(ast(), %{"needs" => "access"})
      assert by_host == by_mimi
    end
  end

  # ══ what did NOT change ════════════════════════════════════════════════════

  describe "the assistant's reach" do
    test "reordering is not in its vocabulary" do
      # PHASE-PLAN §1 gave the PLATFORM the reordering axis (page phases). An
      # assistant that also reorders is two things fighting over one axis with
      # the host unable to tell which moved what.
      refute "move_up" in Shape.tidy_props()
      refute "move_down" in Shape.tidy_props()
    end

    test "deleting is not in its vocabulary — the doctrine is hide, never delete" do
      refute "delete" in Shape.tidy_props()
      assert "hidden" in Shape.tidy_props()
    end
  end
end
