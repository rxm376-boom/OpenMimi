defmodule Autogenesis.PreviewStandInTest do
  @moduledoc """
  WALK-LOG journey 7: "As a guest – said Going" read "You: Going" over
  "Nobody has answered yet – be the first." The stand-in is counted in the
  preview's own copy of the RSVP payload, and nowhere else.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Rsvps, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "standin-#{System.os_time(:microsecond)}@example.com"})
    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())
    %{build: Sandbox.get_build!(build.id)}
  end

  test "the Going stand-in is on the list and in the numbers it would be counted in", %{build: build} do
    p = Rsvps.payload(build, [], "preview:going")
    assert [%{"name" => "You (as a guest)"}] = p["going"]
    assert p["counts"]["going"] == 1
    assert p["counts"]["headcount"] == 1
    assert p["mine"]["status"] == "going"
  end

  test "nobody else is shown the stand-in – not the host, not the other preview", %{build: build} do
    for viewer <- [nil, "preview:new", "someone"] do
      p = Rsvps.payload(build, [], viewer)
      assert p["going"] == [], "viewer #{inspect(viewer)}"
      assert p["counts"]["going"] == 0
    end
  end
end
