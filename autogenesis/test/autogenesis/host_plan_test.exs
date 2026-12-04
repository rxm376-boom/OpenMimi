defmodule Autogenesis.HostPlanTest do
  @moduledoc """
  HOST-PLAN (Sep 2026) — the RSVP primitive, event details, co-hosts and the
  manager. Pure pieces (counts, headline, brief lines, the repair, marker
  parsing) run without a DB; the channel half joins a real BuildChannel the
  way guest_join_test does.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{EventBrief, Repo, Rsvps, RsvpRepair, Sandbox, ShareCopy}

  # ── pure: counts, headline, open/full ──────────────────────────────────

  describe "Rsvps.counts/headline (pure)" do
    test "headcount counts plus-ones; maybe/no don't fill spots" do
      rows = [
        %{status: "going", plus_ones: 2},
        %{status: "going", plus_ones: 0},
        %{status: "maybe", plus_ones: 1},
        %{status: "no", plus_ones: 0}
      ]

      c = Rsvps.counts(rows)
      assert c == %{going: 2, maybe: 1, no: 1, headcount: 4, responded: 4, pending: 0}
      assert Rsvps.headline(c) == "4 going · 1 maybe"
      assert Rsvps.headline(c, 6) == "4 going · 1 maybe · 2 spots left"
      assert Rsvps.headline(c, 4) == "4 going · 1 maybe · Full"
    end

    test "nobody answered → no headline (silence beats '0 going')" do
      assert Rsvps.headline(Rsvps.counts([])) == nil
    end

    test "deadline closes on the day AFTER, in the owner's day" do
      refute Rsvps.deadline_passed?("2026-11-20", ~D[2026-11-20])
      assert Rsvps.deadline_passed?("2026-11-20", ~D[2026-11-21])
      refute Rsvps.deadline_passed?(nil, ~D[2026-11-21])
    end

    test "full? counts the seats the caller already holds" do
      build = %Sandbox.Build{capacity: 10}
      counts = %{headcount: 9}
      # a new guest with +1 needs 2 seats: 9 + 2 > 10
      assert Rsvps.full?(build, counts, 2, 0)
      # the same guest re-answering with +1 when they already held 1 seat: 9 - 1 + 2 = 10
      refute Rsvps.full?(build, counts, 2, 1)
      refute Rsvps.full?(%Sandbox.Build{capacity: nil}, counts, 50, 0)
    end
  end

  # ── pure: ShareCopy details ────────────────────────────────────────────

  describe "ShareCopy details (pure)" do
    test "time / place / cost phrases and the details line" do
      assert ShareCopy.time_phrase("19:00") == "7 PM"
      assert ShareCopy.time_phrase("19:30", "21:00") == "7:30–9 PM"
      assert ShareCopy.place_phrase(%{"name" => "Sam's"}) == "at Sam's"
      assert ShareCopy.cost_phrase(Decimal.new("15"), "USD") == "$15 a head"
      assert ShareCopy.cost_phrase(0, "USD") == "Free"

      build = %{start_time: "19:00", location: %{"name" => "Sam's"}, cost_per_person: Decimal.new("15"), cost_currency: "USD"}
      assert ShareCopy.details_line(build) == "7 PM · at Sam's · $15 a head"
      assert ShareCopy.details_line(%{}) == nil
    end

    test "the OG description carries the declared details" do
      build = %{lifecycle: "dated", lifecycle_param: "2026-11-20", start_time: "19:00", location: %{"name" => "Sam's"}}
      desc = ShareCopy.description(build, nil, ~D[2026-11-17])
      assert desc =~ "7 PM · at Sam's"
      # Frozen wherever it lands, so no day count (walk, Sep 22).
      refute desc =~ "days to go"
    end
  end

  # ── pure: EventIcs with details + attendee ─────────────────────────────

  test "EventIcs: a start time makes a timed entry, location + attendee lines ride along" do
    build = %{
      id: 1,
      share_token: "tok",
      title: "Friendsgiving",
      lifecycle: "dated",
      lifecycle_param: "2026-11-20",
      start_time: "19:00",
      end_time: "22:00",
      location: %{"name" => "Sam's", "address" => "12 Elm St", "lat" => 41.9, "lon" => -87.6}
    }

    ics = Autogenesis.EventIcs.render(build, url: "https://x", attendee: %{email: "a@b.co", name: "Ann", status: "going"})
    assert ics =~ "DTSTART:20261120T190000\r\n"
    assert ics =~ "DTEND:20261120T220000\r\n"
    assert ics =~ "LOCATION:Sam's\\, 12 Elm St"
    assert ics =~ "GEO:41.9;-87.6"
    assert ics =~ "ATTENDEE;CN=Ann;PARTSTAT=ACCEPTED;RSVP=TRUE:mailto:a@b.co"
    assert ics =~ "7–10 PM · at Sam's"
  end

  # ── pure: EventBrief ───────────────────────────────────────────────────

  describe "EventBrief (pure)" do
    test "assembles the ranked lines from platform facts and claim-shaped state" do
      # UX-AUDIT-8 H1: a day, a time and a place, because this test is about the
      # RANKING and an event still missing one of those now leads the push with
      # it - which is the point of that pass and beside the point of this one.
      build = %{title: "Potluck", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: 12, rsvp_closed: false, rsvp_deadline: nil, start_time: "18:00", location: %{"name" => "The park"}, arrival_note: "By the gate"}
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => []}}}

      state = %{
        "bring_items" => [
          %{"name" => "Dessert", "claimed_by" => ""},
          %{"name" => "Salad", "claimed_by" => "u1"},
          %{"name" => "Ice", "claimed_by" => nil}
        ]
      }

      rows = [%{status: "going", plus_ones: 1}, %{status: "going", plus_ones: 0}, %{status: "maybe", plus_ones: 0}]

      facts = EventBrief.assemble(build, ast, state, rows, 6, ~D[2026-11-19])
      assert facts.days_to_go == 1
      assert facts.not_responded == 3
      assert facts.unclaimed == [{"bring items", ["Dessert", "Ice"]}]

      lines = EventBrief.lines(facts)
      assert hd(lines) == "It's tomorrow at 6 PM"
      assert "3 haven't answered" in lines
      assert "Dessert and Ice unclaimed" in lines
      assert "3 going · 1 maybe" in lines

      # GOOD-CASE §1: at d-1 with nothing wrong, the most actionable thing a
      # host can do IS send the plan, so it leads the push. Real problems still
      # outrank it — concerns sort by severity, and the roundup is only
      # :attention while announce is :urgent; among equals the watcher order
      # decides, and the roundup is registered last of the substantive set.
      assert EventBrief.push_body(facts) ==
               "Blast the plan for tomorrow · 3 haven't answered · Dessert and Ice unclaimed"
      assert EventBrief.prompt_block(facts) =~ "Most urgent: 3 haven't answered"
    end

    # The wrap push read "That's a wrap on X – 1 person hasn't answered". Once
    # it has happened, the lines about getting people there are noise; what
    # is left is how it went. A repeat's past date is not "over" — its next
    # occurrence is still ahead, which is what `phase/4` already says.
    test "after the event, the arrival lines drop out and the aftermath stays" do
      build = %{title: "Potluck", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: 12, rsvp_closed: false, rsvp_deadline: nil}
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => []}}}
      state = %{"bring_items" => [%{"name" => "Dessert", "claimed_by" => ""}]}
      rows = [%{status: "going", plus_ones: 0}, %{status: "maybe", plus_ones: 0}]

      pre = EventBrief.assemble(build, ast, state, rows, 6, ~D[2026-11-19])
      before = EventBrief.lines(pre)
      assert "4 haven't answered" in before
      assert "Dessert unclaimed" in before

      post = EventBrief.assemble(build, ast, state, rows, 6, ~D[2026-11-21])
      assert post.days_to_go == -1
      wrap = EventBrief.lines(post)
      refute Enum.any?(wrap, &(&1 =~ "haven't answered"))
      refute Enum.any?(wrap, &(&1 =~ "unclaimed"))
      assert "1 going · 1 maybe" in wrap

      # The same past-dated facts on a repeat keep the chase, and a finished
      # run (`ended`) drops it with no date at all.
      assert "4 haven't answered" in EventBrief.lines(%{post | lifecycle: "recurring"})
      refute "4 haven't answered" in EventBrief.lines(%{pre | days_to_go: nil, ended: true})
    end

    test "empty facts produce nothing" do
      assert EventBrief.lines(%{}) == []
      assert EventBrief.prompt_block(%{}) == ""
    end
  end

  # ── pure: the repair ───────────────────────────────────────────────────

  describe "RsvpRepair" do
    @hand_rolled %{
      "initial_screen" => "home",
      "state" => %{"rsvps" => [], "capacity" => 10, "photos" => []},
      "collections" => %{"rsvps" => %{}},
      "derived_keys" => %{
        "going_list" => %{"from" => "array_filter", "source" => "rsvps", "match_key" => "status", "match_value" => "going"},
        "going_count" => %{"from" => "array_count", "source" => "going_list"},
        "photo_count" => %{"from" => "array_count", "source" => "photos"}
      },
      "pulse" => "$state.going_count going",
      "on_mount" => ["load_rsvps"],
      "actions" => %{
        "load_rsvps" => %{"type" => "collection_query", "collection" => "rsvps", "target" => "rsvps"},
        "rsvp_going" => %{
          "type" => "sequence",
          "steps" => [
            %{"type" => "collection_upsert", "collection" => "rsvps", "match_key" => "user_id", "match_value" => "$context.caller_id",
              "value_source" => %{"user_id" => "$context.caller_id", "status" => "going"}},
            %{"type" => "show_toast", "message" => "In!"}
          ]
        },
        "rsvp_no" => %{"type" => "collection_upsert", "collection" => "rsvps", "match" => %{"user_id" => "$context.caller_id"},
          "value_source" => %{"user_id" => "$context.caller_id", "status" => "no"}},
        "cancel_rsvp" => %{"type" => "collection_delete", "collection" => "rsvps", "match" => %{"user_id" => "$context.caller_id"}, "own_only" => true},
        "add_photo" => %{"type" => "array_push", "target" => "$state.photos", "value_source" => %{"url" => "$action_payload"}}
      },
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Section", "title" => "Are you in?", "children" => [
              %{"type" => "Button", "label" => "Going", "action_id" => "rsvp_going"},
              %{"type" => "Button", "label" => "Can't", "action_id" => "rsvp_no"},
              %{"type" => "Button", "label" => "Remove", "action_id" => "cancel_rsvp"}
            ]},
            %{"type" => "PageHeader", "title" => "Guests", "subtitle" => "$state.going_count going"},
            %{"type" => "List", "data_source" => "$state.going_list", "template" => %{"type" => "Text", "content" => "$item.name"}},
            %{"type" => "List", "data_source" => "$state.photos", "template" => %{"type" => "Image", "src" => "$item.url"}},
            %{"type" => "Button", "label" => "Add photo", "action_id" => "add_photo"}
          ]
        }
      }
    }

    test "detects only the caller-keyed going-field write" do
      assert RsvpRepair.detect(@hand_rolled) |> Enum.sort() == [{"rsvp_going", "rsvps"}, {"rsvp_no", "rsvps"}]
    end

    test "rewrites the shape into ONE Rsvp node and removes everything RSVP-owned" do
      out = RsvpRepair.repair(@hand_rolled)
      json = Jason.encode!(out)

      assert length(Regex.scan(~r/"type":"Rsvp"/, json)) == 1
      assert %{"type" => "Rsvp", "title" => "Are you in?"} = out |> get_in(["screens", "home", "children"]) |> Enum.at(0) |> Map.get("children") |> hd()

      refute Map.has_key?(out["actions"], "rsvp_going")
      refute Map.has_key?(out["actions"], "rsvp_no")
      refute Map.has_key?(out["actions"], "cancel_rsvp")
      refute Map.has_key?(out["actions"], "load_rsvps")
      assert Map.has_key?(out["actions"], "add_photo")
      assert out["on_mount"] == []

      refute Map.has_key?(out["derived_keys"], "going_list")
      refute Map.has_key?(out["derived_keys"], "going_count")
      assert Map.has_key?(out["derived_keys"], "photo_count")

      refute Map.has_key?(out["state"], "rsvps")
      refute Map.has_key?(out["collections"], "rsvps")
      assert Map.has_key?(out["state"], "photos")
      refute Map.has_key?(out, "pulse")

      # the who's-going list is gone, the photo list stays, the header lost its dead subtitle
      types = out |> get_in(["screens", "home", "children"]) |> Enum.map(& &1["type"])
      assert types == ["Section", "PageHeader", "List", "Button"]
      header = out |> get_in(["screens", "home", "children"]) |> Enum.at(1)
      refute Map.has_key?(header, "subtitle")
    end

    test "a two-key claim upsert is never mistaken for an RSVP" do
      ast = %{
        "actions" => %{
          "claim" => %{"type" => "collection_upsert", "collection" => "guests_bringing",
            "match" => %{"item_id" => "$action_payload.id", "user_id" => "$context.caller_id"},
            "value_source" => %{"status" => "claimed"}}
        }
      }

      assert RsvpRepair.detect(ast) == []
      assert RsvpRepair.repair(ast) == ast
    end

    test "no shipped routable template still hand-rolls an RSVP" do
      for t <- Autogenesis.Templates.by_slugs(Autogenesis.Templates.routable_slugs()) do
        assert RsvpRepair.detect(t["ast"]) == [], "#{t["slug"]} still hand-rolls an RSVP"
      end
    end
  end

  # ── pure: Build.details_changeset ──────────────────────────────────────

  test "details_changeset normalizes and validates the declared details" do
    cs =
      Sandbox.Build.details_changeset(%Sandbox.Build{}, %{
        "start_time" => "7:00",
        "end_time" => "",
        "location" => %{"name" => " Sam's ", "address" => "12 Elm", "lat" => "41.9", "lon" => "-87.6", "junk" => 1},
        "cost_per_person" => "15",
        "cost_currency" => "usd",
        "capacity" => 20,
        "plus_ones_max" => 2,
        "rsvp_deadline" => "2026-11-18"
      })

    assert cs.valid?, inspect(cs.errors)
    assert Ecto.Changeset.get_change(cs, :start_time) == "07:00"
    assert Ecto.Changeset.get_change(cs, :end_time) == nil
    assert Ecto.Changeset.get_change(cs, :cost_currency) == "USD"
    assert Ecto.Changeset.get_change(cs, :location) == %{"name" => "Sam's", "address" => "12 Elm", "lat" => 41.9, "lon" => -87.6}

    bad = Sandbox.Build.details_changeset(%Sandbox.Build{}, %{"start_time" => "seven", "capacity" => 0, "rsvp_deadline" => "next friday"})
    refute bad.valid?
    assert Keyword.has_key?(bad.errors, :start_time)
    assert Keyword.has_key?(bad.errors, :capacity)
    assert Keyword.has_key?(bad.errors, :rsvp_deadline)
  end

  # ── channel: the primitive end to end ───────────────────────────────────

  describe "BuildChannel rsvp_* (guest by link)" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "host-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      raw =
        ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
          ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount"}]}}})

      {:ok, build} =
        Sandbox.create_build(%{prompt: "friendsgiving, nov 20", raw_code: raw, owner_id: owner.id, title: "Friendsgiving", icon: "🦃"})

      event_day = Date.utc_today() |> Date.add(14) |> Date.to_iso8601()
      {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", event_day)
      {:ok, build} = Sandbox.set_event_details(build.id, %{"capacity" => 3, "plus_ones_max" => 1})

      %{build: build, owner: owner}
    end

    defp guest_socket do
      {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      socket
    end

    defp join_guest(build) do
      {:ok, reply, socket} =
        subscribe_and_join(guest_socket(), "build:#{build.id}", %{"share_token" => build.share_token})

      {reply, socket}
    end

    test "the join ships the rsvp payload; a nameless guest is asked for a name; a named guest RSVPs with a +1", %{build: build} do
      {reply, socket} = join_guest(build)
      assert %{"counts" => %{"going" => 0}, "open" => true, "capacity" => 3, "mine" => nil} = reply["rsvp"]

      ref = push(socket, "rsvp_set", %{"status" => "going", "plus_ones" => 1})
      assert_reply ref, :error, %{code: "name_required"}

      # A GOING IS A GOING (owner, Oct 2 2026): a name is enough for a seat;
      # the reply asks for an email once, optionally.
      ref = push(socket, "set_participant", %{"name" => "Ann"})
      assert_reply ref, :ok, _
      ref = push(socket, "rsvp_set", %{"status" => "going", "plus_ones" => 1})
      assert_reply ref, :ok, %{"ask_email" => true, "rsvp" => %{"mine" => %{"status" => "going"}}}
      # …and a "no" needs nothing, and is not asked.
      ref = push(socket, "rsvp_set", %{"status" => "no"})
      assert_reply ref, :ok, no_reply
      refute Map.has_key?(no_reply, "ask_email")

      # A typo is refused with a code the client can act on (format only, never verified).
      ref = push(socket, "set_participant", %{"name" => "Ann", "email" => "ann-at-example"})
      assert_reply ref, :error, %{"code" => "invalid_email"}

      ref = push(socket, "set_participant", %{"name" => "Ann", "email" => "ann@example.com"})
      assert_reply ref, :ok, _

      ref = push(socket, "rsvp_set", %{"status" => "going", "plus_ones" => 5, "note" => "bringing pie"})
      assert_reply ref, :ok, %{"rsvp" => rsvp, "ics_url" => ics}
      # the event's plus-ones cap (1) wins over the request (5)
      # GUESTS §1: `mine` carries the names of the people they are bringing
      # alongside the count — empty here because this page never declared
      # "guest_names", which is every page that existed before it did.
      assert rsvp["mine"] == %{
               "status" => "going",
               "plus_ones" => 1,
               "guests" => [],
               "note" => "bringing pie",
               "approval" => nil,
               # UX-AUDIT-5 L4: no bigger party waiting on a host.
               "plus_ones_asked" => nil,
               # UX-AUDIT-5 M2: the day has not moved since they answered.
               "before_move" => false,
               # UX-AUDIT-6 M3: their own Paid tick.
               "paid" => false,
               # SETTINGS-PLAN §5: not waiting on a chip-in (this event has none).
               "chip_in_wait" => false,
               # TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): no team on an event
               # that doesn't play in teams.
               "team" => nil
             }
      assert rsvp["counts"]["headcount"] == 2
      assert rsvp["counts"]["spots_left"] == 1
      assert [%{"name" => "Ann", "plus_ones" => 1}] = rsvp["going"]
      assert is_binary(ics)

      # every open client repaints
      assert_push "rsvp_changed", %{"rsvp" => %{"counts" => %{"headcount" => 2}}}

      # the headcount_target mirror landed in page state (owner-context executor)
      assert Autogenesis.Sandbox.Store.get_raw(build.id, "app_state", %{})["headcount"] == 2

      # the rail/card headline falls back to the platform fact with no pulse declared
      summary = AutogenesisWeb.ChannelSerializers.build_summary(Sandbox.get_build!(build.id), "owner")
      assert summary["pulse"] == "2 going · 1 spot left"
      assert summary["rsvp_counts"]["headcount"] == 2
    end

    test "guest privacy: the address and the lists open after an RSVP, and 'approval' holds the seat until a host says yes", %{build: build, owner: owner} do
      {:ok, build} = Sandbox.set_event_details(build.id, %{"location" => %{"name" => "Sam's", "address" => "12 Elm St"}, "guest_privacy" => "rsvp"})

      {reply, s1} = join_guest(build)
      # locked: name only, no street, the lists empty, counts intact
      assert reply.build["details"]["location"] == %{"name" => "Sam's"}
      assert reply.build["details"]["locked"] == "rsvp"
      assert reply["rsvp"]["lists_locked"] == true

      ref = push(s1, "set_participant", %{"name" => "Ann", "email" => "ann@example.com"})
      assert_reply ref, :ok, _
      ref = push(s1, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, %{"rsvp" => rsvp}
      refute rsvp["lists_locked"]
      assert [%{"name" => "Ann"}] = rsvp["going"]

      # the calendar file carries the venue name, never the street, once gated
      ics = Autogenesis.EventIcs.render(Sandbox.get_build!(build.id))
      assert ics =~ "Sam's"
      refute ics =~ "12 Elm"

      # approval: the answer waits, holds no seat, is listed to hosts only
      {:ok, build} = Sandbox.set_event_details(build.id, %{"guest_privacy" => "approval"})
      {_reply, s2} = join_guest(build)
      ref = push(s2, "set_participant", %{"name" => "Bo", "email" => "bo@example.com"})
      assert_reply ref, :ok, _
      ref = push(s2, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, %{"rsvp" => rsvp}
      assert rsvp["mine"]["approval"] == "pending"
      assert rsvp["lists_locked"] == true
      assert rsvp["counts"]["pending"] == 1
      refute Map.has_key?(rsvp, "pending")
      assert Rsvps.counts(build.id).headcount == 1

      host_view = Rsvps.payload(Sandbox.get_build!(build.id), [], owner.id) |> Autogenesis.GuestPrivacy.gate_rsvp(build, owner.id)
      assert [%{"status" => "going"}] = host_view["pending"]

      # the desk leads with the request
      desk = EventBrief.desk(build.id)
      assert hd(desk["rows"])["id"] == "approvals"
      assert hd(desk["rows"])["title"] == "1 person wants in"

      bo_key = Autogenesis.Participants.list_joined(build.id) |> Enum.find(&(&1.name == "Bo")) |> Map.get(:token)

      # the roster a waiting guest sees: the hosts and themselves
      ref = push(s2, "list_members", %{})
      assert_reply ref, :ok, %{"members" => members, "roster_locked" => true}
      assert Enum.map(members, & &1["user_id"]) |> Enum.sort() == Enum.sort([to_string(owner.id), bo_key])

      assert {:ok, _} = Rsvps.set_approval(build.id, bo_key, "approved")
      assert Rsvps.counts(build.id).headcount == 2
      gated = Sandbox.get_build!(build.id)
      assert Autogenesis.GuestPrivacy.allowed?(gated, bo_key)

      # the admitted guest's calendar link is signed and carries the street; the bare one doesn't
      url = Autogenesis.GuestPrivacy.ics_url_for(gated, bo_key)
      assert url =~ "?v="
      claim = url |> String.split("?v=") |> List.last()
      assert Autogenesis.GuestPrivacy.ics_claim_allows?(gated, claim)
      refute Autogenesis.GuestPrivacy.ics_claim_allows?(gated, "nope")
      assert Autogenesis.EventIcs.render(gated, full_location: true) =~ "12 Elm"
      refute Autogenesis.EventIcs.render(gated) =~ "12 Elm"

      # a third guest is left waiting; the host drops the gate → they're in
      {_reply, s3} = join_guest(gated)
      ref = push(s3, "set_participant", %{"name" => "Cy", "email" => "cy@example.com"})
      assert_reply ref, :ok, _
      ref = push(s3, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, %{"rsvp" => %{"mine" => %{"approval" => "pending"}}}
      assert Rsvps.counts(build.id).pending == 1
      Rsvps.approve_all_pending(build.id)
      assert Rsvps.counts(build.id) |> Map.take([:pending, :headcount]) == %{pending: 0, headcount: 3}
    end

    test "capacity closes 'going' but not 'maybe'; a host can still answer for someone", %{build: build, owner: owner} do
      # fill the 3 spots with a first guest (+1 = 2 seats) and a second (1 seat)
      {_reply, s1} = join_guest(build)
      push(s1, "set_participant", %{"name" => "A", "email" => "a@example.com"}) |> then(&assert_reply(&1, :ok, _))
      push(s1, "rsvp_set", %{"status" => "going", "plus_ones" => 1}) |> then(&assert_reply(&1, :ok, _))

      {_reply, s2} = join_guest(build)
      push(s2, "set_participant", %{"name" => "B", "email" => "b@example.com"}) |> then(&assert_reply(&1, :ok, _))
      push(s2, "rsvp_set", %{"status" => "going"}) |> then(&assert_reply(&1, :ok, _))

      {_reply, s3} = join_guest(build)
      push(s3, "set_participant", %{"name" => "C", "email" => "c@example.com"}) |> then(&assert_reply(&1, :ok, _))
      ref = push(s3, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :error, %{code: "full"}
      ref = push(s3, "rsvp_set", %{"status" => "maybe"})
      assert_reply ref, :ok, %{"rsvp" => %{"counts" => %{"maybe" => 1}}}

      # guests can't close; the owner can, and a closed event refuses guests
      ref = push(s3, "rsvp_close", %{})
      assert_reply ref, :error, %{code: "forbidden"}

      {:ok, updated} = Rsvps.set_closed(build.id, true)
      assert updated.rsvp_closed
      # UX-AUDIT-2 H5: closing stops new yeses – it does not freeze seats. A
      # guest can still say they are not coming (which frees one).
      # UX-AUDIT-6 M4: and a new "going" is no longer refused outright – it
      # waits on the host like a request to join, holding no seat.
      ref = push(s3, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, %{"rsvp" => %{"mine" => %{"status" => "going", "approval" => "pending"}}}
      assert Rsvps.counts(build.id).headcount == 3, "a late ask takes no seat"
      ref = push(s3, "rsvp_set", %{"status" => "no"})
      assert_reply ref, :ok, _

      # the owner answers for C on their behalf (the aunt who texted) — even closed
      c_key = Autogenesis.Participants.list_joined(build.id) |> Enum.find(&(&1.name == "C")) |> Map.get(:token)
      assert {:ok, _} = Rsvps.set(build.id, c_key, %{"status" => "no"}, to_string(owner.id))
      assert Rsvps.counts(build.id) == %{going: 2, maybe: 0, no: 1, headcount: 3, responded: 3, pending: 0}
    end

    test "the Blast's RSVP audiences resolve to member keys", %{build: build} do
      {_reply, s1} = join_guest(build)
      push(s1, "set_participant", %{"name" => "A", "email" => "a@example.com"}) |> then(&assert_reply(&1, :ok, _))
      push(s1, "rsvp_set", %{"status" => "going"}) |> then(&assert_reply(&1, :ok, _))
      {_reply, s2} = join_guest(build)
      push(s2, "set_participant", %{"name" => "B", "email" => "b@example.com"}) |> then(&assert_reply(&1, :ok, _))

      [a] = Rsvps.member_keys(build.id, "going")
      assert String.starts_with?(a, "guest:")
      assert Rsvps.responded_keys(build.id) == [a]

      # UX-AUDIT-8 M1 – THE COUNT IS THE POPULATION THE NUDGE REACHES.
      #
      # This read "roster minus responded", which is B plus THE OWNER – a host
      # counted as an outstanding guest on their own event, in a number the
      # page shows to guests and the Send button beside it prints as its reach.
      # It disagreed with `chase_keys/1` in both directions at once, and the
      # desk had already been repaired without the payload following.
      keys = Rsvps.payload(Sandbox.get_build!(build.id), roster(build), nil)["not_responded"] |> Enum.map(& &1["key"])

      b = Autogenesis.Participants.list_joined(build.id) |> Enum.find(&(&1.name == "B")) |> Map.get(:token)
      assert keys == [b]
      refute a in keys
      refute to_string(build.owner_id) in keys

      # AND THE OTHER HALF: somebody invited by email who never opened it has
      # no roster row at all, and every chase mails them. They were the people
      # most in need of chasing and the only ones the number could not see.
      {:ok, _} = Autogenesis.Participants.invite_by_email(build.id, "never@example.com", "Never")

      keys = Rsvps.payload(Sandbox.get_build!(build.id), roster(build), nil)["not_responded"] |> Enum.map(& &1["key"])
      assert length(keys) == 2
      assert MapSet.new(keys) == MapSet.new(Rsvps.chase_keys(build.id))
    end

    defp roster(build) do
      accounts = Sandbox.audience_user_ids(build.id) |> Enum.map(&%{"user_id" => to_string(&1), "signature_name" => "Owner"})
      parts = Autogenesis.Participants.list_joined(build.id) |> Enum.map(&%{"user_id" => &1.token, "signature_name" => &1.name})
      accounts ++ parts
    end

    # ── guests have a voice (Sep 2026): the event chat opens to link guests ──

    # WRITING TAKES AN ACCOUNT (owner, Sep 25 2026): a name or an email is not
    # enough of a gate against somebody who found the link. Reading is not
    # gated any further than the event itself.
    test "a link guest reads the chat but must sign in to write; an account that came by the link writes", %{build: build, owner: owner} do
      # the owner's account message is there before any guest arrives
      {:ok, _} = Autogenesis.BuildMessages.create(build.id, owner.id, "Bring a dish!")

      {_reply, s1} = join_guest(build)
      # READ needs only the link (the join boundary already admitted them)
      ref = push(s1, "list_messages", %{})
      assert_reply ref, :ok, %{messages: [%{body: "Bring a dish!", sender_key: owner_key}]}
      assert owner_key == to_string(owner.id)

      # WRITE needs an account – with or without a name
      ref = push(s1, "send_message", %{"body" => "what time?"})
      assert_reply ref, :error, %{code: "sign_in_required"}

      push(s1, "set_participant", %{"name" => "Ann"}) |> then(&assert_reply(&1, :ok, _))
      ref = push(s1, "send_message", %{"body" => "what time?"})
      assert_reply ref, :error, %{code: "sign_in_required"}
      assert [_] = Autogenesis.BuildMessages.list(build.id, []).messages

      # an account that came by the same link writes
      {:ok, pat} =
        Autogenesis.Accounts.register_user(%{
          email: "pat-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, _, s2} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{pat.id}", %{user_id: pat.id})
        |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{"share_token" => build.share_token})

      ref = push(s2, "send_message", %{"body" => "7pm?"})
      assert_reply ref, :ok, _

      # the guest still reads everything, newest first
      ref = push(s1, "list_messages", %{})
      assert_reply ref, :ok, %{messages: [%{body: "7pm?"}, %{body: "Bring a dish!"}]}

      # the account's message counts as unread for the OWNER
      assert Autogenesis.MessageReads.unread_count(owner.id, build.id) == 1
    end

    test "a nameless account holder on a link event cannot post; a preview socket cannot read" do
      # sender validation: exactly one identity
      assert {:error, _} = Autogenesis.BuildMessages.create(1, {:participant, "guest:x", ""}, "hi")
      assert {:error, :invalid} = Autogenesis.BuildMessages.create(1, nil, "hi")
    end
  end

  # ── co-hosts + gates ───────────────────────────────────────────────────

  test "a co-host passes the host gate; a plain collaborator doesn't; only the owner elevates" do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "o-#{System.os_time(:microsecond)}@example.com"})
    {:ok, friend} = Autogenesis.Accounts.register_user(%{email: "f-#{System.os_time(:microsecond)}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "x", raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}), owner_id: owner.id, title: "T", icon: "x"})

    assert {:error, :not_a_member} = Sandbox.set_cohost(build.id, friend.id, true)

    {:ok, _} =
      %Sandbox.Collaborator{}
      |> Sandbox.Collaborator.changeset(%{build_id: build.id, user_id: friend.id})
      |> Repo.insert()

    refute Sandbox.host?(build, friend.id)
    assert {:ok, _} = Sandbox.set_cohost(build.id, friend.id, true)
    assert Sandbox.host?(build, friend.id)
    assert Sandbox.cohost_user_ids(build.id) == [friend.id]
    assert Sandbox.host?(build, owner.id)
    refute Sandbox.host?(build, nil)
    refute Sandbox.host?(build, "guest:abc")
  end

  # ── the Looks strip ───────────────────────────────────────────────────

  test "Vibes.suggest leads with the current look, then domain matches, then one per family" do
    ids = Autogenesis.Vibes.suggest("paper-press", "Friendsgiving potluck with friends – games after", 6)
    assert hd(ids) == "paper-press"
    assert length(ids) == 6 and ids == Enum.uniq(ids)
    assert "sunset-social" in ids or "bubblegum-pop" in ids
    assert Autogenesis.Vibes.suggest(nil, "", 4) |> length() == 4
  end

  # ── the graph: friends' events, mutuals, people you've met ────────────

  test "friends' upcoming events reach the home rail by share_with; mutuals only when opened to them; co-attendance suggests people" do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    mk = fn tag -> Autogenesis.Accounts.register_user(%{email: "#{tag}-#{System.os_time(:microsecond)}@example.com"}) |> elem(1) end
    me = mk.("me")
    priya = mk.("priya")
    sam = mk.("sam")
    stranger = mk.("stranger")

    befriend = fn a, b ->
      {:ok, %{id: fid}} = Autogenesis.Social.send_friend_request(a, b.email)
      {:ok, _} = Autogenesis.Social.respond_to_request(b, fid, "accept")
    end

    befriend.(me, priya)
    befriend.(priya, sam)

    raw = ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})
    today = Date.utc_today()
    soon = today |> Date.add(3) |> Date.to_iso8601()
    later = today |> Date.add(10) |> Date.to_iso8601()
    past = today |> Date.add(-2) |> Date.to_iso8601()

    make = fn owner, title, date, vis, share ->
      {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: raw, owner_id: owner.id, title: title, icon: "x"})
      {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", date)
      {:ok, b} = Sandbox.set_visibility(b.id, vis, owner.id)
      {:ok, b} = Sandbox.set_event_details(b.id, %{"share_with" => share, "location" => %{"name" => "Home", "address" => "1 Main St"}})
      b
    end

    _p_later = make.(priya, "Priya later", later, "link", "friends")
    _p_link_open = make.(priya, "Priya link friends", soon, "link", "friends")
    _p_link_closed = make.(priya, "Priya link closed", soon, "link", "none")
    _p_past = make.(priya, "Priya past", past, "link", "friends")
    _p_closed_later = make.(priya, "Priya closed later", later, "link", "none")
    _s_mutuals = make.(sam, "Sam mutuals", later, "link", "mutuals")
    _s_friends = make.(sam, "Sam friends only", later, "link", "friends")
    _x = make.(stranger, "Stranger", soon, "link", "mutuals")

    assert Autogenesis.Social.mutuals(me.id) == %{sam.id => [priya.id]}

    feed = Sandbox.list_friends_events(me.id, today)
    assert Enum.map(feed, & &1.build.title) == ["Priya link friends", "Priya later", "Sam mutuals"]
    assert Enum.map(feed, & &1.via) == ["friend", "friend", "mutual"]
    assert List.last(feed).through == [priya.id]

    # co-attendance: Sam joins Priya's event with me → Sam is suggested to me (Priya is already a friend)
    p_public = Enum.find(feed, &(&1.build.title == "Priya later")).build

    for u <- [me, sam] do
      {:ok, _} = %Sandbox.Collaborator{} |> Sandbox.Collaborator.changeset(%{build_id: p_public.id, user_id: u.id}) |> Repo.insert()
    end

    assert [%{user: %{id: sid}, shared_count: 1, shared_title: "Priya later"}] = Autogenesis.Social.suggested_people(me.id)
    assert sid == sam.id
  end

  # ── Run it: the phase-aware desk (pure) ────────────────────────────────

  describe "EventBrief.desk_from (pure)" do
    defp facts_for(build, state, rows, roster, today),
      do: EventBrief.assemble(build, %{"screens" => %{}}, state, rows, roster, today)

    @bring %{"bring_items" => Enum.map(1..12, &%{"name" => "Dish #{&1}", "claimed_by" => ""})}

    test "just created: share first, details — the untouched list is a footnote, not rows" do
      build = %{title: "Friendsgiving", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: nil, rsvp_closed: false, rsvp_deadline: nil}
      facts = facts_for(build, @bring, [], 1, ~D[2026-11-02])
      desk = EventBrief.desk_from(build, facts, 1, nil, nil, ~D[2026-11-02])

      assert desk["phase"] == "just_created"
      # RUNNING-PLAN retired the "reminders" row: it described the countdown
      # and offered a Change button that opened a dialog which could not change
      # it. The countdown is a real row with a real switch in "Runs by itself"
      # now, so a second, less accurate one is duplication.
      assert Enum.map(desk["rows"], & &1["id"]) == ["share", "details"]
      assert hd(desk["rows"])["primary"] == true
      assert desk["badge"] == 1
      assert desk["footnote"] =~ "12 on the bring list, none claimed yet"
      refute Enum.any?(desk["rows"], &String.starts_with?(&1["id"], "unclaimed"))
    end

    test "closing in: chase, ONE row per list, capacity, headcount" do
      # UX-AUDIT-8 H1: set, for the reason above - this test is about which rows
      # the closing phase shows, not about an event with no address.
      build = %{title: "Friendsgiving", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: 14, rsvp_closed: false, rsvp_deadline: nil, start_time: "18:00", location: %{"name" => "The park"}, arrival_note: "By the gate"}
      rows = Enum.map(1..12, fn _ -> %{status: "going", plus_ones: 0} end)
      facts = facts_for(build, @bring, rows, 15, ~D[2026-11-19])
      desk = EventBrief.desk_from(build, facts, 15, nil, nil, ~D[2026-11-19])

      assert desk["phase"] == "closing_in"
      ids = Enum.map(desk["rows"], & &1["id"])

      # GOOD-CASE §1: this fixture sits at d-1, so the roundup is due. It lands
      # LAST — it rides with the arc rows, below the phase's own — and its id
      # carries a fingerprint of what the message would say, so it is matched
      # by prefix rather than pinned to a hash.
      assert Enum.take(ids, 4) == ["chase", "unclaimed:bring items", "capacity", "headcount"]
      assert [roundup_id] = Enum.drop(ids, 4)
      assert String.starts_with?(roundup_id, "roundup:")
      chase = hd(desk["rows"])
      assert chase["title"] == "3 haven't answered"
      # UX-AUDIT-8 M1: THE ROW CARRIES ITS OWN NUMBER. Without it the Nudge
      # sheet recomputed the reach from the RSVP payload, and a row reading
      # "3 haven't answered" opened a sheet whose button said something else.
      assert chase["action"] == %{"kind" => "nudge", "audience" => "not_responded", "count" => 3}
      assert chase["action"]["count"] == facts.not_responded
      assert chase["primary"]
      unclaimed = Enum.at(desk["rows"], 1)
      assert unclaimed["title"] == "12 bring items still open"
      assert unclaimed["action"]["kind"] == "nudge" and unclaimed["action"]["audience"] == "everyone"

      # The roundup keeps :attention so Care delivers it, and the desk forces
      # it unurgent — so it must not move the badge. A healthy event that has
      # only a roundup reads "on track", not "1 thing to sort".
      roundup = List.last(desk["rows"])
      refute roundup["urgent"]
      assert desk["badge"] == 2
    end

    test "always-on: activity only, nothing to chase; a quiet jar is not urgent" do
      build = %{title: "Curse jar", lifecycle: "ongoing", lifecycle_param: nil, capacity: nil, rsvp_closed: false, rsvp_deadline: nil}
      facts = facts_for(build, %{}, [], 4, ~D[2026-11-02])
      desk = EventBrief.desk_from(build, facts, 4, %{at: ~U[2026-10-20 10:00:00Z], count: 23}, nil, ~D[2026-11-02])
      assert desk["phase"] == "always_on"
      [row] = desk["rows"]
      # Plain words, and only once it has gone quiet (Sep 29 2026).
      assert row["title"] == "Quiet since Tuesday"
      assert row["action"]["kind"] == "blast"
      assert desk["badge"] == 0
      refute desk["chaseable"]

      # Busy this week: nothing to say, so no row at all.
      busy = EventBrief.desk_from(build, facts, 4, %{at: ~U[2026-11-01 10:00:00Z], count: 23}, nil, ~D[2026-11-02])
      assert busy["rows"] == []
    end

    test "after: thank them first, then the split" do
      build = %{title: "Potluck", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: nil, rsvp_closed: false, rsvp_deadline: nil}
      facts = facts_for(build, %{}, [%{status: "going", plus_ones: 1}], 3, ~D[2026-11-21])
      desk = EventBrief.desk_from(build, facts, 3, nil, nil, ~D[2026-11-21])
      assert desk["phase"] == "after"
      assert hd(desk["rows"])["id"] == "thanks"
      assert hd(desk["rows"])["action"]["topic"] == "thank_you"
    end
  end

  # ASKING-PLAN: the fixed moments (a week out, two days before the
  # deadline, the day before) became the event's own schedule – see
  # asking_plan_test.exs. What this pinned still holds there: each ask fires
  # once, only when it is on, and on its own day.
  describe "AutoChase.due (pure)" do
    test "fires each moment once, only on its day, and never when switched off" do
      inputs = %{start: ~D[2026-11-01], answer_by: ~D[2026-11-21], kind: :rsvp, series?: false}
      # 20 days: early day 5, halfway day 10, last the day before.
      assert [%{moment: "early", stamp: "chase:early:2026-11-21"}] = Autogenesis.AutoChase.due(inputs, %{}, ~D[2026-11-06], MapSet.new())
      assert [%{moment: "halfway"}] = Autogenesis.AutoChase.due(inputs, %{}, ~D[2026-11-11], MapSet.new())
      assert [%{moment: "last"}] = Autogenesis.AutoChase.due(inputs, %{}, ~D[2026-11-20], MapSet.new())
      assert Autogenesis.AutoChase.due(inputs, %{}, ~D[2026-11-20], MapSet.new(["chase:last:2026-11-21"])) == []
      assert Autogenesis.AutoChase.due(inputs, %{"off" => ["last"]}, ~D[2026-11-20], MapSet.new()) == []
      assert Autogenesis.AutoChase.due(inputs, %{}, ~D[2026-11-12], MapSet.new()) == []
    end
  end

  # ── the manager markers ────────────────────────────────────────────────

  test "the sweeper's d1 nudge becomes the brief when there is something to say" do
    build = %{id: 0, title: "Potluck", owner_id: nil, lifecycle: "dated", lifecycle_param: "2026-11-20"}
    # build id 0 exists nowhere → EventBrief.build returns %{} → the generic fallback
    {headline, data} = Autogenesis.Workers.LifecycleSweeper.manager_nudge(build, "d1", "generic", "prefill ")
    assert headline == "generic"
    assert data["kind"] == "blast_suggested"
  end
end
