defmodule AutogenesisWeb.ThirteenthFollowupWalksTest do
  @moduledoc """
  The thirteenth follow-up walks (Oct 21 2026, Journeys 66–67 – Northbridge's
  campus pantry fundraiser and Juniper Works' weekend getaway;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's thirteenth section): the server's half.

    * F84 – a donor withdrew a pledge the organizer had marked received.
    * F85 – the fundraiser's Memories called pledged money "Raised" and lost
      the donor's own pledges and the organizer's door.
    * F86 – the waiting card's "Let them in" re-saved an answer instead of
      admitting the person on the day they waited for.
    * F87 – after Leave it, moving the event back offered to move a plan that
      already matched it; a trip's stops (kept as rows) would have moved
      only in the synced copy.
    * F88 – a trip's Memories timeline drew blank stops.
    * F89 – a copied trip kept the old packers on its packing list.
    * The desk's "Add a way to pay" opens the payment handles themselves.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Agenda, Collections, Repo, Rsvps, Sandbox, Watchers}
  alias Autogenesis.ActionExecutor.Values
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp key(u), do: to_string(u.id)

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp event(owner, ast, title) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: title})
    StateServer.update(build.id, fn _ -> {ast["state"], ast["state"]} end)
    build
  end

  defp dated(build, first, last \\ nil) do
    opts = if last, do: [last_day: Date.to_iso8601(last)], else: []
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(first), opts)
    Sandbox.get_build!(build.id)
  end

  defp toasts(effects), do: for({:toast, msg, _} <- effects, do: msg)

  # ── F84 ────────────────────────────────────────────────────────────────

  describe "F84 – money the organizer has is never erased by its donor" do
    setup do
      owner = user("northbridge")
      ast = template("fundraiser")
      build = event(owner, ast, "Pantry drive")
      Collections.insert(build.id, "pledges", %{"id" => "kept", "created_by" => "maya", "amount" => 25, "paid" => true})
      Collections.insert(build.id, "pledges", %{"id" => "open", "created_by" => "maya", "amount" => 25, "paid" => false})
      %{build: build, ast: ast}
    end

    defp withdraw(build, ast, id) do
      ctx = %{"build_id" => build.id, "caller_id" => "maya", "ast" => ast}
      ActionExecutor.execute(Map.put(ast["actions"]["remove_my_pledge"], "payload", id), Values.recompute_derived_keys(ast["state"], ast), ctx)
    end

    defp pledges(build), do: build.id |> Collections.list("pledges") |> Enum.map(& &1["id"]) |> Enum.sort()

    test "a received pledge stays, and the donor is told why – not 'Pledge withdrawn.'", %{build: b, ast: ast} do
      {_state, effects} = withdraw(b, ast, "kept")

      assert pledges(b) == ["kept", "open"]
      assert toasts(effects) == ["The organizer already has that one – ask them if it needs to come back."]
    end

    test "one not yet received still withdraws", %{build: b, ast: ast} do
      {_state, effects} = withdraw(b, ast, "open")

      assert pledges(b) == ["kept"]
      assert "Pledge withdrawn." in toasts(effects)
    end

    test "a delete without a conflict_message stays a quiet no-op on a miss", %{build: b} do
      action = %{"type" => "collection_delete", "collection" => "pledges", "match" => %{"id" => "kept", "paid" => false}}
      {_state, effects} = ActionExecutor.execute(action, %{}, %{"build_id" => b.id})

      assert pledges(b) == ["kept", "open"]
      assert toasts(effects) == []
    end

    test "the receipt hides Pay and Withdraw once received; the organizer's Remove says what it does", %{ast: ast} do
      home = Jason.encode!(ast["screens"]["home"])
      assert home =~ ~s("hidden_when":"$p.paid")
      assert home =~ "The organizer has it – thank you."
      assert Jason.encode!(ast["screens"]["manage"]) =~ "Remove it only if the money went back."
    end

    test "a yard sale's answered offer is never withdrawn by a stale screen" do
      withdraw = template("yard-sale")["actions"]["withdraw_offer"]["steps"] |> hd()
      assert withdraw["match"] == %{"id" => "$action_payload", "status" => "pending"}
      assert is_binary(withdraw["conflict_message"])
    end
  end

  # ── F85 ────────────────────────────────────────────────────────────────

  describe "F85 – the fundraiser's Memories says pledged and received apart" do
    test "Pledged, Received and the goal; the donor's own pledges; the organizer's door" do
      ast = template("fundraiser")
      after_screen = Jason.encode!(ast["screens"]["after"])

      refute after_screen =~ ~s("label":"Raised")
      assert after_screen =~ ~s("label":"Pledged")
      assert after_screen =~ ~s("label":"Received")
      assert after_screen =~ ~s("data_source":"$state.my_pledges")
      assert after_screen =~ ~s("action_id":"open_manage")
      assert Autogenesis.AstIntegrityValidator.validate(ast) == :ok
    end
  end

  # ── F86 ────────────────────────────────────────────────────────────────

  defp weekend(owner, first) do
    page = %{"initial_screen" => "home", "state" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "days" => true}]}}}
    {:ok, b} = Sandbox.create_build(%{prompt: "a weekend", raw_code: Jason.encode!(page), owner_id: owner.id, title: "Lodge weekend"})
    b = dated(b, first, Date.add(first, 2))
    {:ok, _} = Sandbox.set_event_details(b.id, %{"per_day" => %{"2" => %{"capacity" => 1}}})
    Sandbox.get_build!(b.id)
  end

  describe "F86 – the card lets in the person on its row, on the day they wait for" do
    test "the named person, not the first in line, and Saturday added to their days" do
      owner = user("juniper")
      [avery, blair, casey] = for t <- ~w(avery blair casey), do: user(t)
      b = weekend(owner, Date.add(Date.utc_today(), 20))
      ast = Jason.decode!(b.raw_code)
      for u <- [avery, blair, casey], do: :ok = Sandbox.add_member(b, u.id, "invite")

      {:ok, _} = Rsvps.set(b.id, key(avery), %{"status" => "going", "days" => [1, 2, 3]})
      {:ok, _} = Rsvps.set(b.id, key(casey), %{"status" => "going", "days" => [1]})
      {:ok, _} = Rsvps.set(b.id, key(blair), %{"status" => "going", "days" => [1, 3]})
      coll = Rsvps.waitlist_collection(ast)
      Collections.insert(b.id, coll, %{"id" => "w-casey", "name" => "Casey", "customer_token" => key(casey), "days" => [2]})
      Collections.insert(b.id, coll, %{"id" => "w-blair", "name" => "Blair", "customer_token" => key(blair), "days" => [2]})

      # Still full: the card's tap says so, and nothing moves.
      assert {:error, "No room for them yet – raise the limit first."} =
               Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{"key" => key(blair)})

      # Avery releases Saturday; the host lets BLAIR in from Blair's row.
      {:ok, _} = Rsvps.set(b.id, key(avery), %{"status" => "going", "days" => [1, 3]})
      assert {:ok, summary} = Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{"key" => key(blair)})
      assert summary =~ "Blair"

      # Every day of the three is stored as [] – the whole event.
      assert Rsvps.get(b.id, key(blair)).days == []
      assert Autogenesis.RsvpDays.picked(Rsvps.get(b.id, key(blair)), 3) == [1, 2, 3]
      assert Rsvps.waiting_row(b.id, ast, key(blair)) == nil
      # Casey, first in line, still waits.
      assert Rsvps.get(b.id, key(casey)).days == [1]
      assert %{"days" => [2]} = Rsvps.waiting_row(b.id, ast, key(casey))
    end

    test "somebody no longer waiting is said so" do
      owner = user("juniper-gone")
      b = weekend(owner, Date.add(Date.utc_today(), 20))
      assert {:error, :no_one_waiting} = Autogenesis.Manager.run(b, "admit_next", %{"key" => "nobody"})
    end
  end

  # ── F87 ────────────────────────────────────────────────────────────────

  describe "F87 – the offer measures from where the plan sits" do
    setup do
      owner = user("juniper-plan")
      d = Date.add(Date.utc_today(), 30)
      b = event(owner, template("trip-planner"), "Lodge weekend")

      for {n, id} <- [{0, "supper"}, {1, "morning"}, {2, "coach"}] do
        Collections.insert(b.id, "stops", %{"id" => id, "name" => id, "date" => "#{Date.add(d, n)}T09:00:00"})
      end

      # The synced copy says something stale – the rows are the truth.
      StateServer.update(b.id, fn st -> ns = Map.put(st, "stops", []); {ns, ns} end)
      %{build: dated(b, d, Date.add(d, 2)), d: d}
    end

    defp stop_days(b), do: b.id |> Collections.list("stops") |> Enum.map(&String.slice(&1["date"], 0, 10)) |> Enum.sort()

    test "Leave it, then back: nothing to offer", %{build: b, d: d} do
      earlier = dated(b, Date.add(d, -2))
      assert %{"days" => -2, "from" => from} = Agenda.plan_shift(b, earlier)
      assert from == Date.to_iso8601(d)

      # Leave it – then the event goes back to the plan's own day.
      back = dated(earlier, d)
      assert Agenda.plan_shift(earlier, back) == nil

      # And a later move measures from the plan, not from the day it left.
      later = dated(back, Date.add(d, 3))
      assert %{"days" => 3} = Agenda.plan_shift(back, later)
    end

    test "Move it: the rows themselves move, and the next offer starts there", %{build: b, d: d} do
      later = dated(b, Date.add(d, 3))
      assert %{"days" => 3} = Agenda.plan_shift(b, later)
      assert {:ok, 3} = Agenda.shift(later, 3)
      assert stop_days(later) == Enum.map(3..5, &Date.to_iso8601(Date.add(d, &1)))

      again = dated(later, Date.add(d, 1))
      assert %{"days" => -2} = Agenda.plan_shift(later, again)
    end

    test "a host who moved the whole plan by hand is followed", %{build: b, d: d} do
      earlier = dated(b, Date.add(d, -1))
      assert %{"days" => -1} = Agenda.plan_shift(b, earlier)

      # The host drags every stop a day earlier themselves.
      rows = Collections.list(b.id, "stops")
      Collections.update_records(b.id, "stops", Agenda.shift_rows(rows, Agenda.spec(template("trip-planner")), -1))

      back = dated(earlier, d)
      assert %{"days" => 1} = Agenda.plan_shift(earlier, back)
    end
  end

  # ── F88 ────────────────────────────────────────────────────────────────

  describe "F88 – a Timeline names its row fields" do
    test "the contract and the trip's Memories" do
      assert ~w(title subtitle time_field) -- Autogenesis.ComponentReference.props("Timeline") == []

      [tl] = for %{"type" => "Timeline"} = n <- walk(template("trip-planner")["screens"]["after"]), do: n
      assert Map.take(tl, ~w(title subtitle time_field)) == %{"title" => "name", "subtitle" => "address", "time_field" => "date"}
    end
  end

  defp walk(%{} = n), do: [n | Enum.flat_map(Map.values(n), &walk/1)]
  defp walk(l) when is_list(l), do: Enum.flat_map(l, &walk/1)
  defp walk(_), do: []

  # ── F89 ────────────────────────────────────────────────────────────────

  describe "F89 – a copied packing list comes with nobody on it" do
    test "every item, free, and the original untouched" do
      owner = user("juniper-copy")
      b = event(owner, template("trip-planner"), "Lodge weekend")

      Collections.insert(b.id, "packing", %{"id" => "kit", "item" => "First-aid kit", "claimed" => true, "claimed_by" => "41", "claimed_by_name" => "Blair"})
      Collections.insert(b.id, "packing", %{"id" => "mugs", "item" => "Reusable mugs", "claimed" => true, "claimed_by" => key(owner), "claimed_by_name" => "Host"})
      Collections.insert(b.id, "packing", %{"id" => "games", "item" => "Board games", "claimed" => false, "claimed_by" => "", "claimed_by_name" => ""})

      {:ok, copy, _} = Autogenesis.Reuse.fork_with(Repo.get!(Sandbox.Build, b.id), owner.id, %{"people" => "none"})
      rows = Collections.list(copy.id, "packing")

      assert Enum.map(rows, & &1["item"]) |> Enum.sort() == ["Board games", "First-aid kit", "Reusable mugs"]
      assert Enum.all?(rows, &(&1["claimed"] == false and &1["claimed_by"] == "" and &1["claimed_by_name"] == ""))

      assert Collections.list(b.id, "packing") |> Enum.find(&(&1["id"] == "kit")) |> Map.get("claimed_by_name") == "Blair"
    end
  end

  # ── the desk's pay row ───────────────────────────────────────────────────

  describe "Nobody can pay yet" do
    test "its button opens the payment handles" do
      row = Watchers.pay_nowhere(%{pay_nowhere: true, title: "Pantry drive"}, %{}, Date.utc_today())
      assert row.proposal.section == "pay"
      assert row.proposal.label == "Add a way to pay"
    end
  end
end
