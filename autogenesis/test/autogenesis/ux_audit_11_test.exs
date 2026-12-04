defmodule Autogenesis.UxAudit11Test do
  @moduledoc """
  UX-AUDIT-11 (Sep 24 2026): the series rounds (M1), the one count behind
  "Waiting on you" (M2), the morning brief for every host (M3), Preview's
  "You hit your number" (L2) and Ask Mimi's people count (L6). H3 is in
  `answers_test.exs`, beside the answers it is about.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Care, EventBrief, Jobs, OpenDecisions, Plan, Repo, Rsvps, Sandbox, Watchers}
  alias Autogenesis.Workers.{HostBrief, LifecycleSweeper}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "potluck", raw_code: raw, owner_id: owner.id, title: "Potluck", icon: "🥘"})

    %{build: build, owner: owner}
  end

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "ux11-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    u
  end

  defp dated(build, days) do
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days) |> Date.to_iso8601())
    Sandbox.get_build!(build.id)
  end

  # ── M1: a series asks again every round ─────────────────────────────────

  # Enough for `unpaid` to fire and nothing else to matter; every other
  # watcher reads what it needs and finds nothing.
  defp unpaid_facts(lifecycle, next) do
    %{lifecycle: lifecycle, next_date: next, days_to_go: 3, title: "Potluck", payments: %{paid: 1, unpaid: 2}}
  end

  defp unpaid_id(facts) do
    facts |> Watchers.concerns(%{title: "Potluck"}, Date.add(facts.next_date, -3)) |> Enum.find(&(&1.family == "check")) |> Map.fetch!(:id)
  end

  test "on a series a concern's id carries its round; anywhere else it does not" do
    assert unpaid_id(unpaid_facts("recurring", ~D[2026-10-06])) == "check:unpaid@2026-10-06"
    assert unpaid_id(unpaid_facts("dated", ~D[2026-10-06])) == "check:unpaid"
  end

  test "a Not now in one round does not hide the next round's concern" do
    week1 = unpaid_id(unpaid_facts("recurring", ~D[2026-09-29]))
    dismissed = %{week1 => Watchers.rank(:urgent)}

    week2 = unpaid_facts("recurring", ~D[2026-10-06]) |> Watchers.concerns(%{title: "Potluck"}, ~D[2026-10-03]) |> Enum.filter(&(&1.family == "check"))
    assert [_] = Care.undismissed(week2, dismissed)

    # The same round stays put down.
    week1_again = unpaid_facts("recurring", ~D[2026-09-29]) |> Watchers.concerns(%{title: "Potluck"}, ~D[2026-09-26]) |> Enum.filter(&(&1.family == "check"))
    assert Care.undismissed(week1_again, dismissed) == []
  end

  test "an id that already names its round is left alone, and the readers see through the round" do
    facts = %{lifecycle: "recurring", next_date: ~D[2026-10-06]}
    assert Watchers.round_id("maybes:2026-10-06", facts) == "maybes:2026-10-06"
    assert Watchers.round_id("shape:add:x", facts) == "shape:add:x"
    assert Watchers.round_id("coverage:vegan", facts) == "coverage:vegan@2026-10-06"
    assert Watchers.base_id("coverage:vegan@2026-10-06") == "coverage:vegan"
    assert Watchers.base_id("coverage:vegan") == "coverage:vegan"
  end

  test "Mimi's coverage words name the dish, not the round", %{build: build} do
    c = %{id: "coverage:vegetarian@2026-10-06", family: "coverage", title: "No veggie main", proposal: %{kind: :blast}}
    words = Care.describe(build, c, %{}, %{}).words
    assert words =~ "a vegetarian dish"
    refute words =~ "2026"
  end

  # ── M2: one count, two writers ──────────────────────────────────────────

  test "the morning sweep leaves the desk's own count, platform rows included", %{build: build, owner: owner} do
    build = dated(build, 3)
    today = Date.utc_today()

    Care.sweep(build, today)
    swept = OpenDecisions.count(build.id)

    # The desk, drawn the way the channel draws it for the owner.
    desk = EventBrief.desk(build.id, today: today, viewer: owner.id)
    facts = EventBrief.build(build.id, today: today, viewer: owner.id)
    running = Autogenesis.Running.list_json(build, owner.id)
    parts = AutogenesisWeb.BuildChannel.Mimi.desk_parts(build, desk, facts, running, owner.id)
    on_desk = Enum.count(parts["needs"], &is_map(&1["action"]))

    # Nobody invited yet is a PLATFORM row ("Send the link"); the sweep's old
    # count read the watchers only, and said 0 beside a desk that did not.
    assert on_desk > 0
    assert swept == on_desk
  end

  test "an event whose manager has stood down leaves the home", %{build: build, owner: owner} do
    over = dated(build, -10)
    OpenDecisions.remember(over.id, 2, "Thank them")

    {:ok, soon} = Sandbox.create_build(%{prompt: "p", raw_code: build.raw_code, owner_id: owner.id, title: "Soon", icon: "🎈"})
    soon = dated(soon, 3)
    OpenDecisions.remember(soon.id, 99, "stale")

    noon = DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")
    LifecycleSweeper.sweep_dated([over, soon], noon)

    assert Sandbox.Store.get_raw(over.id, "needs_cache", nil) == nil
    # Still managed: counted afresh, not forgotten.
    assert %{"count" => n} = Sandbox.Store.get_raw(soon.id, "needs_cache", nil)
    assert n != 99
  end

  # ── M3: every host gets the morning brief ───────────────────────────────

  defp briefs_for(uid) do
    Repo.one(from(f in "funnel_events", where: f.event == "host_brief_sent" and f.user_id == ^uid, select: count()))
  end

  test "the owner's brief does not use up the co-host's", %{build: build, owner: owner} do
    cohost = user("cohost")
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    date = Date.to_iso8601(Date.utc_today())
    Sandbox.Store.put_quiet(build.id, "digest_pending", %{"for" => date, "titles" => ["Nobody's bringing dessert"], "notes" => []})

    HostBrief.send_brief(owner.id, date)
    HostBrief.send_brief(cohost.id, date)
    assert briefs_for(owner.id) == 1
    assert briefs_for(cohost.id) == 1

    # And nobody is told twice.
    HostBrief.send_brief(owner.id, date)
    assert briefs_for(owner.id) == 1
  end

  # ── L2: Preview places "You hit your number" ────────────────────────────

  defp met_line(build, owner) do
    build = Sandbox.get_build!(build.id)
    today = Date.utc_today()
    facts = EventBrief.build(build.id, today: today)
    {:ok, _} = Jobs.set(build, "watch:met", "ask", owner.id)
    run = Plan.run(build, facts, Jobs.list(build, owner.id), now: DateTime.new!(today, ~T[12:00:00], "Etc/UTC"))
    Enum.find(run["items"], &(&1["key"] == "example:met"))
  end

  test "a headcount target is placed on the day the example crowd reaches it", %{build: build, owner: owner} do
    build = dated(build, 20)
    {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_kind" => "headcount", "outcome_target" => "3"})
    assert %{"at" => at} = met_line(build, owner)
    assert is_binary(at)

    # More than the example crowd ever says yes to: only if it happens.
    {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_target" => "5000"})
    assert met_line(build, owner) == nil

    # A money target: the example crowd says yes, it never pays.
    {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_kind" => "amount", "outcome_target" => "3"})
    assert met_line(build, owner) == nil
  end

  # ── L6: two unnamed guests are two ──────────────────────────────────────

  test "Ask Mimi counts people, not names", %{build: build, owner: owner} do
    build = dated(build, 6)

    for key <- ["tok-a-#{System.os_time(:microsecond)}", "tok-b-#{System.os_time(:microsecond)}"] do
      {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going"}, key)
    end

    ctx = %{build: build, user_id: owner.id, owner?: true, allowed: [], card_ctx: %{}}
    {text, nil} = Autogenesis.AskMimi.run_tool(%{"name" => "look_up_people", "input" => %{"group" => "going"}}, ctx)
    assert text =~ ~r/^2: /
  end
end
