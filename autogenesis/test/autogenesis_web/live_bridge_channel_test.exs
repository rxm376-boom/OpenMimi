defmodule AutogenesisWeb.LiveBridgeChannelTest do
  @moduledoc """
  LIVE-DATA-PLAN §2 through a REAL BuildChannel join: a fetch whose params
  read `$state` is subscribed at join, follows the state when it changes, and
  a topic update lands in the page's state.

  `user_activity` is the topic on purpose — it is a managed, PUSH-based topic
  (no poll loop, no vendor), so the test never reaches the network.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "bridge-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, other} =
      Sandbox.create_build(%{prompt: "p", raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}), owner_id: owner.id, title: "Other"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Bridge"
      })

    ast = %{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => []}},
      "state" => %{"watch" => build.id},
      "actions" => %{
        "load" => %{"type" => "fetch_data", "topic" => "user_activity", "target" => "activity", "params" => %{"build_id" => "$state.watch"}}
      }
    }

    build = build |> Ecto.Changeset.change(raw_code: Jason.encode!(ast)) |> Repo.update!()
    %{build: build, other: other}
  end

  defp join(build) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _reply, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    socket
  end

  defp live_socket(socket), do: :sys.get_state(socket.channel_pid)

  test "a $state-driven fetch is subscribed at join and follows the state", %{build: build, other: other} do
    socket = join(build)
    assigns = live_socket(socket).assigns

    assert [{"user_activity", %{"build_id" => "$state.watch"}, "activity"}] = assigns.live_specs
    assert Map.has_key?(assigns.live_resolved, {"user_activity", %{"build_id" => build.id}})

    send(socket.channel_pid, {:app_state_changed, "internal", %{"watch" => other.id}})
    moved = live_socket(socket).assigns.live_resolved

    assert Map.has_key?(moved, {"user_activity", %{"build_id" => other.id}})
    refute Map.has_key?(moved, {"user_activity", %{"build_id" => build.id}})
  end

  test "a topic update is resolved and written into the page's state", %{build: build} do
    socket = join(build)
    key = {"user_activity", %{"build_id" => build.id}}
    assert Map.has_key?(live_socket(socket).assigns.live_resolved, key)

    send(socket.channel_pid, {:topic_update, "user_activity", %{"build_id" => build.id}, %{"events" => []}, nil})
    _ = live_socket(socket)

    stored = Sandbox.Store.get_raw(build.id, "app_state", %{})
    assert Map.has_key?(stored, "activity")
  end

  test "a past event subscribes to nothing", %{build: build} do
    # ADDED AFTER IT HAPPENED (retro): once an event is over its link stops
    # opening the page for a guest who was not there (PUBLIC-MEMORIES-PLAN),
    # and this join is exactly such a guest. A retro event keeps its link
    # open – and is still a past event, which is what this test is about.
    build
    |> Ecto.Changeset.change(lifecycle: "dated", lifecycle_param: "2020-01-01", archetype: "gathering", retro: true)
    |> Repo.update!()

    socket = join(build)
    assigns = live_socket(socket).assigns

    assert assigns.live_specs == []
    assert Map.get(assigns, :live_resolved, %{}) == %{}
  end
end
