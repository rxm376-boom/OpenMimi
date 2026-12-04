defmodule Autogenesis.UxAudit4M1Test do
  @moduledoc """
  UX-AUDIT-4 M1 — the countdown talks to each person where they stand.

    * going (and checked in): the milestone line, with the street;
    * a maybe or nobody-answered: nothing from the countdown – ASKING-PLAN
      (Sep 25 2026) made their "are you coming?" lines the asks, one
      schedule that fits the event (asking_plan_test.exs);
    * the waitlist: their real place in line, no street;
    * waiting on the host: that they are not confirmed yet, no street;
    * the wrap and its photo ask: the going and the checked-in only;
    * "no spot opened": the morning after the LAST day to anybody still in
      line – a dated event, a several-day one, a series' final round, and
      every other round of a series as its round rolls over.

  Asserted on what each person actually received, because the failure this
  prevents – a waitlisted guest handed the street – only shows there.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Attendance, CheckIns, Collections, Epochs, Repo, Rsvps, Sandbox, Words}
  alias Autogenesis.Workers.LifecycleSweeper

  @new_ids ~w(arc.d7.waitlist arc.d1.waitlist arc.d0.waitlist
              arc.d7.pending arc.d1.pending arc.d0.pending arc.waitlist_closed)

  # ── the words (pure) ──────────────────────────────────────────────────────

  describe "the words" do
    test "every new line is a switchable countdown line with help for each slot, in house style" do
      for id <- @new_ids do
        entry = Words.entry(id)
        assert entry, "#{id} is missing"
        assert entry.row == "arc"
        assert Words.switchable?(id)
        assert Words.check_braces(entry.default, entry.slots) == :ok
        refute entry.default =~ "—"
        refute entry.default =~ ~r/phone|\bapp\b|\bpage\b/i
        refute Map.has_key?(entry, :tail), "#{id} would carry the street as its tail"
        for s <- entry.slots, do: assert(Map.has_key?(Words.slot_help(), s), "#{id}: no help for {#{s}}")
      end
    end

    test "Mimi's own words" do
      t = fn id, vars -> Words.text(nil, id, Map.put(vars, "title", "Supper Club")) end

      # ASKING-PLAN: the undecided's lines are the asks now.
      refute Words.entry("arc.d1.unsure")
      refute Words.entry("arc.d7.unsure")

      assert t.("arc.d1.waitlist", %{"position" => 2}) ==
               "⏰ Supper Club is tomorrow – you're #2 on the waitlist, we'll tell you the moment a spot opens"

      assert t.("arc.d0.waitlist", %{"position" => 1}) =~ "is today – you're still #1 on the waitlist"
      assert t.("arc.d1.pending", %{}) == "⏰ Supper Club is tomorrow – your host hasn't confirmed you yet"

      # UX-AUDIT-6 H1: no more promise nothing kept – the event it opens offers
      # the follow.
      assert t.("arc.waitlist_closed", %{"host" => "Sam"}) ==
               "Sorry – no spot opened for Supper Club this time. Open it to hear about Sam's next one."
    end

    test "no line asks the undecided on the day itself" do
      refute Words.entry("arc.d0.unsure")
    end

    test "the sends are allowed funnel events, and the line has its morning" do
      assert "countdown_sent" in Autogenesis.Funnel.events()
      assert "waitlist_closed_sent" in Autogenesis.Funnel.events()
      assert LifecycleSweeper.slot_minute("waitlist_closed", %{}) == 9 * 60
    end
  end

  describe "when the waitlist doesn't clear (pure)" do
    @fri ~D[2026-10-02]

    test "a one-day event: the morning after" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-10-02"}
      assert LifecycleSweeper.waitlist_closed_day(b, Date.add(@fri, 1)) == @fri
      assert LifecycleSweeper.waitlist_closed_day(b, @fri) == nil
      assert LifecycleSweeper.waitlist_closed_day(b, Date.add(@fri, 2)) == nil
    end

    test "a several-day event: the morning after the LAST day, not the first" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"}
      assert LifecycleSweeper.waitlist_closed_day(b, ~D[2026-10-03]) == nil
      assert LifecycleSweeper.waitlist_closed_day(b, ~D[2026-10-04]) == nil
      assert LifecycleSweeper.waitlist_closed_day(b, ~D[2026-10-05]) == ~D[2026-10-04]
    end

    test "a record never; a running series waits for its rollover" do
      assert LifecycleSweeper.waitlist_closed_day(%{lifecycle: "dated", lifecycle_param: "2026-10-02", retro: true}, ~D[2026-10-03]) == nil
      assert LifecycleSweeper.waitlist_closed_day(%{lifecycle: "recurring", lifecycle_param: "weekly:fri"}, ~D[2026-10-03]) == nil
    end
  end

  # ── against the database ──────────────────────────────────────────────────

  describe "the countdown, by where each person stands" do
    setup :event

    test "the day before: each person their own line, and the street only for the people coming", ctx do
      build = ctx.make.(1, %{})
      LifecycleSweeper.sweep_dated([build], noon())

      assert [going] = messages(build, ctx.going)
      assert going =~ "Supper Club is tomorrow"
      assert going =~ "The Oak Room, 12 Main St"

      # ASKING-PLAN: the undecided hear the asks, on their own schedule – the
      # countdown no longer asks them too.
      for who <- [ctx.maybe, ctx.silent] do
        refute Enum.any?(messages(build, who), &(&1 =~ "Main St"))
        refute Enum.any?(messages(build, who), &(&1 =~ "Supper Club is tomorrow"))
      end

      assert [w1] = messages(build, ctx.wait1)
      assert w1 =~ "you're #1 on the waitlist, we'll tell you the moment a spot opens"
      assert [w2] = messages(build, ctx.wait2)
      assert w2 =~ "you're #2 on the waitlist"

      assert [p] = messages(build, ctx.pending)
      assert p =~ "your host hasn't confirmed you yet"

      for line <- [w1, w2, p], do: refute(line =~ "Main St", "the street reached somebody without a seat")

      assert messages(build, ctx.no) == []
      assert messages(build, ctx.refused) == []
      assert messages(build, ctx.owner) |> Enum.filter(&(&1 =~ "are you coming" or &1 =~ "you're #")) == []

      audiences = funnel(build, "countdown_sent") |> Enum.map(& &1["audience"]) |> Enum.sort()
      assert audiences == ~w(going pending waitlist)
      assert Enum.find(funnel(build, "countdown_sent"), &(&1["audience"] == "waitlist"))["people"] == 2
    end

    test "on the day: the waitlist and the unconfirmed hear where they stand; the undecided hear nothing", ctx do
      build = ctx.make.(0, %{})
      LifecycleSweeper.sweep_dated([build], noon())

      assert [going] = messages(build, ctx.going)
      assert going =~ "Supper Club is today"
      assert going =~ "12 Main St"

      assert [w] = messages(build, ctx.wait1)
      assert w =~ "is today – you're still #1 on the waitlist"
      refute w =~ "Main St"

      assert [p] = messages(build, ctx.pending)
      assert p =~ "is today – your host hasn't confirmed you yet"

      assert messages(build, ctx.maybe) == []
      assert messages(build, ctx.silent) == []
    end

    test "switched off: the waitlist line on its own, and every line with its milestone", ctx do
      build = ctx.make.(1, %{})
      {:ok, _} = Words.set_on(build, "arc.d1.waitlist", false)
      LifecycleSweeper.sweep_dated([build], noon())

      assert messages(build, ctx.wait1) == []
      assert [_] = messages(build, ctx.going)

      other = ctx.make.(1, %{})
      {:ok, _} = Words.set_on(other, "arc.d1", false)
      LifecycleSweeper.sweep_dated([other], noon())

      for who <- [ctx.going, ctx.silent, ctx.wait1, ctx.pending], do: assert(messages(other, who) == [])
    end

    # OWNER RULING, Sep 19 2026 (audit review): the wrap reaches everybody who
    # was part of the event, not only the people an answer or a door recorded
    # as there – on a casual link event nobody taps an answer, so "going and
    # checked-in" was NOBODY and the photo ask vanished from exactly the events
    # it was built for. Somebody invited who did not come still has a reason to
    # open it: this is how the day went. Still out: a "no", anybody removed,
    # and the two groups with their own line about not being in the room (the
    # waitlist, and a request the host never answered).
    test "the wrap reaches everyone who was part of it, and the waitlist hears no spot opened", ctx do
      build = ctx.make.(-1, %{})
      {:ok, _, _} = CheckIns.check_in(build, %{"key" => to_string(ctx.maybe.id)}, "list", to_string(ctx.owner.id))

      LifecycleSweeper.sweep_dated([build], noon())

      assert [g] = messages(build, ctx.going)
      assert g =~ "That's a wrap on Supper Club"
      assert [m] = messages(build, ctx.maybe)
      assert m =~ "That's a wrap on Supper Club", "somebody checked in at the door was there"

      # Invited, never answered – the ruling's whole point.
      assert [s] = messages(build, ctx.silent)
      assert s =~ "That's a wrap on Supper Club"

      # Never in the room, and told so in their own words instead.
      assert messages(build, ctx.pending) == []

      for who <- [ctx.wait1, ctx.wait2] do
        assert [line] = messages(build, who)
        # UX-AUDIT-6 H1: no promise nothing keeps – the event it opens offers
        # the follow.
        assert line =~ "Sorry – no spot opened for Supper Club this time. Open it to hear about"
        refute line =~ "We'll let you know"
        refute line =~ "wrap"
      end

      assert [%{"people" => 2, "kind" => "dated"}] = funnel(build, "waitlist_closed_sent")

      # Once.
      LifecycleSweeper.sweep_dated([Sandbox.get_build!(build.id)], noon())
      assert length(messages(build, ctx.wait1)) == 1
    end

    test "a several-day event: nothing on its last day, the line the morning after it", ctx do
      ends_today = ctx.make.(-2, %{last_day: 0})
      LifecycleSweeper.sweep_dated([ends_today], noon())
      assert messages(ends_today, ctx.wait1) == []

      ended = ctx.make.(-3, %{last_day: -1})
      LifecycleSweeper.sweep_dated([ended], noon())
      assert [line] = messages(ended, ctx.wait1)
      assert line =~ "no spot opened"
    end

    test "the daily line of a several-day event reaches the people coming, not the waitlist", ctx do
      build = ctx.make.(-1, %{last_day: 1, plan: [%{"at" => "#{Date.utc_today()}T09:00:00", "title" => "Hike"}]})
      LifecycleSweeper.sweep_dated([build], noon())

      assert [line] = messages(build, ctx.going)
      assert line =~ "Day 2 of Supper Club – Hike at 9 AM"

      for who <- [ctx.silent, ctx.maybe, ctx.wait1, ctx.pending], do: assert(messages(build, who) == [])
    end

    test "the reveal: the street to the people coming, not the waitlist", ctx do
      # Passed on the real clock (the gate reads it) AND before the swept noon.
      passed =
        [noon(), DateTime.utc_now()]
        |> Enum.min_by(&DateTime.to_unix/1)
        |> DateTime.add(-600)
        |> DateTime.truncate(:second)
        |> DateTime.to_iso8601()
      build = ctx.make.(1, %{reveal_at: passed})
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => ["d1:#{build.lifecycle_param}"]})

      LifecycleSweeper.sweep_dated([build], noon())

      assert [line] = messages(build, ctx.going)
      assert line =~ "The address for Supper Club is up"
      for who <- [ctx.wait1, ctx.silent, ctx.pending], do: assert(messages(build, who) == [])
    end

    test "standing/1 names each group, and an arrival beats every answer", ctx do
      build = ctx.make.(1, %{})
      {:ok, _, _} = CheckIns.check_in(build, %{"key" => to_string(ctx.no.id)}, "list", to_string(ctx.owner.id))

      s = Attendance.standing(build)
      k = &to_string(&1.id)

      assert s.split?
      assert MapSet.member?(s.going, k.(ctx.going))
      assert MapSet.member?(s.going, k.(ctx.no)), "checked in at the door"
      refute MapSet.member?(s.out, k.(ctx.no))
      assert MapSet.member?(s.out, k.(ctx.refused))
      assert s.waitlist == %{k.(ctx.wait1) => 1, k.(ctx.wait2) => 2}
      assert s.pending == MapSet.new([k.(ctx.pending)])
    end
  end

  describe "an event that never asks" do
    setup :event

    test "everybody on it is in: the day-before line with the street, as before", ctx do
      build = ctx.make.(1, %{no_rsvp: true})
      LifecycleSweeper.sweep_dated([build], noon())

      refute Attendance.standing(build).split?
      assert [line] = messages(build, ctx.silent)
      assert line =~ "Supper Club is tomorrow"
      assert line =~ "12 Main St"
    end
  end

  describe "a series" do
    setup :event

    # THE REGULARS SIT DOWN FIRST, AND THE LINE HEARS THE TRUTH (audit review,
    # Sep 19 2026). "No spot opened" used to be sent before `StandingRsvps`
    # seated anybody, so it went out whether or not the new round had room –
    # and on a series with no capacity at all, where there is always room, it
    # was simply untrue. With a seat there, the round's own line is the whole
    # message; the "no spot opened" half is the test below it, under a cap.
    test "a rolled-over round with room tells the people still waiting the round is open", ctx do
      series = ctx.series.(%{})
      waiting(series, ctx.wait1)

      {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

      assert [line] = all_messages(series, ctx.wait1)
      assert line =~ "A new round of Game Night is open"
      refute line =~ "no spot opened"
      assert funnel(series, "waitlist_closed_sent") == []
    end

    test "a rolled-over round the regulars fill says no spot opened", ctx do
      series =
        ctx.series.(%{})
        |> Ecto.Changeset.change(capacity: 1)
        |> Repo.update!()

      waiting(series, ctx.wait1)
      # A regular whose standing yes takes the one seat the round has.
      :ok = Autogenesis.StandingRsvps.set(series, to_string(ctx.going.id), true)

      {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

      assert [line] = all_messages(series, ctx.wait1)
      assert line =~ "Sorry – no spot opened for Game Night this time. Open it to hear about"
      assert [%{"kind" => "round"}] = funnel(series, "waitlist_closed_sent")
    end

    test "switched off, the round's own line still goes", ctx do
      series = ctx.series.(%{})
      waiting(series, ctx.wait1)
      {:ok, _} = Words.set_on(series, "arc.waitlist_closed", false)

      {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

      assert [line] = all_messages(series, ctx.wait1)
      refute line =~ "no spot opened"
      assert line =~ "A new round of Game Night is open"
      assert funnel(series, "waitlist_closed_sent") == []
    end

    test "the final round, which never rolls over, says it the morning after", ctx do
      yesterday = Date.add(Date.utc_today(), -1)
      dow = ~w(mon tue wed thu fri sat sun) |> Enum.at(Date.day_of_week(yesterday) - 1)
      series = ctx.series.(%{cadence: "weekly:#{dow}", ends: yesterday})
      waiting(series, ctx.wait1)

      assert Autogenesis.Occurrence.ended?(series, Date.utc_today())
      assert LifecycleSweeper.waitlist_closed_day(series, Date.utc_today()) == yesterday

      LifecycleSweeper.sweep_dated([series], noon())

      assert Enum.any?(messages(series, ctx.wait1), &(&1 =~ "no spot opened for Game Night"))
      assert [%{"kind" => "series_end"}] = funnel(series, "waitlist_closed_sent")
    end
  end

  # ── fixtures ──────────────────────────────────────────────────────────────

  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  # Everybody on one supper club, each standing somewhere different. `make`
  # opens a fresh event `offset` days from today with them all on it.
  defp event(_ctx) do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    user = fn tag ->
      {:ok, u} =
        Autogenesis.Accounts.register_user(%{
          email: "m1-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      u
    end

    people = Map.new(~w(owner going maybe silent wait1 wait2 pending no refused)a, &{&1, user.(&1)})
    guests = Map.delete(people, :owner)

    make = fn offset, opts ->
      today = Date.utc_today()

      children = if opts[:no_rsvp], do: [], else: [%{"type" => "Rsvp", "title" => "Coming?"}]

      page =
        %{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => children}}}
        |> then(fn p -> if opts[:plan], do: Map.merge(p, %{"agenda" => %{"source" => "plan"}, "state" => %{"plan" => opts[:plan]}}), else: p end)

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "supper club",
          raw_code: Jason.encode!(page),
          owner_id: people.owner.id,
          title: "Supper Club",
          icon: "🍽️"
        })

      last = if is_integer(opts[:last_day]), do: [last_day: Date.to_iso8601(Date.add(today, opts[:last_day]))], else: []
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(today, offset)), last)
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(today)})

      build
      |> Map.get(:id)
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(
        guest_privacy: "open",
        location: %{"name" => "The Oak Room", "address" => "12 Main St"},
        reveal_at: opts[:reveal_at]
      )
      |> Repo.update!()

      for {_, u} <- guests, do: Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: u.id, cohost: false})

      unless opts[:no_rsvp] do
        answer(build, people.going, "going", nil)
        answer(build, people.maybe, "maybe", nil)
        answer(build, people.pending, "going", "pending")
        answer(build, people.no, "no", nil)
        answer(build, people.refused, "going", "declined")
        waiting(build, people.wait1)
        waiting(build, people.wait2)
      end

      Sandbox.get_build!(build.id)
    end

    series = fn opts ->
      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "game night",
          raw_code:
            Jason.encode!(%{
              "initial_screen" => "home",
              "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "title" => "In?"}]}}
            }),
          owner_id: people.owner.id,
          title: "Game Night",
          icon: "🎲"
        })

      {:ok, _} = Sandbox.set_lifecycle(build.id, "recurring", opts[:cadence] || "weekly:fri")

      if opts[:ends] do
        # The final round has to have existed: the series was made a while ago.
        Repo.update_all(from(b in Sandbox.Build, where: b.id == ^build.id),
          set: [lifecycle_end: Date.to_iso8601(opts[:ends]), inserted_at: DateTime.add(DateTime.utc_now(:second), -30 * 86_400)]
        )
      end

      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})
      Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: people.wait1.id, cohost: false})
      Sandbox.get_build!(build.id)
    end

    Map.merge(people, %{make: make, series: series})
  end

  defp answer(build, user, status, approval) do
    Repo.insert!(%Sandbox.Rsvp{build_id: build.id, member_key: to_string(user.id), status: status, approval: approval})
  end

  defp waiting(build, user) do
    :ok =
      Collections.insert(build.id, Rsvps.platform_waitlist(), %{
        "id" => "w#{System.unique_integer([:positive])}",
        "customer_token" => to_string(user.id),
        "created_by" => user.id,
        "name" => "Waiting"
      })
  end

  defp messages(build, user) do
    Repo.all(
      from d in "notification_deliveries",
        where: d.build_id == ^build.id and d.user_id == ^user.id and d.topic == "app",
        select: d.message
    )
  end

  # The round's notice goes out through `HostNotify.user`, as "lifecycle".
  defp all_messages(build, user) do
    Repo.all(from d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^user.id, select: d.message)
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end
end
