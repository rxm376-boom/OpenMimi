defmodule Autogenesis.SlotLockTest do
  @moduledoc """
  THE SECOND BRIDGE FROM A PAGE TO THE LIFECYCLE FIELD.

  DatePoll's lock-in answers "which date shall we meet on" and upgrades the
  event to `dated`. AvailabilityGrid asks the other scheduling question —
  "which repeating slot works for all of us" — and until Sep 2026 it could only
  ever COMPUTE the answer: a band-practice exemplar showed four of four on a
  Wednesday and its own copy had to ask a human to go and set the cadence
  somewhere else. `slot_lock` closes that, in the same shape as the first
  bridge: host-gated, one tap, the platform writes the lifecycle and the AST
  only declares WHERE the decision lands.

  These pin the halves that are pure. The handler itself is DB-backed and
  covered by the channel tests.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Cadence
  alias Autogenesis.ComponentReference
  alias Autogenesis.StateBindingValidator

  defp grid_ast do
    %{
      "state" => %{"marks" => [], "practice_night" => ""},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "AvailabilityGrid",
              "data_source" => "$state.marks",
              "days" => ["Mon", "Tue", "Wed"],
              "mark_action" => "mark_night",
              "unmark_action" => "unmark_night",
              "slot_target" => "practice_night"
            },
            %{
              "type" => "Text",
              "content" => "Settled: $state.practice_night",
              "visible_when" => "$state.practice_night"
            }
          ]
        }
      },
      "actions" => %{
        "mark_night" => %{
          "type" => "array_upsert",
          "target" => "marks",
          "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
          "value_source" => %{
            "slot" => "$action_payload.slot",
            "member" => "$context.caller_id"
          }
        },
        "unmark_night" => %{
          "type" => "array_remove",
          "target" => "marks",
          "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"}
        }
      }
    }
  end

  defp weekday(slot) do
    day =
      slot |> String.split("|", parts: 2) |> List.first() |> to_string()
      |> String.trim() |> String.downcase()

    Enum.find(Cadence.dows(), &String.starts_with?(day, &1))
  end

  describe "the prop is offered, and the doctrine teaches it" do
    test "AvailabilityGrid declares slot_target" do
      {_name, _kind, _required, optional} =
        ComponentReference.components()
        |> Enum.find(fn c -> elem(c, 0) == "AvailabilityGrid" end)

      assert "slot_target" in optional
    end

    test "the doctrine teaches the grid, not just the generated prop line" do
      catalog = Autogenesis.AI.__prompt_catalog__(:generate)

      assert String.contains?(catalog, "AVAILABILITYGRID")
      assert String.contains?(catalog, "slot_target")

      # The distinction the whole component turns on. Before this section
      # existed the prompt named AvailabilityGrid exactly twice, both times in
      # generated lists, while DatePoll had fifteen lines of prose.
      assert String.contains?(catalog, "recurring")
    end
  end

  describe "slot_target is platform-written, so gating on it is not a dead gate" do
    test "a key only the host's lock can fill is not reported dead" do
      errors =
        case StateBindingValidator.validate(grid_ast()) do
          {:error, list} -> list
          _ -> []
        end

      dead = Enum.filter(errors, &String.contains?(&1, "practice_night"))
      assert dead == [], "slot_target was flagged: #{inspect(dead)}"
    end

    test "and an ordinary unwritten key still is — the carve-out is narrow" do
      ast =
        grid_ast()
        |> put_in(["state", "invented"], "")
        |> update_in(["screens", "home", "children"], fn kids ->
          kids ++
            [%{"type" => "Text", "content" => "x", "visible_when" => "$state.invented"}]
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

  describe "the weekday a slot settles to" do
    # Mirrors the handler's slot_weekday/1, which reads the DAY half of a slot
    # and matches it against Cadence's own tokens. Kept here because the pair
    # must agree: a slot the renderer offers a lock for and the server refuses
    # is a button that always fails.
    test "every spelling a page is likely to render" do
      for {slot, dow} <- [
            {"Wed", "wed"},
            {"Wed | 19:30", "wed"},
            {"Wednesday | 7pm", "wed"},
            {"  thu ", "thu"},
            {"SUN", "sun"}
          ] do
        assert weekday(slot) == dow
        assert Cadence.valid?("weekly:" <> dow)
      end
    end

    test "a grid of times on ONE day has nothing repeating in it" do
      for slot <- ["Showcase Day", "1:00", "Day 3", "Slot A"] do
        refute weekday(slot), "#{slot} was read as a weekday"
      end
    end
  end
end
