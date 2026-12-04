defmodule Autogenesis.DayMoveTest do
  @moduledoc """
  UX-AUDIT-5 M2 (accepted Sep 19 2026) – a moved date keeps everyone's yes.

  Every case runs the REAL writes (`Sandbox.set_when/2`, `set_event_details`,
  `BuildChannel.write_rsvp/6`, `Rsvps.set/4`) and reads back through the real
  readers (`DayMove.unconfirmed_keys/1`, `Rsvps.payload/5`, the desk, the
  notice). Each "marks" case has a mirrored case that must NOT mark: a time
  tweak on the same day, a day moved and moved back, a write carrying no
  status.

  THE SECOND BOUNDARY. `status_at` and `day_moved_at` are `:utc_datetime`
  (whole seconds), and the rule is "answered BEFORE the move". An answer and a
  move in the same wall second compare equal, which reads as "answered since".
  So every test that answers and then moves sleeps past the second in between
  (`Process.sleep(1_050)`), and every re-answer after a move does the same.
  """
  use ExUnit.Case

  alias Autogenesis.{Announce, DayMove, EventBrief, Participants, Repo, Rsvps, Sandbox, Words}
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    tag = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "dm-owner-#{tag}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "day move",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Supper Club"
      })

    day = Date.utc_today() |> Date.add(12)
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(day))
    build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(start_time: "19:00", visibility: "link") |> Repo.update!()

    people =
      for {name, status} <- [{"Ana", "going"}, {"Bo", "maybe"}, {"Cy", "no"}], into: %{} do
        token = "dm-#{String.downcase(name)}-#{tag}"
        {:ok, _} = Participants.upsert(build.id, token, %{"name" => name, "email" => "#{String.downcase(name)}-#{tag}@example.com"})
        {:ok, _} = Rsvps.set(build.id, token, %{"status" => status})
        {name, token}
      end

    # The answers above and any move below must fall in different seconds
    # (see the moduledoc).
    Process.sleep(1_050)

    {:ok, build: Sandbox.get_build!(build.id), owner: owner, day: day, ana: people["Ana"], bo: people["Bo"], cy: people["Cy"]}
  end

  defp move_day(build, date), do: Sandbox.set_when(build.id, %{"date" => Date.to_iso8601(date)})

  defp guest_answer(build, key, status) do
    BuildChannel.write_rsvp(%{identity: key, user_id: nil, surface: "internal"}, Sandbox.get_build!(build.id), key, %{"status" => status}, key, false)
  end

  defp host_answer(build, owner, key, status) do
    BuildChannel.write_rsvp(
      %{identity: owner.id, user_id: owner.id, surface: "internal"},
      Sandbox.get_build!(build.id),
      key,
      %{"status" => status},
      to_string(owner.id),
      true
    )
  end

  describe "what the move marks" do
    test "moving the day marks the going and the maybe – not the no – and drops nobody",
         %{build: build, day: day, ana: ana, bo: bo, cy: cy} do
      before_counts = Rsvps.counts(build.id)

      assert {:ok, moved} = move_day(build, Date.add(day, 1))
      assert %DateTime{} = moved.day_moved_at

      assert Enum.sort(DayMove.unconfirmed_keys(build.id)) == Enum.sort([ana, bo])
      refute cy in DayMove.unconfirmed_keys(build.id)

      # Nobody is dropped: the headcount is what it was.
      assert Rsvps.counts(build.id) == before_counts
      assert Rsvps.counts(build.id).going == 1
    end

    test "a time tweak on the same day marks nobody (the mirror of the case above)", %{build: build} do
      assert {:ok, changed} = Sandbox.set_event_details(build.id, %{"start_time" => "19:30"})
      # The notice still has something to say – the time moved…
      assert changed.revision > build.revision
      # …but nobody's day did.
      assert changed.day_moved_at == nil
      assert DayMove.unconfirmed_keys(build.id) == []
    end

    test "moving the day and moving it back marks nobody – nobody was ever told a different day",
         %{build: build, day: day} do
      assert {:ok, %{day_moved_at: %DateTime{}}} = move_day(build, Date.add(day, 1))
      assert {:ok, back} = move_day(Sandbox.get_build!(build.id), day)

      assert back.day_moved_at == nil
      assert DayMove.unconfirmed_keys(build.id) == []
      assert Announce.diff(back) == nil
    end

    test "on a several-day event, stretching the span is a move", %{build: build, day: day, ana: ana} do
      {:ok, _} = Sandbox.set_when(build.id, %{"ends_on" => Date.to_iso8601(Date.add(day, 2))})
      # That was already a move (one day became three): tell them, then wait.
      {:ok, _} = Announce.send_notice(Sandbox.get_build!(build.id))
      Process.sleep(1_050)
      {:ok, _} = guest_answer(build, ana, "going")
      refute ana in DayMove.unconfirmed_keys(build.id)
      Process.sleep(1_050)

      {:ok, stretched} = Sandbox.set_when(build.id, %{"ends_on" => Date.to_iso8601(Date.add(day, 3))})
      assert %DateTime{} = stretched.day_moved_at
      assert ana in DayMove.unconfirmed_keys(build.id)
    end
  end

  describe "what clears it" do
    test "the guest answering again – any answer – clears their mark; a write with no status does not",
         %{build: build, day: day, ana: ana, bo: bo} do
      {:ok, _} = move_day(build, Date.add(day, 1))
      Process.sleep(1_050)

      # Negative control: answering a question (no status) is not re-confirming.
      {:ok, _} = Rsvps.set(build.id, ana, %{"answers" => %{}})
      assert ana in DayMove.unconfirmed_keys(build.id)

      assert {:ok, %{status: "going"}} = guest_answer(build, ana, "going")
      refute ana in DayMove.unconfirmed_keys(build.id)

      # A Can't clears it too – and takes them out of the headcount honestly.
      assert {:ok, %{status: "no"}} = guest_answer(build, bo, "no")
      assert DayMove.unconfirmed_keys(build.id) == []
    end

    test "a host answering for someone clears their mark", %{build: build, owner: owner, day: day, bo: bo} do
      {:ok, _} = move_day(build, Date.add(day, 1))
      Process.sleep(1_050)

      assert {:ok, _} = host_answer(build, owner, bo, "going")
      refute bo in DayMove.unconfirmed_keys(build.id)
      assert Rsvps.get(build.id, bo).set_by == to_string(owner.id)
    end
  end

  describe "the notice" do
    test "a moved day asks \"Still coming on …?\" instead of \"still stands\", and the email carries the buttons",
         %{build: build, day: day, ana: ana} do
      new_day = Date.add(day, 1)
      {:ok, moved} = move_day(build, new_day)

      draft = Announce.draft(moved)
      assert draft =~ "Still coming on #{Announce.long_date(new_day)}?"
      refute draft =~ "still stands"
      assert Announce.moves_day?(moved)

      assert {:ok, _} = Announce.send_notice(moved)

      ana_email = Participants.get(build.id, ana).email
      assert_received {:email, %{to: [{_, ^ana_email}]} = sent}
      assert sent.text_body =~ "Still coming on"
      assert sent.text_body =~ "answer=going"
      assert sent.text_body =~ "answer=no"
    end

    test "a time-only notice keeps \"your answer still stands\" and no buttons (the mirror)",
         %{build: build, ana: ana} do
      {:ok, changed} = Sandbox.set_event_details(build.id, %{"start_time" => "19:30"})

      assert Announce.draft(changed) =~ "your answer still stands"
      refute Announce.moves_day?(changed)

      assert {:ok, _} = Announce.send_notice(changed)
      ana_email = Participants.get(build.id, ana).email
      assert_received {:email, %{to: [{_, ^ana_email}]} = sent}
      refute sent.text_body =~ "answer=going"
    end

    test "the question is the host's to change, and the notice uses their words", %{build: build, day: day} do
      {:ok, _} = Words.set(build, "announce.change.still_coming", "Can you still do {date}?")
      {:ok, moved} = move_day(build, Date.add(day, 1))
      assert Announce.draft(moved) =~ "Can you still do #{Announce.long_date(Date.add(day, 1))}?"
    end
  end

  describe "what the host and the guest see" do
    test "the desk: \"N still coming · M haven't said since the move\", only once the notice has gone",
         %{build: build, owner: owner, day: day, ana: ana} do
      {:ok, _} = move_day(build, Date.add(day, 1))

      # Told nobody yet: the notice row is what the host needs, not this one.
      pending = EventBrief.desk(build.id, viewer: owner.id)
      assert pending["rows"] != []
      refute Enum.any?(pending["rows"], &(&1["id"] == "moved"))

      {:ok, _} = Announce.send_notice(Sandbox.get_build!(build.id))
      desk = EventBrief.desk(build.id, viewer: owner.id)
      row = Enum.find(desk["rows"], &(&1["id"] == "moved"))
      assert row["title"] == "0 still coming · 2 haven't said since the move"
      assert row["action"] == %{"kind" => "nudge", "audience" => "unconfirmed", "topic" => "moved"}

      Process.sleep(1_050)
      {:ok, _} = guest_answer(build, ana, "going")
      row = Enum.find(EventBrief.desk(build.id, viewer: owner.id)["rows"], &(&1["id"] == "moved"))
      assert row["title"] == "1 still coming · 1 hasn't said since the move"
    end

    test "the RSVP payload: the guest's own mark and the question; the host's list of who",
         %{build: build, owner: owner, day: day, ana: ana, cy: cy} do
      {:ok, moved} = move_day(build, Date.add(day, 1))

      mine = Rsvps.payload(moved, [], ana)
      assert mine["mine"]["before_move"] == true
      assert mine["moved"]["question"] == "Still coming on #{Announce.long_date(Date.add(day, 1))}?"

      assert Rsvps.payload(moved, [], cy)["mine"]["before_move"] == false

      # The host sees who; a guest sees only the question and their own mark.
      host_view = Autogenesis.GuestPrivacy.gate_rsvp(Rsvps.payload(moved, [], to_string(owner.id)), moved, to_string(owner.id))
      assert host_view["moved"]["unconfirmed"] == 2
      assert ana in host_view["moved"]["keys"]

      guest_view = Autogenesis.GuestPrivacy.gate_rsvp(mine, moved, ana)
      assert Map.keys(guest_view["moved"]) |> Enum.sort() == ["day", "question"]
      assert guest_view["mine"]["before_move"] == true
    end

    test "telemetry: the move with its count, the notice that asks, each re-answer by answer and door",
         %{build: build, owner: owner, day: day, ana: ana, bo: bo} do
      {:ok, moved} = move_day(build, Date.add(day, 1))
      {:ok, _} = Announce.send_notice(moved)
      Process.sleep(1_050)
      {:ok, _} = guest_answer(build, ana, "going")
      {:ok, _} = host_answer(build, owner, bo, "no")

      import Ecto.Query

      rows =
        Repo.all(
          from f in "funnel_events",
            where: f.build_id == ^build.id and f.event in ["day_moved", "day_move_told", "day_move_reconfirmed"],
            select: {f.event, f.props}
        )

      assert [%{"unconfirmed" => 2}] = for({"day_moved", p} <- rows, do: p)
      assert [%{"unconfirmed" => 2}] = for({"day_move_told", p} <- rows, do: p)

      assert Enum.sort_by(for({"day_move_reconfirmed", p} <- rows, do: Map.take(p, ~w(answer was door by_host))), & &1["answer"]) == [
               %{"answer" => "going", "was" => "going", "door" => "page", "by_host" => false},
               %{"answer" => "no", "was" => "maybe", "door" => "host", "by_host" => true}
             ]
    end

    test "unconfirmed is a send audience the composer and the Nudge accept" do
      assert Rsvps.blast_audience("unconfirmed") == {:ok, "unconfirmed"}
      assert "unconfirmed" in Rsvps.audiences()
    end
  end
  # WALK (Sep 23 2026): the desk said "9 people still have the old details"
  # of a guest who first opened the event after the move.
  describe "who still has the old details" do
    test "a guest who joins after the move is not counted as holding them", %{build: build, day: day} do
      assert {:ok, _} = move_day(build, Date.add(day, 1))
      before = Announce.pending(Sandbox.get_build!(build.id))
      assert before.count == 3

      Process.sleep(1_050)
      {:ok, _} = Participants.upsert(build.id, "dm-late-#{System.os_time(:microsecond)}", %{"name" => "Hal", "email" => "hal-#{System.os_time(:microsecond)}@example.com"})

      after_join = Announce.pending(Sandbox.get_build!(build.id))
      assert after_join.everyone == 4
      assert after_join.count == 3
      assert after_join.line == "3 people"

      c = Autogenesis.Watchers.announce(%{announce: after_join}, build, Date.utc_today())
      assert c.title =~ "3 people still have the old details"
    end

    test "moved and moved back closes the gap, so the next move opens a new one", %{build: build, day: day} do
      assert {:ok, _} = move_day(build, Date.add(day, 1))
      assert {:ok, _} = move_day(build, day)
      Process.sleep(1_050)
      {:ok, _} = Participants.upsert(build.id, "dm-mid-#{System.os_time(:microsecond)}", %{"name" => "Mo", "email" => "mo-#{System.os_time(:microsecond)}@example.com"})
      Process.sleep(1_050)

      assert {:ok, _} = move_day(build, Date.add(day, 2))
      # Mo joined before THIS move, so Mo is holding the old date too.
      assert Announce.pending(Sandbox.get_build!(build.id)).count == 4
    end

    test "nobody left holding them, nothing on the desk" do
      pending = %{id: "announce:x", changes: ["date"], draft: "Change of plan", count: 0, everyone: 2}
      assert Autogenesis.Watchers.announce(%{announce: pending}, %{}, Date.utc_today()) == nil
    end
  end
end
