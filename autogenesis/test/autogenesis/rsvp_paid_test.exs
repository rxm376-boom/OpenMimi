defmodule Autogenesis.RsvpPaidTest do
  @moduledoc """
  UX-AUDIT-3 M7 — on an event with a price, a HOST ticks who has paid.

  The tick lives on the answer, is the host's alone (stripped from every
  guest's payload), feeds the `unpaid` audience, and raises one desk row –
  only once the host is keeping track here (at least one ticked), and only
  while the event is ahead.
  """
  use ExUnit.Case

  alias Autogenesis.{GuestPrivacy, Repo, Rsvps, Sandbox, Watchers}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "paid-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, b} = Sandbox.create_build(%{prompt: "wine dinner", raw_code: @ast, owner_id: owner.id, title: "Wine dinner"})
    {:ok, build} = Sandbox.set_event_details(b.id, %{cost_per_person: Decimal.new("85")})

    {:ok, _} = Rsvps.set(build.id, "guest:a", %{"status" => "going"})
    {:ok, _} = Rsvps.set(build.id, "guest:b", %{"status" => "going"})
    {:ok, _} = Rsvps.set(build.id, "guest:c", %{"status" => "maybe"})

    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  test "a tick moves somebody out of the unpaid, and only the going owe", %{build: build} do
    assert Enum.sort(Rsvps.unpaid_keys(build.id)) == ["guest:a", "guest:b"]

    {:ok, _} = Rsvps.set_paid(build.id, "guest:a", true)
    assert Rsvps.unpaid_keys(build.id) == ["guest:b"]
    assert Rsvps.payments(build, Rsvps.list(build.id)) == %{paid: 1, unpaid: 1}

    {:ok, _} = Rsvps.set_paid(build.id, "guest:a", false)
    assert Enum.sort(Rsvps.unpaid_keys(build.id)) == ["guest:a", "guest:b"]
  end

  test "an event without a price has no payments at all", %{build: build} do
    free = %{build | cost_per_person: nil}
    assert Rsvps.payments(free, Rsvps.list(build.id)) == nil
  end

  test "who paid reaches hosts and never a guest", %{build: build, owner: owner} do
    {:ok, _} = Rsvps.set_paid(build.id, "guest:a", true)
    payload = Rsvps.payload(build, [], "guest:b")

    assert payload["paid"] == ["guest:a"]
    assert GuestPrivacy.gate_rsvp(payload, build, to_string(owner.id))["paid"] == ["guest:a"]
    refute Map.has_key?(GuestPrivacy.gate_rsvp(payload, build, "guest:b"), "paid")
  end

  test "the downloaded list has a Paid column on a priced event, and none on a free one", %{build: build} do
    {:ok, _} = Rsvps.set_paid(build.id, "guest:a", true)

    {_name, csv} = Autogenesis.GuestList.csv(build)
    assert csv =~ "Paid"
    assert csv |> String.split("\n") |> Enum.any?(&(&1 =~ "Yes"))

    {_name, free} = Autogenesis.GuestList.csv(%{build | cost_per_person: nil})
    refute free =~ "Paid"
  end

  describe "the desk row" do
    defp facts(payments, days), do: %{title: "Wine dinner", payments: payments, days_to_go: days}

    test "speaks once the host is ticking, to exactly the unpaid" do
      assert %{audience: "unpaid", kind: :blast} = Watchers.unpaid(facts(%{paid: 3, unpaid: 2}, 4), %{}, nil).proposal
    end

    test "stays quiet when nobody is ticked, nobody owes, it is past, or there is no price" do
      assert Watchers.unpaid(facts(%{paid: 0, unpaid: 5}, 4), %{}, nil) == nil
      assert Watchers.unpaid(facts(%{paid: 5, unpaid: 0}, 4), %{}, nil) == nil
      assert Watchers.unpaid(facts(%{paid: 3, unpaid: 2}, -1), %{}, nil) == nil
      assert Watchers.unpaid(facts(nil, 4), %{}, nil) == nil
    end

    # Owner, Oct 2 2026: an optional chip-in is never chased; a required one
    # is, without waiting for the host's first tick.
    test "an optional chip-in is never chased, a required one is from the start" do
      optional = %{payment: "chip_in", payment_required: false}
      required = %{payment: "chip_in", payment_required: true}

      assert Watchers.unpaid(facts(%{paid: 3, unpaid: 2}, 4), optional, nil) == nil
      assert %{audience: "unpaid"} = Watchers.unpaid(facts(%{paid: 0, unpaid: 2}, 4), required, nil).proposal
    end
  end
end
