defmodule AutogenesisWeb.SettingsPlanTest do
  @moduledoc """
  SETTINGS-PLAN (owner, Sep 27 2026), driven through the real write paths and
  read back from the rows.

    * §2 – Save is for what guests see on the event. In the panel, a setting
      that leaves the event page as it is writes NOW; the rest still waits.
    * §4 – chip-in: the column takes chip-in and nothing else yet, and a
      chip-in with no amount still offers the host's Paid tick.
    * §5 – the chip-in gate: a guest's Going waits until a host marks the
      chip-in arrived, which is what lets them in; leaving a gate lets in
      whoever the gates still left no longer hold.

  Each block holds one input still and flips another, so a fix that simply
  switched something off cannot pass.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{HostCard, Payment, Repo, Rsvps, Sandbox}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.StagedSettings

  @plain ~s({"initial_screen":"home","state":{},"actions":{},) <>
           ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "settings-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp event(attrs \\ %{}) do
    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @plain, owner_id: owner.id, title: "Dinner"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
    build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(attrs) |> Repo.update!()
    {build, owner}
  end

  defp member(build, tag) do
    u = account(tag)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  defp ctx(uid), do: %{identity: uid, user_id: uid, surface: "internal"}
  defp key(u), do: to_string(u.id)
  defp going(build, u), do: BuildChannel.write_rsvp(ctx(u.id), Sandbox.get_build!(build.id), key(u), %{"status" => "going"}, key(u), false)
  defp row(build, u), do: Rsvps.get(build.id, key(u))
  defp saved(build), do: Sandbox.get_build!(build.id)

  defp build_socket(u, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp panel(owner, build) do
    socket = build_socket(owner, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000
    socket
  end

  @gated %{payment: "chip_in", payment_required: true, cost_per_person: Decimal.new(10)}

  # ── §2 ─────────────────────────────────────────────────────────────────────

  describe "§2 – in the panel, only what guests see waits for Save" do
    test "the split is by key, and nothing on the event page is on the live side" do
      {live, held} = StagedSettings.split(%{"share_with" => "friends", "capacity" => "24", "chat_closed" => true, "payment" => "chip_in"})
      assert live == %{"share_with" => "friends", "chat_closed" => true}
      assert held == %{"capacity" => "24", "payment" => "chip_in"}

      for k <- ~w(capacity guest_privacy guest_list reveal_at location check_in check_in_public photo_drop payment payment_required cost_per_person) do
        refute k in StagedSettings.live_keys(), "#{k} changes the event page – it must wait for Save"
      end
    end

    test "one call writes its live half now and holds the rest" do
      {build, owner} = event()
      socket = panel(owner, build)

      ref = push(socket, "set_event_details", %{"details" => %{"memory_public" => true, "chat_closed" => true, "capacity" => "24"}})
      assert_reply ref, :ok, %{"staged" => true, "live" => live}, 2000
      assert Enum.sort(live) == ["chat_closed", "memory_public"]

      assert saved(build).chat_closed == true
      assert saved(build).memory_public == true
      assert saved(build).capacity == nil, "spots are on the event page – they wait"

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}, 2000
      assert saved(build).capacity == 24
    end

    test "a live-only call is not staged at all" do
      {build, owner} = event()
      socket = panel(owner, build)

      ref = push(socket, "set_event_details", %{"details" => %{"invite_policy" => "hosts"}})
      assert_reply ref, :ok, %{"live" => ["invite_policy"]} = body, 2000
      refute Map.get(body, "staged")
      assert saved(build).invite_policy == "hosts"
      assert Draft.settings(Draft.get(build.id)) == []
    end
  end

  # ── §4 ─────────────────────────────────────────────────────────────────────

  describe "§4 – chip-in" do
    test "tickets and memberships are said to be coming, not quietly refused" do
      {build, _owner} = event()
      assert {:error, words} = HostCard.settings(build, %{"payment" => "tickets"})
      assert words =~ "coming later"
    end

    test "the gate needs chip-in" do
      {build, _owner} = event()
      assert {:error, gate} = HostCard.settings(build, %{"payment_required" => "true"})
      assert gate =~ "chip-in on first"
    end

    # Sep 30 2026: the settings sheet asks for a handle beside the switch;
    # Ask Mimi's card used to refuse ("add one in Settings first").
    test "with nowhere to send it, the owner's card asks where chip-ins go – filled in when the ask named one" do
      {build, _owner} = event()

      assert {:ok, card} = HostCard.settings_card(build, %{"payment" => "chip_in"}, nil, owner?: true)
      assert card["needs_handle"] == true
      assert card["handles"] == %{}
      assert card["confirm"]["ok"] == "Add it and turn on"
      assert card["confirm"]["body"] =~ "Venmo, Cash App or PayPal"

      assert {:ok, named} = HostCard.settings_card(build, %{"payment" => "chip_in", "venmo" => " @maya-r "}, nil, owner?: true)
      assert named["handles"] == %{"venmo" => "maya-r"}
      assert named["confirm"]["body"] =~ "your Venmo."
      assert named["fields"] == %{"payment" => "chip_in"}, "a handle is the owner's account, never an event setting"
    end

    test "mirror: a co-host is told the owner adds it – the handles are the owner's" do
      {build, _owner} = event()
      assert {:error, words} = HostCard.settings_card(build, %{"payment" => "chip_in"}, nil, owner?: false)
      assert words =~ "owner"
    end

    test "with a handle, Ask Mimi's card is the Settings page's own change" do
      {build, owner} = event()
      {:ok, _} = Autogenesis.Accounts.update_profile(owner, %{"payments" => %{"venmo" => "sam-hosts"}})

      assert {:ok, card} = HostCard.settings_card(saved(build), %{"payment" => "chip_in"})
      assert card["fields"] == %{"payment" => "chip_in"}
      assert card["confirm"]["title"] == "Turn on chip-in?"
      assert card["confirm"]["body"] =~ "Venmo"
      assert Payment.handles(saved(build)) == %{"venmo" => "sam-hosts"}
      refute Map.has_key?(card, "needs_handle")
    end

    test "chip-in with no amount still offers the Paid tick; no chip-in and no price does not" do
      refute Rsvps.priced?(%Sandbox.Build{})
      assert Rsvps.priced?(%Sandbox.Build{payment: "chip_in"})
      assert Rsvps.priced?(%Sandbox.Build{cost_per_person: Decimal.new(5)})
    end
  end

  # ── §5 ─────────────────────────────────────────────────────────────────────

  describe "§5 – the chip-in gate" do
    test "a guest's Going waits for it; a Maybe does not" do
      {build, _owner} = event(@gated)
      ana = member(build, "ana")
      ben = member(build, "ben")

      assert {:ok, %{approval: "pending"}} = going(build, ana)
      assert {:ok, _} = BuildChannel.write_rsvp(ctx(ben.id), saved(build), key(ben), %{"status" => "maybe"}, key(ben), false)
      assert row(build, ben).approval == nil

      # The control: the same Going without the gate is simply in.
      {open, _} = event(%{payment: "chip_in", payment_required: false})
      cal = member(open, "cal")
      assert {:ok, %{approval: nil}} = going(open, cal)
    end

    test "somebody already coming when the gate went on keeps their place" do
      {build, _owner} = event(%{payment: "chip_in"})
      ana = member(build, "ana")
      {:ok, _} = going(build, ana)

      build |> saved() |> Ecto.Changeset.change(%{payment_required: true}) |> Repo.update!()
      {:ok, _} = BuildChannel.write_rsvp(ctx(ana.id), saved(build), key(ana), %{"status" => "going", "note" => "bringing wine"}, key(ana), false)

      assert row(build, ana).approval == nil
      assert row(build, ana).note == "bringing wine"
    end

    test "marking it arrived lets them in, and the payload marks who is waiting on it" do
      {build, owner} = event(@gated)
      ana = member(build, "ana")
      {:ok, _} = going(build, ana)

      payload = Rsvps.payload(saved(build), [], key(owner))
      assert [%{"key" => k, "chip_in" => true}] = payload["pending"]
      assert k == key(ana)
      assert Rsvps.payload(saved(build), [], key(ana))["mine"]["chip_in_wait"] == true

      socket = build_socket(owner, build)
      assert_reply push(socket, "rsvp_paid", %{"member_key" => key(ana), "paid" => true}), :ok, _, 2000

      assert row(build, ana).approval == "approved"
      refute is_nil(row(build, ana).paid_at)
    end

    test "a full room keeps the tick and says so, and nobody is let in over the cap" do
      # Two holds fit two spots; the host then takes one spot away.
      {build, owner} = event(Map.put(@gated, :capacity, 2))
      ana = member(build, "ana")
      ben = member(build, "ben")
      {:ok, _} = going(build, ana)
      {:ok, _} = going(build, ben)
      build |> saved() |> Ecto.Changeset.change(%{capacity: 1}) |> Repo.update!()

      socket = build_socket(owner, build)
      assert_reply push(socket, "rsvp_paid", %{"member_key" => key(ana), "paid" => true}), :ok, _, 2000
      assert_reply push(socket, "rsvp_paid", %{"member_key" => key(ben), "paid" => true}), :error, %{code: "full"}, 2000

      refute is_nil(row(build, ben).paid_at), "the money arrived – the tick stands"
      assert row(build, ben).approval == "pending"

      # WALK-LOG Journey 32: the money leaves a trace – the host's list marks
      # it, and the desk counts them as owed it back while the room is full.
      assert Enum.any?(Rsvps.payload(saved(build), [], key(owner))["pending"], &(&1["key"] == key(ben) and &1["paid"] == true))
      assert [%{"why" => "no_room"}] = Enum.filter(Autogenesis.PaidBack.owed(saved(build)), &(&1["key"] == key(ben)))
    end

    # WALK-LOG Journey 32: with one spot left two guests were both asked to
    # pay for it, and the second ended up paid with no seat.
    test "one spot left and somebody's chip-in waiting on it: the next Going is sent to the waitlist" do
      {build, owner} = event(Map.put(@gated, :capacity, 1))
      ana = member(build, "ana")
      ben = member(build, "ben")
      assert {:ok, %{approval: "pending"}} = going(build, ana)

      assert {:error, %{code: "full", message: message}} = going(build, ben)
      assert message =~ "chip-in"
      assert row(build, ben) == nil
      assert Rsvps.payload(saved(build), [], key(owner))["counts"]["spots_left"] == 0

      # The control: without the gate nothing is held, so the spot is open.
      {open, _} = event(%{payment: "chip_in", payment_required: false, capacity: 1})
      cal = member(open, "cal")
      dee = member(open, "dee")
      {:ok, _} = BuildChannel.write_rsvp(ctx(cal.id), saved(open), key(cal), %{"status" => "maybe"}, key(cal), false)
      assert {:ok, _} = going(open, dee)
    end

    # Walk, Journey 35: "Let them in" seated the first in line as going and
    # paid-for, while the guests ahead of them were still asked to chip in.
    test "the first in line is offered the open spot – held for their chip-in, not let in free" do
      {build, _owner} = event(Map.put(@gated, :capacity, 1))
      ana = member(build, "ana")
      ben = member(build, "ben")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "approval" => "approved", "paid_at" => DateTime.utc_now()})
      ast = Jason.decode!(saved(build).raw_code)
      coll = Rsvps.waitlist_collection(ast)
      Autogenesis.Collections.insert(build.id, coll, %{"id" => "w1", "name" => "Ben", "customer_token" => key(ben)})

      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "no"})
      assert {:ok, summary} = Autogenesis.Manager.run(saved(build), "admit_next", %{})
      assert summary =~ "chip-in"
      assert %{status: "going", approval: "pending", paid_at: nil} = row(build, ben)
      assert Autogenesis.Payment.waiting_on_it?(saved(build), row(build, ben))
      assert Rsvps.waiting_row(build.id, ast, key(ben)) == nil
    end

    # The review: the hold above must not take a seat back from somebody
    # already in – seated before the gate went on, waiting only for a day.
    test "letting a seated guest in for more keeps them seated" do
      {build, _owner} = event(Map.put(@gated, :capacity, 5))
      cal = member(build, "cal")
      {:ok, _} = Rsvps.set(build.id, key(cal), %{"status" => "going", "approval" => "approved"})
      ast = Jason.decode!(saved(build).raw_code)

      assert {:ok, _} = Autogenesis.DayCapacity.admit(saved(build), ast, {%{"customer_token" => key(cal)}, []})
      assert %{status: "going", approval: "approved"} = row(build, cal)
    end

    test "under the approval gate too, paying is not the host's yes" do
      {build, owner} = event(Map.put(@gated, :guest_privacy, "approval"))
      ana = member(build, "ana")
      {:ok, _} = going(build, ana)

      socket = build_socket(owner, build)
      assert_reply push(socket, "rsvp_paid", %{"member_key" => key(ana), "paid" => true}), :ok, _, 2000
      assert row(build, ana).approval == "pending"
    end

    test "leaving the approval gate lets in all but the unpaid goers; leaving chip-in's lets them in too" do
      {build, owner} = event(Map.put(@gated, :guest_privacy, "approval"))
      ana = member(build, "ana")
      ben = member(build, "ben")
      {:ok, _} = going(build, ana)
      {:ok, _} = BuildChannel.write_rsvp(ctx(ben.id), saved(build), key(ben), %{"status" => "maybe"}, key(ben), false)
      assert row(build, ben).approval == "pending"

      socket = build_socket(owner, build)
      assert_reply push(socket, "set_event_details", %{"details" => %{"guest_privacy" => "open"}}), :ok, _, 2000
      assert row(build, ben).approval == "approved"
      assert row(build, ana).approval == "pending", "chip-in still holds an unpaid Going"

      assert_reply push(socket, "set_event_details", %{"details" => %{"payment_required" => false}}), :ok, _, 2000
      assert row(build, ana).approval == "approved"
    end
  end
end
