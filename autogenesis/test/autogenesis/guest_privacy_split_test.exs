defmodule Autogenesis.GuestPrivacySplitTest do
  @moduledoc """
  OCCASION-PLAN §2 — the guest-privacy gate splits in two, and the address
  grows a time term.

  The two things that were previously unsayable are the point of the pass:
  an open address with a private guest list, and a gated address with an
  open one. Everything else here pins that nothing ELSE moved — a NULL
  `guest_list` must go on behaving exactly like the address gate, because
  that is every event that already exists.
  """
  use ExUnit.Case

  alias Autogenesis.{GuestPrivacy, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "gp-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "warehouse party",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "The Warehouse",
        icon: "🔊"
      })

    {:ok, build} =
      Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())

    {:ok, build} =
      Sandbox.set_event_details(build.id, %{
        "location" => %{"name" => "The Hall", "address" => "14 Elm St"},
        "start_time" => "20:00"
      })

    %{build: build, owner: owner, stranger: "99999"}
  end

  defp details(build, opts) do
    {:ok, b} = Sandbox.set_event_details(build.id, opts)
    b
  end

  defp future, do: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
  defp past, do: DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.to_iso8601()

  describe "nothing declared" do
    test "an open event is open on both counts", %{build: b, stranger: s} do
      assert GuestPrivacy.address_allowed?(b, s)
      assert GuestPrivacy.list_allowed?(b, s)
    end

    test "a NULL guest_list follows the address gate, which is every event that exists", %{build: b, stranger: s} do
      assert GuestPrivacy.list_level(b) == "open"

      b = details(b, %{"guest_privacy" => "rsvp"})
      assert GuestPrivacy.list_level(b) == "rsvp"
      refute GuestPrivacy.address_allowed?(b, s)
      refute GuestPrivacy.list_allowed?(b, s)
    end

    test "the host is never gated", %{build: b, owner: o} do
      b = details(b, %{"guest_privacy" => "approval", "guest_list" => "hosts", "reveal_at" => future()})
      assert GuestPrivacy.address_allowed?(b, to_string(o.id))
      assert GuestPrivacy.list_allowed?(b, to_string(o.id))
    end
  end

  describe "the split" do
    test "an open address with a hosts-only guest list", %{build: b, stranger: s, owner: o} do
      b = details(b, %{"guest_privacy" => "open", "guest_list" => "hosts"})

      assert GuestPrivacy.address_allowed?(b, s)
      refute GuestPrivacy.list_allowed?(b, s)
      assert GuestPrivacy.list_allowed?(b, to_string(o.id))
    end

    test "a gated address with an open guest list", %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "rsvp", "guest_list" => "open"})

      refute GuestPrivacy.address_allowed?(b, s)
      assert GuestPrivacy.list_allowed?(b, s)
    end

    test "`hosts` is not a rung any answer can reach", %{build: b} do
      # The other three levels are questions about the viewer's RSVP; this one
      # is not, which is exactly what it means.
      b = details(b, %{"guest_list" => "hosts"})
      refute GuestPrivacy.list_allowed?(b, "12345")
    end

    test "allowed?/2 still means the ADDRESS, which is what every pre-split caller meant", %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "open", "guest_list" => "hosts"})
      assert GuestPrivacy.allowed?(b, s) == GuestPrivacy.address_allowed?(b, s)
      assert GuestPrivacy.allowed?(b, s)
    end
  end

  describe "the reveal" do
    test "before it, an open event's address belongs to the host alone", %{build: b, stranger: s, owner: o} do
      b = details(b, %{"guest_privacy" => "open", "reveal_at" => future()})

      refute GuestPrivacy.revealed?(b)
      refute GuestPrivacy.address_allowed?(b, s)
      assert GuestPrivacy.address_allowed?(b, to_string(o.id))
    end

    test "it gates the address only — a guest list that appears at six is a puzzle nobody asked for",
         %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "open", "reveal_at" => future()})
      assert GuestPrivacy.list_allowed?(b, s)
    end

    test "after it, the level applies normally", %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "open", "reveal_at" => past()})
      assert GuestPrivacy.revealed?(b)
      assert GuestPrivacy.address_allowed?(b, s)

      b = details(b, %{"guest_privacy" => "rsvp"})
      refute GuestPrivacy.address_allowed?(b, s)
    end

    test "no reveal declared is always revealed", %{build: b} do
      assert GuestPrivacy.revealed?(b)
    end
  end

  describe "what the locked payload says" do
    test "a pending reveal reports `reveal` and when it opens, not the level", %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "open", "reveal_at" => future()})
      detail = %{"details" => %{"location" => %{"name" => "The Hall", "address" => "14 Elm St"}}}
      out = GuestPrivacy.gate_detail(detail, b, s)

      # An `open` event whose address is not supposed to exist yet would
      # otherwise report "open", which reads as a bug rather than a countdown.
      assert out["details"]["locked"] == "reveal"
      assert out["details"]["reveal_at"] == Map.get(b, :reveal_at)
      assert out["details"]["location"] == %{"name" => "The Hall"}
    end

    test "an answer-gated lock still reports its level", %{build: b, stranger: s} do
      b = details(b, %{"guest_privacy" => "rsvp"})
      detail = %{"details" => %{"location" => %{"name" => "The Hall", "address" => "14 Elm St"}}}
      out = GuestPrivacy.gate_detail(detail, b, s)

      assert out["details"]["locked"] == "rsvp"
      assert is_nil(out["details"]["reveal_at"])
    end
  end

  describe "the calendar" do
    test "a pending reveal keeps the street off the .ics", %{build: b} do
      # THE LEAK THIS CLOSED: the .ics is fetched by bearer token with no
      # viewer, and asked only whether `guest_privacy` gated. An open event
      # with a pending reveal read as ungated there, so the street would have
      # gone to every calendar the moment the invitation went out.
      b = details(b, %{"guest_privacy" => "open", "reveal_at" => future()})
      refute Autogenesis.EventIcs.render(b) =~ "14 Elm St"

      b = details(b, %{"reveal_at" => ""})
      assert Autogenesis.EventIcs.render(b) =~ "14 Elm St"
    end
  end

  describe "the RSVP projection" do
    test "a hosts-only list keeps the counts and drops the names", %{build: b, stranger: s, owner: o} do
      b = details(b, %{"guest_list" => "hosts"})

      payload = %{
        "going" => ["Ana", "Bo"],
        "maybe" => ["Cy"],
        "no" => [],
        "not_responded" => ["Di"],
        "count" => 2,
        "pending" => ["Ed"]
      }

      gated = GuestPrivacy.gate_rsvp(payload, b, s)
      assert gated["going"] == []
      assert gated["maybe"] == []
      assert gated["count"] == 2
      assert gated["lists_locked"] == true
      refute Map.has_key?(gated, "pending")

      assert GuestPrivacy.gate_rsvp(payload, b, to_string(o.id)) == payload
    end
  end
end
