defmodule Autogenesis.FactChangeTest do
  @moduledoc """
  TIME-SHAPE-PLAN §1/§3: one change to an event's platform facts, whichever
  door it came through — what it means, what it refuses, and what a one-day
  event becoming a series does to its first day.
  """
  use ExUnit.Case

  alias Autogenesis.{Epochs, FactChange, Repo, Rsvps, Sandbox, ShapeChange}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "facts-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw =
      ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
        ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false}]}}})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner", icon: "🍝"})

    %{build: build, owner: owner, today: Date.utc_today()}
  end

  defp dated(build, days_from_today) do
    day = Date.utc_today() |> Date.add(days_from_today) |> Date.to_iso8601()
    {:ok, b} = Sandbox.set_lifecycle(build.id, "dated", day)
    {b, day}
  end

  describe "normalize/3" do
    test "a day means what the shape says: a series' next meeting, a dated event's date", %{build: build, today: today} do
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:sat")
      future = today |> Date.add(9) |> Date.to_iso8601()
      assert {:ok, %{"next_date" => ^future}} = FactChange.normalize(series, %{"date" => future}, today)

      # A third arm read a `goal`'s deadline, and went with the shape
      # (UX-AUDIT-9, Sep 20 2026). A dated event's day is just its date.
      {b, _} = dated(build, 1)
      assert {:ok, %{"date" => ^future}} = FactChange.normalize(b, %{"date" => future}, today)
    end

    test "keeps only what changes, and refuses moving a day that already happened", %{build: build, today: today} do
      {b, day} = dated(build, -3)
      assert {:ok, change} = FactChange.normalize(b, %{"date" => day, "capacity" => "12"}, today)
      assert change == %{"capacity" => 12}

      later = today |> Date.add(5) |> Date.to_iso8601()
      assert {:error, msg} = FactChange.normalize(b, %{"date" => later}, today)
      assert msg =~ "already happened"
      refute msg =~ "—"
    end

    test "bad values come back as product copy", %{build: build, today: today} do
      {b, _} = dated(build, 4)
      assert {:error, "That isn't a time."} = FactChange.normalize(b, %{"start_time" => "7pm"}, today)
      assert {:error, _} = FactChange.normalize(b, %{"cadence" => "weekly:thu"}, today)
      assert {:ok, %{"cost" => 15}} = FactChange.normalize(b, %{"cost" => "$15"}, today)
    end

    # BOTH OF THESE HAVE TO START FROM `recurring` NOW, and that is a fact
    # about the vocabulary rather than about the tests. With `goal` and
    # `ongoing` gone (UX-AUDIT-9, Sep 20 2026) only three shapes are left, and
    # every target reachable FROM `dated` is claimed by an earlier clause of
    # `classify/3`: tbd is `:clone` when it is over and `:group` when it is
    # not, and recurring is `:in_place`. So neither the `:fresh` arm nor the
    # final `:clone` fallback can be reached from a dated event at all — they
    # are `recurring`'s, which has no in-place move of its own.
    test "a different occasion is a copy, not a change", %{build: build, today: today} do
      {b, _} = dated(build, -2)
      assert {:clone, "tbd"} = FactChange.normalize(b, %{"shape" => "tbd"}, today)

      # Somebody answered, so this is no longer an event being made.
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:sat")
      {:ok, _} = Rsvps.set(series.id, "guest-1", %{"status" => "going"})
      series = Sandbox.get_build!(series.id)
      refute ShapeChange.fresh?(series)
      assert {:clone, "dated"} = FactChange.normalize(series, %{"shape" => "dated"}, today)
    end

    test "a fresh event can still take any shape", %{build: build, today: today} do
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:sat")
      assert ShapeChange.fresh?(series)
      assert :fresh = ShapeChange.classify(series, "dated", today)

      # The day after the series' own next meeting: always ahead, and never
      # the meeting itself – a move to the day it already is changes nothing
      # (`check/4` answers :same), which is what "today + 6" is on a Sunday.
      day =
        series
        |> Autogenesis.Occurrence.next_iso(today)
        |> Date.from_iso8601!()
        |> Date.add(1)
        |> Date.to_iso8601()

      # The day inside the shape (the app's form)…
      assert {:ok, %{"shape" => %{"to" => "dated", "date" => ^day}}} =
               FactChange.normalize(series, %{"shape" => %{"to" => "dated", "date" => day}}, today)

      # …and LOOSE beside it, which is how Ask Mimi's flat card
      # (`[[change: shape=dated; date=…]]`) and the edit box send it. On a
      # recurring event `reroute/2` used to rename that date to `next_date`
      # before the shape could fold it in, so a request that named the day
      # came back "Pick the day." (fixed Sep 27 2026).
      assert {:ok, %{"shape" => %{"to" => "dated", "date" => ^day}} = change} =
               FactChange.normalize(series, %{"shape" => "dated", "date" => day}, today)

      refute Map.has_key?(change, "next_date")

      assert {:ok, %{"shape" => %{"to" => "dated", "date" => ^day}}} =
               FactChange.normalize(series, %{"shape" => %{"to" => "dated"}, "date" => day}, today)

      # A loose day with no shape is still the series' next meeting.
      assert {:ok, %{"next_date" => ^day}} = FactChange.normalize(series, %{"date" => day}, today)
    end

    # A SHAPE THE PLATFORM NO LONGER HAS IS REFUSED IN WORDS, not crashed on
    # and not quietly accepted (UX-AUDIT-9, Sep 20 2026). `ongoing` sat in
    # `ShapeChange.@shapes` for three days after `log` went with no
    # `check_param/4` clause of its own, so a fresh event asked to become one
    # classified `:fresh` and then raised on a missing function clause.
    test "a retired shape is refused rather than reached", %{build: build, today: today} do
      {b, _} = dated(build, 6)

      for gone <- ~w(goal ongoing) do
        assert :clone = ShapeChange.classify(b, gone, today)
        assert {:error, msg} = FactChange.normalize(b, %{"shape" => gone}, today)
        assert is_binary(msg)
      end
    end
  end

  describe "apply/4" do
    test "a new place is a new address", %{build: build, owner: owner} do
      {b, _} = dated(build, 5)
      {:ok, b} = Sandbox.set_event_details(b.id, %{"location" => %{"name" => "Sam's", "address" => "1 Old St"}})

      {:ok, change} = FactChange.normalize(b, %{"place" => "Rosa's"})
      {:ok, updated, _info} = FactChange.apply(b, change, owner.id)
      assert updated.location["name"] == "Rosa's"
      refute Map.has_key?(updated.location, "address")
    end

    test "one day to a regular thing, after the day: the day becomes round 1", %{build: build, owner: owner, today: today} do
      {b, day} = dated(build, -2)
      {:ok, _} = Rsvps.set(b.id, "guest-1", %{"status" => "going"})

      {:ok, change} = FactChange.normalize(b, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:mon"}}, today)
      {:ok, updated, info} = FactChange.apply(b, change, owner.id, today: today)

      assert updated.lifecycle == "recurring"
      assert updated.lifecycle_param == "weekly:mon"
      assert info["round_closed"] == day
      # Rounds without the model (owner, Oct 2 2026; walk Journeys 12 and
      # 16): the platform keeps what a round resets, so no page rewrite is
      # asked for – the host's page stays as it is.
      assert info["page"] == nil

      # The round is a platform fact: indexed on the day it was, its answers
      # kept with it, and the new round starts with nobody answered.
      assert Epochs.total(b.id) == 1
      assert [%{"date" => ^day, "round" => 1}] = Epochs.list_snapshots(b.id)
      assert Rsvps.get(b.id, "guest-1") == nil
      assert %{"rows" => [_]} = Sandbox.Store.get_raw(b.id, "epoch:rsvps:#{day}", nil)
    end

    test "one day to a regular thing, before the day: the host's day stays the first one", %{build: build, owner: owner, today: today} do
      {b, day} = dated(build, 3)
      # A cadence that would not land on the day by itself.
      other = Enum.find(Autogenesis.Cadence.dows(), fn dow -> "weekly:" <> dow != ShapeChange.default_cadence(b) end)

      {:ok, change} = FactChange.normalize(b, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:" <> other}}, today)
      {:ok, updated, info} = FactChange.apply(b, change, owner.id, today: today)

      assert updated.next_date == day
      assert info["round_closed"] == nil
      assert Epochs.total(b.id) == 0
    end

    test "a series that already ended can be extended", %{build: build, owner: owner, today: today} do
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:sat")
      ended = today |> Date.add(-1) |> Date.to_iso8601()
      {:ok, series} = Repo.update(Sandbox.Build.lifecycle_changeset(series, %{lifecycle: "recurring", lifecycle_param: "weekly:sat", lifecycle_end: ended}))

      later = today |> Date.add(60) |> Date.to_iso8601()
      assert {:ok, %{"ends_on" => ^later} = change} = FactChange.normalize(series, %{"ends_on" => later}, today)
      {:ok, updated, _} = FactChange.apply(series, change, owner.id, today: today)
      assert updated.lifecycle_end == later

      assert {:ok, %{"ends_on" => ""} = clear} = FactChange.normalize(updated, %{"ends_on" => ""}, today)
      {:ok, cleared, _} = FactChange.apply(updated, clear, owner.id, today: today)
      assert cleared.lifecycle_end == nil
    end
  end

  test "describe/2 gives every door the same words, with en dashes only", %{build: build} do
    {b, _} = dated(build, 4)
    lines = FactChange.describe(b, %{"capacity" => 20, "visibility" => "private"})
    assert [%{"label" => "Spots", "from" => "No limit", "to" => "20"}, %{"label" => "Who can get in", "to" => "Invite only"}] = lines

    confirm = FactChange.confirm(b, %{"shape" => %{"to" => "recurring", "cadence" => "monthly:3"}})
    assert confirm["title"] =~ "Make it repeat"
    refute inspect(confirm) =~ "—"
  end
end
