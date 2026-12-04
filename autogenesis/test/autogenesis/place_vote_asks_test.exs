defmodule Autogenesis.PlaceVoteAsksTest do
  @moduledoc """
  THE PLACE VOTE, DESIGNED AFTER THE DATE VOTE (owner, Sep 25 2026: "make
  place poll designed after date poll. should be similar mechanisms").

  What these pin:

    * the looks and slots – the date vote's four looks ("cards" is its
      calendar) and its three slots, in the one table the prompt, the repair
      and the validator read;
    * Mimi asks whoever hasn't voted on the place, on the date vote's rule,
      in the place's own lines – and on a day the event's own ask goes too,
      somebody owed both gets ONE message;
    * "haven't voted" is per vote: the date vote's ask never reaches somebody
      only for the place, and the other way round;
    * the desk has the date vote's two rows: the vote, and who hasn't voted
      with a Nudge and when Mimi asks them next.

  Not async: the sweep reads the application's clock and the Store.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{AskSchedule, AutoChase, Collections, ComponentReference, EventBrief, NudgeDrafter, PlaceVote, Repo, Rsvps, Sandbox, Watchers, Words}
  alias Autogenesis.Workers.LifecycleSweeper

  # ── the looks ─────────────────────────────────────────────────────────────

  describe "the looks and slots" do
    test "the date vote's four looks and three slots, in the one table" do
      assert ComponentReference.presets_for("PlaceVote") == ~w(list cards poster compact)
      assert ComponentReference.default_preset("PlaceVote") == "list"
      assert ComponentReference.slots_for("PlaceVote") == ComponentReference.slots_for("DatePoll")
      assert ComponentReference.part_contract_block() =~ "PlaceVote"
    end

    test "a slot takes display blocks, and nothing a guest taps" do
      ok = %{"type" => "PlaceVote", "collection" => "place_votes", "preset" => "cards", "slots" => %{"header" => [%{"type" => "Text", "content" => "Pick one"}]}}
      assert Autogenesis.PartSlotValidator.validate(%{"ui" => ok}) == :ok

      tap = put_in(ok, ["slots", "footer"], [%{"type" => "Button", "label" => "Vote"}])
      assert {:error, [_ | _]} = Autogenesis.PartSlotValidator.validate(%{"ui" => tap})
    end
  end

  # ── the schedule ──────────────────────────────────────────────────────────

  describe "the place's asks" do
    setup :event

    test "run from the day guests had it to the event's own answer-by", ctx do
      build = ctx.make.(20, 5, rsvp: true)
      today = Date.utc_today()

      assert %{kind: :place, start: start, answer_by: by} = AskSchedule.place_inputs(build, today)
      assert start == Date.add(today, -5)
      assert by == Date.add(today, 20)

      # The same answer-by as the event's own ask, so the days are the same days.
      rsvp = AskSchedule.inputs(build, today)
      assert Enum.map(AskSchedule.plan(rsvp), & &1.date) == Enum.map(AskSchedule.plan(AskSchedule.place_inputs(build, today)), & &1.date)
    end

    test "count from the day the vote landed when that is later", ctx do
      build = ctx.make.(20, 10, rsvp: true)
      :ok = AutoChase.mark_place_since(build.id, Date.utc_today())
      assert %{start: start} = AskSchedule.place_inputs(build, Date.utc_today())
      assert start == Date.utc_today()
    end

    test "none once the place is set", ctx do
      build = ctx.make.(20, 5, rsvp: true)
      build |> Ecto.Changeset.change(location: %{"name" => "The Bell"}) |> Repo.update!()
      assert AskSchedule.place_inputs(Sandbox.get_build!(build.id), Date.utc_today()) == nil
    end

    test "stamps and lines of their own" do
      inputs = %{start: ~D[2026-11-01], answer_by: ~D[2026-11-22]}
      assert AutoChase.stamp(%{moment: "last", kind: :place}, inputs) == "chase:place_last:2026-11-22"
      assert AutoChase.parse_stamp("chase:place_last:2026-11-22") == {"last", :place}
      assert AutoChase.words_id("early", :place) == "ask.place.early"
    end

    test "every place ask is a voiced, switchable line of the countdown, in house style" do
      for id <- ~w(ask.place.early ask.place.halfway ask.place.last) do
        entry = Words.entry(id)
        assert entry.row == "arc"
        assert Words.switchable?(id) and Words.voiced?(id)
        assert Words.check_braces(entry.default, entry.slots) == :ok
        refute entry.default =~ "—"
        refute entry.default =~ ~r/phone|\bapp\b|\bpage\b/i
      end

      assert Words.text(nil, "ask.place.last", %{"title" => "Reunion", "closes" => "it's tomorrow"}) ==
               "Last call to vote on where we go for Reunion – it's tomorrow."
    end

    test "the words sheet shows them only while the group picks the place, under their own heading", ctx do
      build = ctx.make.(20, 5, rsvp: true)
      groups = Words.for_row(build, "arc") |> Map.new(&{&1["id"], &1["group"]})
      assert groups["ask.place.early"] == "To people who haven't voted on the place"

      plain = ctx.make.(20, 5, rsvp: true, place: false)
      refute Map.has_key?(Words.for_row(plain, "arc") |> Map.new(&{&1["id"], &1["group"]}), "ask.place.early")
    end

    test "the host's switch for a moment is the place's switch too", ctx do
      build = ctx.make.(20, 5, rsvp: true)
      {:ok, _} = AutoChase.set(build, %{"off" => ["early"]})
      refute Words.on?(build, "ask.place.early")
      assert Words.on?(build, "ask.place.last")
    end

    test "the asks sheet says the place is asked on the same days; an event with only the place shows the place's", ctx do
      both = ctx.make.(20, 5, rsvp: true)
      assert %{"kind" => "rsvp", "place" => true} = AskSchedule.sheet(both, Date.utc_today())

      only = ctx.make.(20, 5, rsvp: false)
      assert %{"kind" => "place", "place" => false} = AskSchedule.sheet(only, Date.utc_today())
    end
  end

  # ── the send ──────────────────────────────────────────────────────────────

  describe "the asks go out" do
    setup :event

    test "one message for somebody owed both; the place's line alone for somebody only owed that", ctx do
      # 21-day runway, today is the last call's day.
      build = ctx.make.(1, 20, rsvp: true)
      voted(build, ctx.voter)

      LifecycleSweeper.sweep_dated([build], noon())

      # Hasn't answered, hasn't voted on the place: ONE message, both asks.
      assert [both] = asks(build, ctx.silent)
      assert both =~ "Last call for Reunion – it's tomorrow. Are you coming?"
      assert both =~ "Last call to vote on where we go for Reunion – it's tomorrow."

      # Going, but hasn't voted on the place: the place's ask alone.
      assert [place] = asks(build, ctx.going)
      assert place =~ "Last call to vote on where we go for Reunion"
      refute place =~ "Are you coming?"

      # Going and voted: nothing asked.
      assert asks(build, ctx.voter) == []

      kinds = funnel(build, "ask_sent") |> Enum.map(&{&1["kind"], &1["reached"]}) |> Enum.sort()
      assert kinds == [{"place", 2}, {"rsvp", 1}]
      assert [%{"joined" => 1}] = funnel(build, "ask_joined")

      today = Date.to_iso8601(Date.add(Date.utc_today(), 1))
      assert "chase:last:#{today}" in fired(build) and "chase:place_last:#{today}" in fired(build)

      # One send each against the cap, however many asks the message held.
      assert %{"sends" => sends} = Sandbox.Store.get_raw(build.id, "auto_chase_sent", nil)
      assert length(sends[to_string(ctx.silent.id)]) == 1

      # Once.
      LifecycleSweeper.sweep_dated([build], noon())
      assert length(asks(build, ctx.silent)) == 1
    end

    test "an event with only the place asks for the place", ctx do
      build = ctx.make.(1, 20, rsvp: false)
      LifecycleSweeper.sweep_dated([build], noon())

      assert [line] = asks(build, ctx.silent)
      assert line =~ "Last call to vote on where we go for Reunion"
      assert [%{"kind" => "place"}] = funnel(build, "ask_sent")
    end

    test "a place ask the host stopped from Coming up does not go – the event's own still does", ctx do
      build = ctx.make.(1, 20, rsvp: true)
      stamp = "chase:place_last:#{Date.to_iso8601(Date.add(Date.utc_today(), 1))}"
      assert [%{key: ^stamp, audience: audience}] = Enum.filter(LifecycleSweeper.upcoming(build, Date.utc_today(), 2), &(&1.key == stamp))
      assert audience =~ "one message with the ask above"

      {:ok, _} = Autogenesis.Intents.stop(build, stamp, %{job: "chase", title: "An ask"}, ctx.owner.id)
      LifecycleSweeper.sweep_dated([build], noon())

      assert [line] = asks(build, ctx.silent)
      refute line =~ "where we go"
      assert asks(build, ctx.going) == []
    end

    test "a guest on the link is their whole key, in both votes – never the one voter \"guest\"" do
      assert Autogenesis.Scheduling.voter_of(%{"voter_key" => "guest:ab-12:2026-10-03"}) == "guest:ab-12"
      assert Autogenesis.Scheduling.voter_of(%{"voter_key" => "guest:ab-12:2026-10-03/2026-10-05"}) == "guest:ab-12"
      assert Autogenesis.Scheduling.voter_of(%{"voter_key" => "42:2026-10-03"}) == "42"
      assert PlaceVote.member_of(%{"voter_key" => "guest:ab-12:vote"}) == "guest:ab-12"
      assert PlaceVote.member_of(%{"voter_key" => "guest:ab-12:suggest:blue-bottle"}) == "guest:ab-12"
      assert PlaceVote.member_of(%{"voter_key" => "42:vote"}) == "42"
      assert PlaceVote.member_of(%{"voter_key" => "vote"}) == nil
    end

    test "haven't voted is per vote", ctx do
      build = ctx.make.(10, 5, rsvp: true)
      voted(build, ctx.voter)

      refute to_string(ctx.voter.id) in Rsvps.not_voted_place_keys(build.id)
      assert to_string(ctx.going.id) in Rsvps.not_voted_place_keys(build.id)
      # No day is being picked: the date vote's ask reaches nobody.
      assert Rsvps.not_picked_day_keys(build.id) == []
    end
  end

  # ── the desk ──────────────────────────────────────────────────────────────

  describe "the desk" do
    setup :event

    test "two rows, as the date vote has: the vote, and who hasn't voted with a Nudge" do
      st =
        PlaceVote.standings_of(
          [%{"id" => "a", "kind" => "option", "place" => "Blue Bottle"}, %{"kind" => "vote", "option" => "a", "voter_key" => "1:vote"}],
          "place_votes"
        )
        |> Map.merge(%{not_voted: 3, asking_next: ~D[2026-11-04]})

      assert [vote, chase] = Watchers.place_vote(%{place_vote: st, days_to_go: 10}, %{}, Date.utc_today())
      assert vote.proposal.kind == :open_place_vote
      assert chase.title == "3 haven't voted on the place"
      assert chase.detail =~ "Mimi asks them next on"
      assert %{kind: :nudge, audience: "not_voted_place", count: 3} = chase.proposal

      # Everybody voted: the vote's row alone.
      assert [_] = Watchers.place_vote(%{place_vote: %{st | not_voted: 0}, days_to_go: 10}, %{}, Date.utc_today())
    end

    test "the Nudge opens the composer on exactly them, with the place's own line", ctx do
      build = ctx.make.(10, 5, rsvp: true)
      desk = EventBrief.desk(build.id, today: Date.utc_today())
      row = Enum.find(desk["rows"], &(&1["id"] == "place_vote_chase"))

      assert %{"kind" => "nudge", "audience" => "not_voted_place", "count" => n} = row["action"]
      assert n >= 2
      assert NudgeDrafter.wording(build, row["action"], nil) =~ "where to go for Reunion"
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  # A reunion whose group picks the place. `make.(days_out, days_had, opts)`:
  # `rsvp:` whether the page carries the RSVP too, `place: false` for one
  # with no place vote. Guests: `going` (going, not voted on the place),
  # `voter` (going, voted), `silent` (no answer, no vote).
  defp event(_ctx) do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    user = fn tag ->
      {:ok, u} = Autogenesis.Accounts.register_user(%{email: "pv-asks-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      u
    end

    owner = user.("owner")
    going = user.("going")
    voter = user.("voter")
    silent = user.("silent")

    make = fn days_out, days_had, opts ->
      place? = Keyword.get(opts, :place, true)

      children =
        [if(Keyword.get(opts, :rsvp), do: %{"type" => "Rsvp", "title" => "In?"}), if(place?, do: %{"type" => "PlaceVote", "collection" => "place_votes"})]
        |> Enum.reject(&is_nil/1)

      raw = Jason.encode!(%{"initial_screen" => "home", "state" => %{"place_votes" => []}, "actions" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => children}}})
      {:ok, build} = Sandbox.create_build(%{prompt: "reunion", raw_code: raw, owner_id: owner.id, title: "Reunion", icon: "🎈"})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days_out) |> Date.to_iso8601())
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})
      Sandbox.Store.put_quiet(build.id, "auto_chase", %{"had" => Date.to_iso8601(Date.add(Date.utc_today(), -days_had))})

      build =
        build.id
        |> Sandbox.get_build!()
        |> Ecto.Changeset.change(guest_privacy: "rsvp", start_time: "19:00", place_vote: place?)
        |> Repo.update!()

      for u <- [going, voter, silent], do: Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: u.id, cohost: false})
      {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, to_string(voter.id), %{"status" => "going"})

      if place? do
        :ok = Collections.insert(build.id, "place_votes", %{"id" => "opt-a", "kind" => "option", "place" => "Blue Bottle", "voter_key" => "#{owner.id}:suggest:blue-bottle", "name" => "Host"})
      end

      Sandbox.get_build!(build.id)
    end

    {:ok, make: make, owner: owner, going: going, voter: voter, silent: silent}
  end

  defp voted(build, user) do
    :ok = Collections.insert(build.id, "place_votes", %{"id" => "vote-#{user.id}", "kind" => "vote", "option" => "opt-a", "voter_key" => "#{user.id}:vote", "name" => "V"})
  end

  # The asks a guest got (not the countdown's own lines).
  defp asks(build, user) do
    Repo.all(from d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^user.id and d.topic == "app", select: d.message)
    |> Enum.filter(&(&1 =~ "Last call" or &1 =~ "where we go" or &1 =~ "Are you coming"))
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end

  defp fired(build) do
    case Sandbox.Store.get_raw(build.id, "lifecycle_fired", nil) do
      %{"keys" => keys} -> keys
      _ -> []
    end
  end
end
