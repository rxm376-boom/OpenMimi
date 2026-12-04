defmodule Autogenesis.UxAuditFactsTest do
  @moduledoc """
  UX-AUDIT (Sep 18 2026) — the facts a guest was never told.

    * H1 — `$context.event.when`: the start time, finally on the page, as ONE
      server-composed line (date + time + cadence) every surface reads.
    * M4 — `$context.event.locked_line` / `reveal_at`: WHY the address is held
      and what unlocks it; and the reveal itself unlocks open pages and tells
      the people the gate admits.
    * M3 — the day-before and day-of reminders say WHERE, split by who may
      read the street: the admitted get it with the arrival note, everybody
      else the place name.

  The split is asserted on the deliveries each person actually received,
  because the failure it prevents — the street in a message to somebody the
  gate does not admit — only shows up there.
  """
  use ExUnit.Case

  # UX-AUDIT-2 M1: every send now waits for its slot on the owner's clock
  # (10 AM, 9 AM on the day, noon for the wrap), so a sweep run at the real
  # clock sends nothing before breakfast. The sweep is run at midday UTC –
  # the owner here has no zone and no offset, so that is their midday too.
  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  import Ecto.Query

  alias Autogenesis.{EventContext, GuestPrivacy, Repo, Rsvps, Sandbox, ShareCopy}
  alias Autogenesis.Workers.LifecycleSweeper

  # Everything here may touch the database (the projection reads the join
  # link's rung), so every test runs shared rather than only the ones below.
  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # ── H1: the when line (pure) ──────────────────────────────────────────────

  describe "ShareCopy.when_phrase/2" do
    test "a dated event reads the day and the time together" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-10-10", start_time: "19:00", end_time: "22:30"}
      assert ShareCopy.when_phrase(b) == "Saturday, Oct 10 · 7–10:30 PM"
    end

    test "no time yet is just the day, and no date yet is just the time" do
      assert ShareCopy.when_phrase(%{lifecycle: "dated", lifecycle_param: "2026-10-10"}) == "Saturday, Oct 10"
      assert ShareCopy.when_phrase(%{lifecycle: "tbd", start_time: "19:00"}) == "Date to be picked · 7 PM"
    end

    test "a series says its cadence and when the next one is" do
      b = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", start_time: "18:30"}
      phrase = ShareCopy.when_phrase(b, ~D[2026-10-05])
      assert phrase == "Every Thursday · 6:30 PM · next Thu, Oct 8"
    end

    # A `goal` read as "By Saturday, Oct 31" here, and that arm went with the
    # shape (UX-AUDIT-9, Sep 20 2026). What is left is the rule that matters:
    # an event with nothing declared says NOTHING rather than guessing.
    test "nothing declared is empty, and a retired shape is nothing declared" do
      assert ShareCopy.when_phrase(%{}) == ""
      assert ShareCopy.when_phrase(%{lifecycle: "goal", lifecycle_param: "2026-10-31"}) == ""
    end

    test "the page and an action read the same line" do
      b = %Sandbox.Build{id: 1, lifecycle: "dated", lifecycle_param: "2026-10-10", start_time: "19:00", guest_privacy: "open"}
      assert EventContext.for_build(b, "7")["when"] == "Saturday, Oct 10 · 7 PM"
      assert AutogenesisWeb.ChannelSerializers.details_map(b)["when_phrase"] == "Saturday, Oct 10 · 7 PM"
    end
  end

  # ── M4: the held-back address, in words ───────────────────────────────────

  describe "locked_line" do
    test "an admitted viewer has no line; a gated one is told what unlocks it" do
      open = %Sandbox.Build{id: 1, guest_privacy: "open"}
      assert EventContext.for_build(open, "7")["locked_line"] == ""

      rsvp = %Sandbox.Build{id: 1, guest_privacy: "rsvp"}
      c = EventContext.for_build(rsvp, nil)
      assert c["locked"] == "rsvp"
      assert c["locked_line"] == "The address shows once you answer."
    end

    test "a pending reveal reports `reveal`, not the level – even on an open event" do
      later = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()
      b = %Sandbox.Build{id: 1, guest_privacy: "open", reveal_at: later}
      c = EventContext.for_build(b, nil)

      assert c["locked"] == "reveal"
      assert c["reveal_at"] == later
      assert c["locked_line"] =~ "closer to the time"
    end
  end

  # ── M3 + M4 against the database ──────────────────────────────────────────

  describe "who may read the street" do
    setup :event

    test "address_keys follows the gate: all when open, the answered when rsvp, nobody before a reveal",
         %{build: build, going: going, silent: silent} do
      assert GuestPrivacy.address_keys(%{build | guest_privacy: "open"}) == :all

      keys = GuestPrivacy.address_keys(build)
      assert MapSet.member?(keys, to_string(going.id))
      refute MapSet.member?(keys, to_string(silent.id))

      later = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()
      assert GuestPrivacy.address_keys(%{build | reveal_at: later}) == MapSet.new()
    end

    # UX-AUDIT-4 M1: somebody who never answered is never handed the street –
    # the reminder with the place is for the people coming. ASKING-PLAN: and
    # the countdown no longer asks them anything either; the asks do, on their
    # own schedule, and somebody who had the event today for tomorrow was
    # asked by the invitation itself (`AskSchedule`: a runway of a day asks
    # nobody).
    test "the day-before reminder: the street for the admitted, nothing for the unanswered",
         %{build: build, going: going, silent: silent} do
      LifecycleSweeper.sweep_dated([build], noon())

      [to_going] = messages(build, going)

      assert to_going =~ "is tomorrow"
      assert to_going =~ "The Bell, 12 Harbour Street"
      assert to_going =~ "Side door, code 4417"

      assert messages(build, silent) == [], "the countdown spoke to somebody who never answered"
    end

    test "an open event: the street to the people coming, not to the unanswered",
         %{build: build, going: going, silent: silent} do
      build = build |> Ecto.Changeset.change(guest_privacy: "open") |> Repo.update!()
      LifecycleSweeper.sweep_dated([build], noon())

      [to_going] = messages(build, going)
      assert to_going =~ "12 Harbour Street"

      refute Enum.any?(messages(build, silent), &(&1 =~ "Harbour Street"))
    end

    test "the reveal unlocks once: the admitted hear it with the street, it is stamped, and it does not repeat",
         %{build: build, going: going, silent: silent} do
      # Passed on the real clock (the gate reads it) AND before the swept noon
      # – it was the real clock alone, so after 12:10 UTC the sweep's noon was
      # before the reveal and the test failed for the time of day.
      passed =
        [noon(), DateTime.utc_now()]
        |> Enum.min_by(&DateTime.to_unix/1)
        |> DateTime.add(-600)
        |> DateTime.truncate(:second)
      build = build |> Ecto.Changeset.change(reveal_at: DateTime.to_iso8601(passed)) |> Repo.update!()
      # Stamp the countdown so only the reveal can speak.
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => ["d1:#{build.lifecycle_param}"]})

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      LifecycleSweeper.sweep_dated([build], noon())

      assert_received {:details_changed, _}
      assert [line] = messages(build, going)
      assert line =~ "The address for"
      assert line =~ "12 Harbour Street"
      assert messages(build, silent) == []

      %{"keys" => keys} = Sandbox.Store.get_raw(build.id, "lifecycle_fired", nil)
      assert "reveal:" <> DateTime.to_iso8601(passed) in keys

      LifecycleSweeper.sweep_dated([Sandbox.get_build!(build.id)], noon())
      assert length(messages(build, going)) == 1
    end
  end

  # A dated event tomorrow, at a place with a street, gated on answering; one
  # guest who answered and one who did not. Both are members, so notify_all
  # reaches both as accounts and the deliveries are readable per person.
  defp event(_ctx) do
    user = fn tag ->
      {:ok, u} =
        Autogenesis.Accounts.register_user(%{
          email: "uxfacts-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      u
    end

    owner = user.("owner")
    going = user.("going")
    silent = user.("silent")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "ux facts",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Quiz night",
        icon: "🎈"
      })

    tomorrow = Date.utc_today() |> Date.add(1) |> Date.to_iso8601()
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", tomorrow)
    Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})

    build =
      build.id
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(
        guest_privacy: "rsvp",
        start_time: "19:00",
        location: %{"name" => "The Bell", "address" => "12 Harbour Street"},
        arrival_note: "Side door, code 4417"
      )
      |> Repo.update!()

    for u <- [going, silent] do
      Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: u.id, cohost: false})
    end

    {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})

    {:ok, build: build, going: going, silent: silent}
  end

  defp messages(build, user) do
    Repo.all(
      from d in "notification_deliveries",
        where: d.build_id == ^build.id and d.user_id == ^user.id and d.topic == "app",
        select: d.message
    )
  end
end
