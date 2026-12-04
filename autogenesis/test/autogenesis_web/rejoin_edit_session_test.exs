defmodule AutogenesisWeb.RejoinEditSessionTest do
  @moduledoc """
  A SCREEN STILL IN MAKE IT YOURS COMES BACK INSIDE THE EDIT SESSION.

  Walk, Journey 33 (Oct 3 2026): the connection blipped while the host typed
  the address in Make it yours; the channel came back OUTSIDE the edit
  session, and the place set next went straight to guests instead of waiting
  for Save. The app now says so in its join payload (`edit_session`), which
  the phoenix library resends on every rejoin it makes by itself – a
  restarted channel on a live socket included, which the app never sees.
  Only somebody who may edit the event is let back in to it.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "rejoin-#{n}@example.com"})
    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Text","content":"Hi"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: owner.id, title: "The Cup"})
    %{owner: owner, build: build}
  end

  defp open_as(user, build, params) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", params)

    socket
  end

  defp set_capacity(socket) do
    ref = push(socket, "set_event_details", %{"details" => %{"capacity" => "32"}})
    assert_reply ref, :ok, reply, 2000
    reply
  end

  test "a rejoin that carries the edit session stages the next setting", %{owner: owner, build: build} do
    before = Sandbox.get_build!(build.id).capacity
    socket = open_as(owner, build, %{"edit_session" => true})

    set_capacity(socket)
    assert Sandbox.get_build!(build.id).capacity == before, "went live before Save"
    assert Autogenesis.Builds.Draft.settings(Autogenesis.Builds.Draft.get(build.id)) != []
  end

  test "a plain join is outside it, as before", %{owner: owner, build: build} do
    socket = open_as(owner, build, %{})

    set_capacity(socket)
    assert Sandbox.get_build!(build.id).capacity == 32
  end

  test "somebody who may not edit gets no session from the payload", %{build: build} do
    {:ok, other} =
      Autogenesis.Accounts.register_user(%{email: "rejoin-other-#{System.os_time(:microsecond)}@example.com"})

    refute AutogenesisWeb.BuildChannel.rejoins_edit_session?(%{"edit_session" => true}, other.id, build)
    refute AutogenesisWeb.BuildChannel.rejoins_edit_session?(%{"edit_session" => true}, nil, build)
  end
end
