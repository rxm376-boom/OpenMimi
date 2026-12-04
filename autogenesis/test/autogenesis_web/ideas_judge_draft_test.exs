defmodule AutogenesisWeb.IdeasJudgeDraftTest do
  @moduledoc """
  WALK-LOG journey 3 (Sep 23 2026): the desk's Ideas are judged against what
  the host is shaping. Once guests have the event an accepted idea lands in
  the host's draft and stops being pending; judged against the live page,
  which does not have it yet, the same idea came straight back with its
  "Add" – one tap from a second copy in the draft.

  Real socket against the real channel, in :auto mode like the other
  channel suites.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel

  @live ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"Coming?"}]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "ideas-draft-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} = Sandbox.create_build(%{prompt: "taco night", raw_code: @live, owner_id: owner.id, title: "Taco Night"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(17) |> Date.to_iso8601())

    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    %{build: Sandbox.get_build!(build.id), socket: socket}
  end

  defp offered(socket) do
    ref = push(socket, "list_additions", %{})
    assert_reply ref, :ok, %{additions: additions}, 2_000
    Enum.map(additions, & &1["card"])
  end

  test "an idea already in the host's draft is not offered again", %{build: build, socket: socket} do
    assert "day_of" in offered(socket), "the schedule idea is offered on a page without one"

    # The accepted schedule landed in the draft; the live page is unchanged.
    draft =
      @live
      |> Jason.decode!()
      |> update_in(["screens", "home", "children"], &(&1 ++ [%{"type" => "Agenda", "items" => "$state.schedule"}]))
      |> Map.update!("state", &Map.put(&1, "schedule", []))
      |> Map.put("agenda", %{"source" => "schedule", "time" => "at", "title" => "title"})
      |> Jason.encode!()

    Draft.start(build.id)
    Draft.put_ast(build.id, draft)

    refute "day_of" in offered(socket)
  end

  test "with no draft, the live page is what is judged", %{socket: socket} do
    assert "day_of" in offered(socket)
  end
end
