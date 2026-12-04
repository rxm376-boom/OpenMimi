defmodule Autogenesis.StandingRsvpsTest do
  @moduledoc """
  UX-AUDIT-3 H2 + M6 — every series has rounds, and a regular can answer for
  all of them.

  H2: an event made from a sentence starts from the series shell, which
  declares no `epochs` block, so it never rolled – week one's answers stood
  for ever. Pinned here on exactly that shape: a recurring page with an Rsvp
  and NO epochs block rolls, and its answers reset.

  M6: a standing "every week" carries into the new round as going, with its
  +1; everyone else starts unanswered. Mirrored on the one flag.
  """
  use ExUnit.Case

  alias Autogenesis.{Epochs, Memberships, Repo, Rsvps, Sandbox, StandingRsvps}

  # The series shell's shape: an Rsvp, and no epochs block.
  @shell ~s({"initial_screen":"home","state":{},"actions":{},) <>
           ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "parent coffee", raw_code: @shell, owner_id: owner.id, title: "Parent coffee"})
    {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:fri")

    %{series: series, owner: owner}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "standing-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp join(build, tag) do
    u = user(tag)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  test "a series with no epochs block still closes a round, and its answers reset", %{series: series} do
    refute Epochs.declares?(series)
    assert Epochs.has_rounds?(series)

    ana = join(series, "ana")
    {:ok, _} = Rsvps.set(series.id, to_string(ana.id), %{"status" => "no"})

    assert {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

    # Week one's "no" is not week two's.
    assert Rsvps.get(series.id, to_string(ana.id)) == nil
  end

  test "a standing yes carries into the new round with its +1; an ordinary yes does not", %{series: series} do
    regular = join(series, "regular")
    once = join(series, "once")

    {:ok, _} = Rsvps.set(series.id, to_string(regular.id), %{"status" => "going", "plus_ones" => 1})
    {:ok, _} = Rsvps.set(series.id, to_string(once.id), %{"status" => "going", "plus_ones" => 1})
    :ok = StandingRsvps.set(series, regular.id, true)

    {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

    assert %{status: "going", plus_ones: 1} = Rsvps.get(series.id, to_string(regular.id))
    assert Rsvps.get(series.id, to_string(once.id)) == nil
  end

  test "\"not this week\" is this week's answer – next round they are in again", %{series: series} do
    regular = join(series, "regular")
    :ok = StandingRsvps.set(series, regular.id, true)
    {:ok, _} = Rsvps.set(series.id, to_string(regular.id), %{"status" => "no"})

    {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

    assert %{status: "going"} = Rsvps.get(series.id, to_string(regular.id))
  end

  test "somebody the host declined last round is not carried", %{series: series} do
    regular = join(series, "regular")
    :ok = StandingRsvps.set(series, regular.id, true)
    {:ok, _} = Rsvps.set(series.id, to_string(regular.id), %{"status" => "going", "approval" => "declined"})

    {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

    assert Rsvps.get(series.id, to_string(regular.id)) == nil
  end

  test "leaving ends a standing yes", %{series: series} do
    regular = join(series, "regular")
    :ok = StandingRsvps.set(series, regular.id, true)

    Memberships.release(series, regular.id, "left")

    refute StandingRsvps.on?(series.id, regular.id)
  end

  test "a one-off event has no \"every week\"", %{owner: owner} do
    {:ok, b} = Sandbox.create_build(%{prompt: "party", raw_code: @shell, owner_id: owner.id, title: "Party"})
    {:ok, dated} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())

    assert StandingRsvps.set(dated, 1, true) == {:error, :not_a_series}
  end

  test "it moves with the person to a new device" do
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "standing-mv-#{System.os_time(:microsecond)}@example.com"})
    {:ok, b} = Sandbox.create_build(%{prompt: "run", raw_code: @shell, owner_id: owner.id, title: "Run"})
    {:ok, series} = Sandbox.set_lifecycle(b.id, "recurring", "weekly:sun")

    :ok = StandingRsvps.set(series, "guest:old", true)
    Rsvps.migrate_key(series.id, "guest:old", "guest:new")

    refute StandingRsvps.on?(series.id, "guest:old")
    assert StandingRsvps.on?(series.id, "guest:new")
  end
end
