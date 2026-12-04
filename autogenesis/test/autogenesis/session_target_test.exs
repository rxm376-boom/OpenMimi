defmodule Autogenesis.SessionTargetTest do
  @moduledoc """
  A PER-SESSION RSVP CARRIES NO *_target.

  The SESSIONS shape puts an `Rsvp` inside each session's row with `for` bound
  to that row's id. Every `*_target` prop, though, mirrors an EVENT-level
  number: `mirror_headcount/2` writes `counts(list(build.id))`, and `list/1`
  filters `item_key == ""` — the event's own rows. The collectors took the prop
  off any node typed `Rsvp` with no `for` check, so six per-stop targets all
  received the same event-level number, silently and at once.

  Two halves, both pinned here: the platform no longer collects them, and the
  builder is TOLD rather than left watching a declared key that never moves.
  `AsksValidator` already owned the one rule about what a per-session Rsvp may
  carry (`asks`), which is why the target rule lives beside it.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AsksValidator, Rsvps}

  # Every collector filters its findings against the SEEDED top-level state
  # keys, so a fixture without them reports nothing and would pass this file
  # for the wrong reason.
  @seeded %{
    "headcount" => 0,
    "stop_count" => 0,
    "n" => %{},
    "t" => %{},
    "a" => %{},
    "session_counts" => []
  }

  defp ast(rsvp) do
    %{"state" => @seeded, "screens" => %{"home" => %{"type" => "Page", "children" => [rsvp]}}}
  end

  defp event_rsvp, do: %{"type" => "Rsvp", "headcount_target" => "headcount"}

  defp session_rsvp(extra \\ %{}) do
    Map.merge(%{"type" => "Rsvp", "for" => "$stop.id"}, extra)
  end

  describe "collection" do
    test "the event's own Rsvp still mirrors" do
      assert Rsvps.headcount_targets(ast(event_rsvp())) == ["headcount"]
    end

    test "a per-session Rsvp does not" do
      assert Rsvps.headcount_targets(ast(session_rsvp(%{"headcount_target" => "stop_count"}))) ==
               []
    end

    test "and neither do its three siblings" do
      assert Rsvps.needs_targets(ast(session_rsvp(%{"needs_target" => "n"}))) == []
      assert Rsvps.transport_targets(ast(session_rsvp(%{"transport_target" => "t"}))) == []
      assert Rsvps.asks_targets(ast(session_rsvp(%{"asks_target" => "a"}))) == []
    end

    test "a session Rsvp does not suppress the event Rsvp beside it" do
      tree = ast(%{"type" => "Page", "children" => [event_rsvp(), session_rsvp()]})
      assert Rsvps.headcount_targets(tree) == ["headcount"]
    end
  end

  describe "the builder is told" do
    test "a per-session target is reported, naming the prop and the session" do
      {:error, [msg]} =
        AsksValidator.validate(ast(session_rsvp(%{"headcount_target" => "stop_count"})))

      assert msg =~ "headcount_target"
      assert msg =~ "per-session"
      assert msg =~ "$stop.id"
    end

    test "the event's own Rsvp is fine" do
      assert AsksValidator.validate(ast(event_rsvp())) == :ok
    end

    test "each offending prop is its own message" do
      {:error, msgs} =
        AsksValidator.validate(
          ast(session_rsvp(%{"headcount_target" => "a", "needs_target" => "b"}))
        )

      assert length(msgs) == 2
    end

    test "sessions_target on the EVENT's block is reported — the same rule inverted" do
      {:error, [msg]} =
        AsksValidator.validate(
          ast(%{"type" => "Rsvp", "sessions_target" => "session_counts"})
        )

      assert msg =~ "sessions_target"
      assert msg =~ "per-session"
      assert msg =~ "headcount_target"
    end

    test "the asks rule it sits beside still fires" do
      {:error, msgs} =
        AsksValidator.validate(
          ast(session_rsvp(%{"asks" => [%{"key" => "size", "label" => "Size", "kind" => "text"}]}))
        )

      assert Enum.any?(msgs, &(&1 =~ ~s|"asks"|))
    end
  end

  # THE ONE TARGET A SESSION OWNS. The rule above says a session Rsvp may not
  # mirror the event's number; this is the number it can mirror — its own —
  # which is what lets a page say "4 are in for the Nightcap" in its own words
  # instead of leaving it to the block.
  describe "sessions_target" do
    test "is collected from a per-session Rsvp" do
      assert Rsvps.sessions_targets(ast(session_rsvp(%{"sessions_target" => "session_counts"}))) ==
               ["session_counts"]
    end

    test "is NOT collected from the event's own Rsvp" do
      assert Rsvps.sessions_targets(ast(%{"type" => "Rsvp", "sessions_target" => "session_counts"})) ==
               []
    end

    test "must name a SEEDED key, like every other target" do
      assert Rsvps.sessions_targets(ast(session_rsvp(%{"sessions_target" => "never_declared"}))) ==
               []
    end

    test "a dotted path is not a top-level key" do
      assert Rsvps.sessions_targets(ast(session_rsvp(%{"sessions_target" => "a.b"}))) == []
    end

    test "the $state. prefix is tolerated" do
      assert Rsvps.sessions_targets(ast(session_rsvp(%{"sessions_target" => "$state.session_counts"}))) ==
               ["session_counts"]
    end

    test "a page may declare both: the event's headcount and each session's" do
      tree =
        ast(%{
          "type" => "Page",
          "children" => [event_rsvp(), session_rsvp(%{"sessions_target" => "session_counts"})]
        })

      assert Rsvps.headcount_targets(tree) == ["headcount"]
      assert Rsvps.sessions_targets(tree) == ["session_counts"]
      assert AsksValidator.validate(tree) == :ok
    end
  end
end
