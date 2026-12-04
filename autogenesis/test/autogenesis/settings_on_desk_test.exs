defmodule Autogenesis.SettingsOnDeskTest do
  @moduledoc """
  SETTINGS ON THE DESK (owner, Sep 27 2026): two Settings choices the desk had
  no reading of, each now a suggestion – "Guests can invite others" off while
  there's room (`Watchers.invites/3`), and an in-person event a few days out
  with an address and no arrival note (`Watchers.arrival/3`). Each rule beside
  the cases it must leave alone, so a watcher that fired on everything, or on
  nothing, cannot pass.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventBrief, Running, Watchers}

  @today ~D[2026-09-27]

  describe "letting guests invite" do
    defp invite_facts(o \\ %{}) do
      Map.merge(
        %{
          title: "Supper Club",
          invite_policy: "hosts",
          days_to_go: 6,
          capacity: 12,
          spots_left: 7,
          counts: %{going: 5, maybe: 0},
          cancelled: false,
          ended: false
        },
        o
      )
    end

    test "only the hosts invite and there's room: one tap to let guests invite, never by itself" do
      c = Watchers.invites(invite_facts(), %{}, @today)
      assert c.id == "invites"
      assert c.family == "invites"
      assert c.about == :hosts
      assert c.title =~ "7 spots still open"
      assert c.proposal.kind == :act
      assert c.proposal.verb == "set_event_details"
      assert c.proposal.args == %{"details" => %{"invite_policy" => "members"}}
      assert c.proposal.label == "Let them invite"
      assert c.proposal.confirm["ok"] == "Let them invite"
      # The verb is tap-only: whatever is handed to Mimi, she never opens
      # the invitations herself.
      refute Autogenesis.Manager.auto_eligible?("set_event_details")
      refute "invites" in Autogenesis.Manager.act_families()
    end

    test "a headcount aim not reached counts as room too" do
      build = %{outcome_kind: "headcount", outcome_target: 20}
      c = Watchers.invites(invite_facts(%{capacity: nil, spots_left: nil, counts: %{going: 8, maybe: 0}}), build, @today)
      assert c.title =~ "8 of the 20 you're hoping for"
    end

    test "stays quiet otherwise" do
      for o <- [
            # Guests already invite.
            %{invite_policy: "members"},
            # Nearly full: a quarter of it or less left.
            %{spots_left: 2},
            %{spots_left: 0},
            # No number the host set: no way to be short.
            %{capacity: nil, spots_left: nil},
            # Too far out, or the day itself, or over.
            %{days_to_go: 30},
            %{days_to_go: 0},
            %{days_to_go: nil},
            %{cancelled: true},
            %{ended: true}
          ] do
        assert Watchers.invites(invite_facts(o), %{}, @today) == nil, inspect(o)
      end
    end
  end

  describe "the arrival note" do
    defp arrival_facts(o \\ %{}) do
      Map.merge(
        %{
          title: "Supper Club",
          in_person: true,
          arrival_note_set: false,
          days_to_go: 2,
          setup_missing: [],
          place_vote: nil,
          cancelled: false,
          ended: false
        },
        o
      )
    end

    test "a few days out, an address and no note: a row that opens Where" do
      c = Watchers.arrival(arrival_facts(), %{}, @today)
      assert c.id == "arrival"
      assert c.family == "arrival"
      assert c.severity == :info
      assert c.proposal == %{kind: :details, section: "where", label: "Add a note", audience: nil, topic: nil, draft: nil, voice: :host}
      # It is a row with something to do, so it is on the desk.
      refute EventBrief.only_to_know?(c, arrival_facts())
      # Louder the day before.
      assert Watchers.arrival(arrival_facts(%{days_to_go: 1}), %{}, @today).severity == :attention
    end

    test "stays quiet otherwise" do
      for o <- [
            %{arrival_note_set: true},
            # A missing key is silence, never "not set".
            %{arrival_note_set: nil},
            %{in_person: false},
            # No place yet is the blank-place row's, and a vote has no door.
            %{setup_missing: ["place"]},
            %{setup_missing: nil},
            %{place_vote: %{screen: "home"}},
            %{days_to_go: 5},
            %{days_to_go: -1},
            %{days_to_go: nil},
            %{cancelled: true}
          ] do
        assert Watchers.arrival(arrival_facts(o), %{}, @today) == nil, inspect(o)
      end
    end
  end

  describe "the guest list's own reveal (owner, Sep 27 2026)" do
    alias Autogenesis.GuestPrivacy

    defp iso(seconds), do: DateTime.utc_now() |> DateTime.add(seconds, :second) |> DateTime.to_iso8601()

    test "until it passes the list is the hosts' – whatever the host chose – and then their choice applies" do
      pending = %Autogenesis.Sandbox.Build{guest_list: "open", list_reveal_at: iso(3600)}
      refute GuestPrivacy.list_revealed?(pending)
      assert GuestPrivacy.list_level(pending) == "hosts"
      refute GuestPrivacy.list_allowed?(pending, "guest-7")

      passed = %{pending | list_reveal_at: iso(-60)}
      assert GuestPrivacy.list_revealed?(passed)
      assert GuestPrivacy.list_level(passed) == "open"
      assert GuestPrivacy.list_allowed?(passed, "guest-7")

      # The pair: no reveal set is every event there is, untouched.
      none = %{pending | list_reveal_at: nil}
      assert GuestPrivacy.list_level(none) == "open"
    end

    test "it holds the NAMES only – the address keeps its own gate" do
      b = %Autogenesis.Sandbox.Build{guest_privacy: "open", list_reveal_at: iso(3600)}
      assert GuestPrivacy.revealed?(b)
      assert GuestPrivacy.list_level(b) == "hosts"
    end

    test "a guest's RSVP payload says the lists are locked, and when they open" do
      b = %Autogenesis.Sandbox.Build{owner_id: 1, guest_list: "open", list_reveal_at: iso(3600)}
      gated = GuestPrivacy.gate_rsvp(%{"going" => [%{"name" => "Priya"}], "list_reveal_at" => b.list_reveal_at}, b, "guest-7")
      assert gated["lists_locked"] == true
      assert gated["going"] == []
      assert gated["list_reveal_at"] == b.list_reveal_at
    end

    test "Ask Mimi can set it, in the host's clock, and says what it does" do
      b = %Autogenesis.Sandbox.Build{guest_list: "open"}
      local = DateTime.utc_now() |> DateTime.add(2 * 86_400, :second) |> DateTime.to_naive() |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)
      assert {:ok, %{"fields" => %{"list_reveal_at" => at}, "confirm" => confirm}} = Autogenesis.HostCard.settings_card(b, %{"list_reveal_at" => local})
      assert {:ok, _, _} = DateTime.from_iso8601(at)
      assert inspect(confirm) =~ "Guest list hidden until"
    end

    defp revealed_facts(o \\ %{}) do
      Map.merge(
        %{
          title: "Supper Club",
          list_reveal_at: "2026-09-27T18:00:00Z",
          list_revealed_hours: 2,
          counts: %{going: 6, maybe: 1},
          cancelled: false,
          ended: false
        },
        o
      )
    end

    test "in the day after it opens, the desk offers to tell people – in words the host reads first" do
      c = Watchers.list_revealed(revealed_facts(), %{}, @today)
      assert c.id == "list_reveal:2026-09-27T18:00:00Z"
      assert c.family == "list_reveal"
      assert c.proposal.kind == :blast
      assert c.proposal.audience == "everyone"
      assert c.proposal.draft =~ "Who's coming to Supper Club is up"
      refute "list_reveal" in Autogenesis.Manager.act_families()
      assert "list_reveal" in Running.families()
      assert Running.area_of("watch:list_reveal") == "people"
    end

    test "stays quiet before it, a day after it, with nobody coming, or none set" do
      for o <- [
            %{list_revealed_hours: nil},
            %{list_revealed_hours: 24},
            %{list_reveal_at: nil},
            %{counts: %{going: 0, maybe: 0}},
            %{cancelled: true}
          ] do
        assert Watchers.list_revealed(revealed_facts(o), %{}, @today) == nil, inspect(o)
      end
    end
  end

  test "both are registered, placed on purpose, and listed only where they can happen" do
    watchers = Enum.map(Watchers.watchers(), &inspect/1)
    assert Enum.any?(watchers, &(&1 =~ "invites"))
    assert Enum.any?(watchers, &(&1 =~ "arrival"))

    assert "invites" in Running.families()
    assert "arrival" in Running.families()
    assert Running.area_of("watch:invites") == "people"
    assert Running.area_of("watch:arrival") == "day"
  end

  test "the brief carries the facts they read" do
    build = %Autogenesis.Sandbox.Build{
      id: 0,
      title: "Supper Club",
      invite_policy: "hosts",
      arrival_note: "  ",
      channel: "in_person",
      lifecycle: "dated"
    }

    facts = EventBrief.assemble(build, %{}, %{}, [], 0, @today)
    assert facts.invite_policy == "hosts"
    assert facts.in_person == true
    assert facts.arrival_note_set == false

    facts = EventBrief.assemble(%{build | arrival_note: "Side door, buzz 4", channel: "virtual"}, %{}, %{}, [], 0, @today)
    assert facts.arrival_note_set == true
    assert facts.in_person == false
  end
end
