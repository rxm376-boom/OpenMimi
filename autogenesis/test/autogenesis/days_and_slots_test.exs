defmodule Autogenesis.DaysAndSlotsTest do
  @moduledoc """
  DAYS-AND-SLOTS-PLAN (Sep 29 2026).

  §A – each day of a several-day event counted where the HOST chose: a day's
  own door (check-in per day, "who came" still once each), a day's own limit
  (refused past it, waiting for a day, let in on that day), memories filed by
  day, and a trip that is quietly one day asked about.

  §B – a claim is a commitment: several lists, a time on each item, an
  appointment board read as a list with no pointer, and each person reminded
  shortly before their own time.

  §C – stock read off the checkout's own declaration. §D – the pointer rule
  (a pulse whose lists left the page stops being read).
  """
  use ExUnit.Case

  alias Autogenesis.{
    Archive,
    CheckIns,
    Claims,
    ClaimsRepair,
    ClaimsValidator,
    Commitments,
    DayCapacity,
    MessageTimes,
    PerDay,
    Pointers,
    Repo,
    Rsvps,
    Sandbox,
    Stock,
    Watchers
  }

  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "days-slots-#{tag}-#{unique()}@example.com"})
    u
  end

  defp key(u), do: to_string(u.id)

  defp page(children, extra \\ %{}) do
    Jason.encode!(
      Map.merge(
        %{"initial_screen" => "home", "state" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => children}}},
        extra
      )
    )
  end

  # A Fri–Sun weekend: `first` the first day (default today, so the door and
  # the reminders are "now"), three days long.
  defp weekend(owner, opts \\ []) do
    first = Keyword.get(opts, :first, Date.utc_today())
    days = Keyword.get(opts, :days, 3)
    rsvp = Keyword.get(opts, :rsvp, %{"type" => "Rsvp", "days" => true})

    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "a weekend",
        raw_code: page([rsvp], Keyword.get(opts, :extra, %{})),
        owner_id: owner.id,
        title: "Lake Weekend"
      })

    {:ok, _} =
      Sandbox.set_lifecycle(b.id, "dated", Date.to_iso8601(first), last_day: Date.to_iso8601(Date.add(first, days - 1)))

    Sandbox.get_build!(b.id)
  end

  defp set(build, details) do
    {:ok, _} = Sandbox.set_event_details(build.id, details)
    Sandbox.get_build!(build.id)
  end

  defp socket(build, u), do: %Phoenix.Socket{assigns: %{user_id: u && u.id, build_id: build.id}}
  defp call(event, params, build, u), do: BuildChannel.handle_in(event, params, socket(build, u)) |> elem(1)

  # ══ §A the per-day choices ══════════════════════════════════════════════

  describe "PerDay – the host's choices, per day number" do
    test "normalize keeps what is set, drops what is not, refuses what cannot be" do
      assert {:ok, %{"2" => %{"door" => true, "capacity" => 40}}} =
               PerDay.normalize(%{"2" => %{"door" => true, "capacity" => "40"}, "3" => %{"door" => false}})

      assert {:ok, %{}} = PerDay.normalize(nil)
      assert {:error, _} = PerDay.normalize(%{"0" => %{"door" => true}})
      assert {:error, _} = PerDay.normalize(%{"99" => %{"door" => true}})
      assert {:error, _} = PerDay.normalize(%{"1" => %{"capacity" => -3}})
    end

    test "written through details, read only inside the span, silent on one day" do
      owner = user("o")
      b = weekend(owner) |> set(%{"per_day" => %{"2" => %{"capacity" => 30}, "3" => %{"door" => true}}})

      assert PerDay.capacities(b) == %{2 => 30}
      assert PerDay.door_days(b) == [3]

      # A span shortened by mistake ignores day 3 and loses nothing.
      {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", b.lifecycle_param, last_day: Date.to_iso8601(Date.add(Date.from_iso8601!(b.lifecycle_param), 1)))
      short = Sandbox.get_build!(b.id)
      assert PerDay.door_days(short) == []
      assert short.per_day["3"] == %{"door" => true}

      assert {:error, _} = Sandbox.set_event_details(b.id, %{"per_day" => %{"1" => %{"capacity" => "lots"}}})
    end
  end

  # ══ §A1 the door, per day ═══════════════════════════════════════════════

  describe "check-in, per day" do
    test "a counted day is its own door; who came stays once each" do
      owner = user("o")
      guest = user("g")
      today = Date.utc_today()
      # Today is day 2 of the weekend; the host counts days 1 and 2.
      b = weekend(owner, first: Date.add(today, -1)) |> set(%{"check_in" => true, "per_day" => %{"1" => %{"door" => true}, "2" => %{"door" => true}}})
      :ok = Sandbox.add_member(b, guest.id, "invite")
      {:ok, _} = Rsvps.set(b.id, key(guest), %{"status" => "going"})

      assert CheckIns.door_day(b, today) == 2
      assert CheckIns.valid_day(b, 1) == 1
      assert CheckIns.valid_day(b, 3) == nil

      person = %{"key" => key(guest), "plus_ones" => 0}
      assert {:ok, _, :new} = CheckIns.check_in(b, person, "list", "host", nil, 1)
      assert {:ok, _, :new} = CheckIns.check_in(b, person, "list", "host", nil, 2)
      # The same day twice is still "already here".
      assert {:ok, _, :already} = CheckIns.check_in(b, person, "list", "host", nil, 2)

      assert length(CheckIns.rows(b.id)) == 2
      assert length(CheckIns.list(b.id)) == 1
      assert CheckIns.keys(b.id) == [key(guest)]

      payload = CheckIns.host_payload(b, 1)
      assert payload["day"] == 1
      assert Enum.map(payload["days"], & &1["n"]) == [1, 2]
      assert Enum.all?(payload["days"], &(&1["here"] == 1))
    end

    test "the channel refuses a day the door does not count, and records the one it does" do
      owner = user("o")
      guest = user("g")
      b = weekend(owner) |> set(%{"check_in" => true, "per_day" => %{"3" => %{"door" => true}}})
      :ok = Sandbox.add_member(b, guest.id, "invite")
      {:ok, _} = Rsvps.set(b.id, key(guest), %{"status" => "going"})

      assert {:error, %{code: "day"}} = call("check_in_member", %{"member_key" => key(guest), "day" => 2}, b, owner)
      assert {:ok, %{"check_in" => %{"day" => 3}}} = call("check_in_member", %{"member_key" => key(guest), "day" => 3}, b, owner)
      assert [%{day: 3}] = CheckIns.rows(b.id)
    end

    test "an event with one door is exactly what it was" do
      owner = user("o")
      b = weekend(owner) |> set(%{"check_in" => true})
      assert CheckIns.door_day(b) == 0
      assert CheckIns.host_payload(b)["days"] == []
    end
  end

  # ══ §A2 a day's own limit ═══════════════════════════════════════════════

  describe "a day's own limit" do
    test "only while the RSVP asks which days; refuses the days an answer ADDS" do
      owner = user("o")
      a = user("a")
      c = user("c")
      b = weekend(owner, first: Date.add(Date.utc_today(), 20)) |> set(%{"per_day" => %{"2" => %{"capacity" => 1}}})
      ast = Jason.decode!(b.raw_code)

      assert DayCapacity.limits(b, ast) == %{2 => 1}
      {:ok, _} = Rsvps.set(b.id, key(a), %{"status" => "going", "days" => [2]})

      assert DayCapacity.full_days(b, ast, key(c), [1, 2], 1) == [2]
      assert DayCapacity.full_days(b, ast, key(c), [1], 1) == []
      # The person already holding Saturday keeps it.
      assert DayCapacity.full_days(b, ast, key(a), [2], 1) == []
      assert DayCapacity.full_message(b, [2]) =~ "is full"

      # Without "Which days?" the limit is kept and not in force.
      plain = weekend(owner, rsvp: %{"type" => "Rsvp"}) |> set(%{"per_day" => %{"2" => %{"capacity" => 1}}})
      assert DayCapacity.limits(plain, Jason.decode!(plain.raw_code)) == %{}
      assert PerDay.capacities(plain) == %{2 => 1}
    end

    test "the write refuses a full day; waiting for it, then let in on it" do
      owner = user("o")
      a = user("a")
      c = user("c")
      b = weekend(owner, first: Date.add(Date.utc_today(), 20)) |> set(%{"per_day" => %{"2" => %{"capacity" => 1}}})
      ast = Jason.decode!(b.raw_code)
      for u <- [a, c], do: :ok = Sandbox.add_member(b, u.id, "invite")

      {:ok, _} = Rsvps.set(b.id, key(a), %{"status" => "going", "days" => [2]})

      ctx = %{build_id: b.id}

      assert {:error, %{code: "day_full", days: [2]}} =
               BuildChannel.write_rsvp(ctx, b, key(c), %{"status" => "going", "days" => [1, 2]}, key(c), false)

      # Going Friday, waiting for Saturday.
      assert {:ok, _} = BuildChannel.write_rsvp(ctx, b, key(c), %{"status" => "going", "days" => [1]}, key(c), false)
      coll = Rsvps.waitlist_collection(ast)
      Autogenesis.Collections.insert(b.id, coll, %{"id" => "w1", "name" => "C", "customer_token" => key(c), "days" => [2]})

      # Nothing has room: nobody can be let in.
      assert DayCapacity.admissible(b, ast, Rsvps.waitlist_rows(b.id, coll)) == nil

      # Editing their answer keeps them waiting for Saturday.
      refute Rsvps.settle_waitlist(b.id, ast, key(c), "going", [1], 3)
      assert %{"days" => [2]} = Rsvps.waiting_row(b.id, ast, key(c))

      # Saturday frees up; Mimi's "Let them in" gives them Saturday.
      {:ok, _} = Rsvps.set(b.id, key(a), %{"status" => "going", "days" => [1]})
      assert [%{"n" => 2, "waiting" => 1}] = DayCapacity.openings(b, ast)
      assert {:ok, summary} = Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{})
      assert summary =~ "for "
      assert Rsvps.get(b.id, key(c)).days == [1, 2]
      assert Rsvps.waiting_row(b.id, ast, key(c)) == nil
    end

    test "the desk says where each limited day stands and when a day has room again" do
      facts = %{
        spots_left: nil,
        waiting: 2,
        day_openings: [%{"n" => 2, "label" => "Sat 4", "left" => 1, "waiting" => 2}]
      }

      row = Watchers.seat_opened(facts, %{rsvp_closed: false}, Date.utc_today())
      assert row.title == "Sat 4: 1 spot open · 2 waiting"
      assert row.proposal.verb == "admit_next"
    end
  end

  # ══ §A3 memories by day ═════════════════════════════════════════════════

  describe "memories by day" do
    test "filed by the day the picture was added, first day for early ones, after for late ones" do
      owner = user("o")
      first = ~D[2031-10-03]
      b = weekend(owner, first: first)
      span = {first, Date.add(first, 2)}

      assert Archive.media_day(b, "2031-10-04T15:00:00Z", span) == 2
      assert Archive.media_day(b, "2031-10-01T15:00:00Z", span) == 1
      assert Archive.media_day(b, "2031-10-09T15:00:00Z", span) == "after"
      assert Archive.media_day(b, nil, span) == nil
    end
  end

  # ══ §A4 a trip that is quietly one day ═════════════════════════════════

  describe "the one-day trip question" do
    test "asked of a trip with no last day, before it starts; 'no' becomes Add the last day" do
      owner = user("o")
      {:ok, b} = Sandbox.create_build(%{prompt: "trip", raw_code: page([]), owner_id: owner.id, title: "Big Sur"})
      facts = %{archetype: "trip", lifecycle: "dated", last_day: nil, days_to_go: 5, title: "Big Sur"}

      assert %{id: "check:one_day", proposal: %{check: "one_day"}} = Watchers.one_day_trip(facts, b, Date.utc_today())
      assert nil == Watchers.one_day_trip(%{facts | archetype: "gathering"}, b, Date.utc_today())
      assert nil == Watchers.one_day_trip(%{facts | last_day: ~D[2031-10-05]}, b, Date.utc_today())

      {:ok, _} = Autogenesis.HostCheck.record(b.id, "one_day", "no")
      assert %{proposal: %{kind: :details, section: "when"}} = Watchers.one_day_trip(facts, b, Date.utc_today())

      {:ok, _} = Autogenesis.HostCheck.record(b.id, "one_day", "yes")
      assert nil == Watchers.one_day_trip(facts, b, Date.utc_today())
    end
  end

  # ══ §B commitments ══════════════════════════════════════════════════════

  @shifts %{
    "source" => "shifts",
    "item" => "title",
    "holder" => "name",
    "holder_key" => "who",
    "at" => "starts_at"
  }

  describe "several lists, a time on each item, and boards" do
    test "specs reads a map, a list, and every appointment board" do
      board = %{"type" => "SlotBoard", "data_source" => "$state.slots", "who_key" => "who"}
      bring = %{"source" => "dishes", "item" => "label", "holder" => "by"}

      ast = %{"claims" => [@shifts, bring], "screens" => %{"home" => %{"type" => "Page", "children" => [board]}}}

      assert Enum.map(Claims.specs(ast), & &1.source) == ["shifts", "dishes", "slots"]
      assert Claims.spec(ast).source == "shifts"
      assert %{board: true, holder_key: "who", at: "at", available: "available"} = Claims.spec_for(ast, "slots")
      assert Claims.declared?(ast)
      refute Claims.declared?(%{"screens" => %{"home" => board}})
    end

    test "an item's time is read; a booked board slot is claimed; a passed item is not open" do
      spec = hd(Claims.declared_specs(%{"claims" => @shifts}))

      items =
        Claims.parse_items(
          [
            %{"title" => "Greeter", "name" => "Ana", "who" => "7", "starts_at" => "2031-10-04T14:00"},
            %{"title" => "Tidy-up", "name" => "", "who" => "", "starts_at" => "2031-10-04T17:30"}
          ],
          [],
          spec
        )

      assert [%{at: ~N[2031-10-04 14:00:00], claimed?: true, list: "shifts"}, %{claimed?: false}] = items
      assert Commitments.phrase(hd(items)) == "Greeter at 2 PM"

      board = hd(Claims.board_specs(%{"ui" => %{"type" => "SlotBoard", "data_source" => "$state.slots"}}))
      [slot] = Claims.parse_items([%{"label" => "4:00", "available" => false, "name" => ""}], [], board)
      assert slot.claimed?

      past = %{item: "x", claimed?: false, past?: true}
      assert Claims.open([past, %{item: "y", claimed?: false}]) |> Enum.map(& &1.item) == ["y"]
    end

    test "the validator checks each list of a list and refuses two naming one source" do
      assert :ok = ClaimsValidator.validate(%{"claims" => [@shifts], "state" => %{"shifts" => []}})

      assert {:error, errs} =
               ClaimsValidator.validate(%{"claims" => [@shifts, @shifts], "state" => %{"shifts" => []}})

      assert Enum.any?(errs, &(&1 =~ "two lists both name"))

      assert {:error, [err]} = ClaimsValidator.validate(%{"claims" => [%{"source" => "nope", "holder" => "n"}], "state" => %{}})
      assert err =~ "claims[0]"
    end

    test "the repair declares a board's who from its book action, and never overwrites a list" do
      ast = %{
        "claims" => [@shifts],
        "actions" => %{
          "take" => %{"type" => "array_update", "target" => "slots", "update_payload" => %{"available" => false, "name" => "$context.caller_name", "who" => "$context.caller_id"}}
        },
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "SlotBoard", "data_source" => "$state.slots", "book_action" => "take"}]}},
        "state" => %{"shifts" => [], "slots" => []}
      }

      repaired = ClaimsRepair.repair(ast)
      assert is_list(repaired["claims"])
      assert [%{"who_key" => "who"}] = repaired["screens"]["home"]["children"]
    end

    test "prune drops one orphaned list of several, and a pulse whose lists left the page" do
      ast = %{
        "claims" => [@shifts, %{"source" => "dishes", "holder" => "by"}],
        "pulse" => "$state.shift_count shifts filled",
        "derived_keys" => %{"shift_count" => %{"source" => "shifts", "op" => "count"}},
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "List", "data_source" => "$state.dishes"}]}}
      }

      {pruned, dropped} = Pointers.prune(ast)
      assert [%{"source" => "dishes"}] = pruned["claims"]
      refute Map.has_key?(pruned, "pulse")
      assert "pulse" in Enum.map(dropped, &elem(&1, 0))

      # The shifts come back on the page: the pulse is live again.
      drawn = put_in(ast, ["screens", "home", "children"], [%{"type" => "List", "data_source" => "$state.shifts"}, %{"type" => "List", "data_source" => "$state.dishes"}])
      {kept, []} = Pointers.prune(drawn)
      assert kept["pulse"] == ast["pulse"]
    end
  end

  describe "each person's own reminder" do
    test "due_soon: only the people whose own time is inside the lead, once per time" do
      items = [
        %{item: "Greeter", at: ~N[2031-10-04 14:00:00], people: [%{name: "Ana", key: "7"}, %{name: "Bo", key: "8"}]},
        %{item: "Tidy-up", at: ~N[2031-10-04 17:00:00], people: [%{name: "Ana", key: "7"}]},
        %{item: "Doors", at: ~N[2031-10-04 13:00:00], people: [%{name: "Cy", key: "9"}]},
        %{item: "Named only", at: ~N[2031-10-04 14:00:00], people: [%{name: "Dee", key: nil}]}
      ]

      due = Commitments.due_soon(items, ~N[2031-10-04 13:10:00], 60)
      assert Enum.map(due, &{&1.key, &1.lines}) == [{"7", ["you're on Greeter"]}, {"8", ["you're on Greeter"]}]

      assert Commitments.soon_message(%{title: "Fair", id: nil}, hd(due)) == "Coming up at 2 PM: you're on Greeter."
    end

    test "a day's reminder names only that day's timed items" do
      facts = %{
        claims: [
          %{item: "Saturday shift", at: ~N[2031-10-04 10:00:00], people: [%{name: "Ana", key: "7"}]},
          %{item: "Sunday shift", at: ~N[2031-10-05 10:00:00], people: [%{name: "Ana", key: "7"}]},
          %{item: "Ice", people: [%{name: "Ana", key: "7"}]}
        ]
      }

      [ana] = Commitments.people(facts, ~D[2031-10-04])
      assert ana.lines == ["you're on Saturday shift at 10 AM and Ice"]
    end

    test "the lead is the host's, 15 minutes to 12 hours" do
      owner = user("o")
      b = weekend(owner)
      assert MessageTimes.lead(MessageTimes.get(b.id)) == 60
      assert {:ok, _} = MessageTimes.set_line(b, "arc.soon", {:lead, 30})
      assert MessageTimes.lead(MessageTimes.get(b.id)) == 30
      assert MessageTimes.when_label(b, "arc.soon") == "30 minutes before their own time"
      assert {:error, _} = MessageTimes.set_line(b, "arc.soon", {:lead, 5})
      assert {:error, _} = MessageTimes.set_line(b, "arc.soon", {:at, Date.utc_today(), 600})
    end
  end

  # ══ §C stock ════════════════════════════════════════════════════════════

  describe "stock, read off the checkout" do
    test "what is gone, what is low, and how much went" do
      ast = %{
        "actions" => %{
          "buy" => %{
            "type" => "sequence",
            "steps" => [%{"type" => "checkout", "cart" => "$local.cart", "stock" => "items", "stock_field" => "qty_left", "record_to" => "orders"}]
          }
        }
      }

      state = %{
        "items" => [%{"id" => "a", "name" => "Brownies", "qty_left" => 0}, %{"id" => "b", "name" => "Lemon bars", "qty_left" => 2}, %{"id" => "c", "name" => "Cookies", "qty_left" => 30}],
        "orders" => [%{"lines" => [%{"qty" => 3}, %{"qty" => 1}]}, %{"lines" => [%{"qty" => 2}]}]
      }

      s = Stock.summary(ast, state, nil)
      assert s.sold_out == ["Brownies"]
      assert [%{item: "Lemon bars", left: 2}] = s.low
      assert Stock.line(s) == "Brownies sold out · Lemon bars 2 left"
      assert Stock.sold_line(s) == "Sold 6 across 2 orders"
      assert Stock.summary(%{"actions" => %{}}, state, nil) == nil
    end
  end
end
