defmodule Autogenesis.GuestsTest do
  @moduledoc """
  GUESTS §1 — the people a guest brings, BY NAME.

  Until now a plus-one was a number and only a number: `plus_ones` on the
  RSVP row, counted into the headcount and rendered everywhere as "Priya +2".
  That is the right answer for a picnic and the wrong one for a seated
  dinner, a door list or a site with a waiver, where the host has to know who
  is actually in the room.

  ONE declaration answers it three ways — `guest_names` off | optional |
  required — and the interesting half is what holds the SEATS. In `off` and
  `optional` the COUNT does, because somebody who knows they are bringing two
  but not yet who must still be able to answer. In `required` the names are
  the party. `Guests.seats/3` is the one place that rule lives, so the write
  path, the mirror and the desk cannot disagree about it.

  These pin the pure half. The write path itself is DB-backed and covered by
  the channel tests.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference
  alias Autogenesis.Guests
  alias Autogenesis.StateBindingValidator

  defp rsvp_ast(extra \\ %{}) do
    %{
      "state" => %{"headcount" => 0, "attending" => []},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            Map.merge(
              %{"type" => "Rsvp", "title" => "Coming?", "headcount_target" => "headcount"},
              extra
            ),
            %{
              "type" => "List",
              "data_source" => "$state.attending",
              "empty" => "Nobody yet.",
              "template" => %{"type" => "ListRow", "title" => "$item.name"}
            }
          ]
        }
      },
      "actions" => %{}
    }
  end

  defp row(key, status, plus, names),
    do: %{member_key: key, status: status, plus_ones: plus, guests: names}

  describe "the declaration" do
    test "an event that never said anything is unchanged" do
      assert Guests.mode(rsvp_ast()) == "off"
      refute Guests.asked?(Guests.mode(rsvp_ast()))
    end

    test "the three spellings, and the tolerant reading of true" do
      assert Guests.mode(rsvp_ast(%{"guest_names" => "optional"})) == "optional"
      assert Guests.mode(rsvp_ast(%{"guest_names" => "required"})) == "required"
      assert Guests.mode(rsvp_ast(%{"guest_names" => true})) == "optional"
      assert Guests.mode(rsvp_ast(%{"guest_names" => "true"})) == "optional"
    end

    test "anything unknown is off, never a half-on state" do
      for v <- ["yes", "sometimes", "1", false, nil, 3] do
        assert Guests.mode(rsvp_ast(%{"guest_names" => v})) == "off"
      end
    end
  end

  describe "normalize" do
    test "takes what the client sends, in either shape" do
      assert Guests.normalize(["Ana", "Sam"], 5) == [%{"name" => "Ana"}, %{"name" => "Sam"}]
      assert Guests.normalize([%{"name" => "Ana"}], 5) == [%{"name" => "Ana"}]
    end

    test "drops blanks rather than keeping placeholders" do
      # An empty name is somebody the host has not been told about, and the
      # GAP is the fact worth having — Guests.missing/1 reads it.
      assert Guests.normalize(["Ana", "", "   "], 5) == [%{"name" => "Ana"}]
    end

    test "two guests really can both be called Sam" do
      assert length(Guests.normalize(["Sam", "Sam"], 5)) == 2
    end

    test "caps the count and the length, and refuses junk" do
      assert length(Guests.normalize(~w(a b c d), 2)) == 2
      assert Guests.normalize(["Ana"], 0) == []
      assert String.length(hd(Guests.normalize([String.duplicate("x", 200)], 3))["name"]) == 60
      assert Guests.normalize([123, %{"nope" => 1}, "Ana"], 5) == [%{"name" => "Ana"}]
      assert Guests.normalize("Ana", 5) == []
    end
  end

  describe "seats — the one place the required rule lives" do
    test "required: the names ARE the party" do
      assert Guests.seats("required", 9, [%{"name" => "A"}, %{"name" => "B"}]) == 2
      assert Guests.seats("required", 3, []) == 0
    end

    test "optional and off: the count holds the seats, because a name may not be known yet" do
      assert Guests.seats("optional", 3, [%{"name" => "A"}]) == 3
      assert Guests.seats("off", 2, []) == 2
    end
  end

  describe "the host's reads" do
    setup do
      rows = [
        row("42", "going", 2, ["Ana"]),
        row("77", "going", 0, []),
        row("tok", "maybe", 1, ["Bo"])
      ]

      {:ok, rows: rows, names: %{"42" => "Priya", "77" => "Jo", "tok" => "Sam"}}
    end

    test "people names only those bringing somebody", %{rows: rows, names: names} do
      people = Guests.people(rows, names)
      assert Enum.map(people, & &1.name) == ["Priya", "Sam"]
      assert Enum.map(people, & &1.missing) == [1, 0]
    end

    test "owing is the gap alone", %{rows: rows, names: names} do
      assert Enum.map(Guests.owing(rows, names), & &1.name) == ["Priya"]
    end

    test "the summary is arithmetic, with no name in it", %{rows: rows} do
      s = Guests.summary(rows, "required")
      assert %{expected: 3, named: 2, owing: 1, parties: 2, complete?: false} = s
    end

    test "the line, and the silence that keeps an empty row off the desk", %{rows: rows} do
      assert Guests.line(Guests.summary(rows, "required")) ==
               "2 guests named · 1 still to name"

      assert Guests.line(Guests.summary([], "optional")) == nil
      assert Guests.line(Guests.summary([row("1", "going", 1, ["A"])], "optional")) == "1 guest named"
    end
  end

  describe "the roster the page reads" do
    test "going only, members first, and a brought guest carries NO key" do
      rows = [row("42", "going", 1, ["Ana"]), row("tok", "maybe", 1, ["Bo"])]

      assert Guests.roster(rows, %{"42" => "Priya", "tok" => "Sam"}) == [
               %{"name" => "Priya", "key" => "42", "with" => ""},
               %{"name" => "Ana", "key" => "", "with" => "Priya"}
             ]
    end

    test "the empty key is the point — a typed name is never given an identity" do
      # The same refusal Claims.person/3 and Commitments make. Minting a
      # synthetic member key here is what would make a plus-one blastable,
      # nudgeable and seatable, and wrong the first time two guests are Sam.
      [_member, brought] = Guests.roster([row("42", "going", 1, ["Ana"])], %{"42" => "Priya"})
      assert brought["key"] == ""
    end
  end

  describe "the prop is offered, and the doctrine teaches it" do
    test "Rsvp declares guest_names and guests_target" do
      {_name, _kind, _required, optional} =
        ComponentReference.components() |> Enum.find(fn c -> elem(c, 0) == "Rsvp" end)

      assert "guest_names" in optional
      assert "guests_target" in optional
    end

    test "the vocabulary is a closed enum the builder is shown" do
      assert ComponentReference.prop_enums()["Rsvp"]["guest_names"] == ~w(off optional required)
    end

    test "the doctrine reaches the assembled catalog" do
      catalog = Autogenesis.AI.__prompt_catalog__(:generate)

      assert String.contains?(catalog, "guest_names")
      assert String.contains?(catalog, "guests_target")
      # The rule that keeps the roster mirror honest — a shared-state key has
      # no viewer for the guest-list gate to answer against.
      assert String.contains?(catalog, "ONLY WHILE THE GUEST LIST IS OPEN")
    end
  end

  describe "guests_target is platform-written, so gating on it is not a dead gate" do
    test "a key only the platform fills is not reported dead" do
      ast = rsvp_ast(%{"guest_names" => "required", "guests_target" => "attending"})

      errors =
        case StateBindingValidator.validate(ast) do
          {:error, list} -> list
          _ -> []
        end

      dead = Enum.filter(errors, &String.contains?(&1, "attending"))
      assert dead == [], "guests_target was flagged: #{inspect(dead)}"
    end

    test "and an ordinary unwritten key still is — the carve-out is narrow" do
      ast =
        rsvp_ast(%{"guests_target" => "attending"})
        |> put_in(["state", "invented"], "")
        |> update_in(["screens", "home", "children"], fn kids ->
          kids ++ [%{"type" => "Text", "content" => "x", "visible_when" => "$state.invented"}]
        end)

      errors =
        case StateBindingValidator.validate(ast) do
          {:error, list} -> list
          _ -> []
        end

      assert Enum.any?(errors, &String.contains?(&1, "invented")),
             "the carve-out is letting every unwritten key through"
    end
  end
end
