defmodule AutogenesisWeb.HostAskNameCodeTest do
  @moduledoc """
  WALK-LOG journey 3 (Sep 23 2026): "Message the host" is offered to a link
  guest before they have a name, and the server refuses an unnamed guest. The
  refusal now carries a code, `name_required` – the chat's – which is what the
  app acts on: it asks the name, then sends again. Before it was words only,
  and the panel had nothing to act on.

  A real guest socket against the real channel, in :auto mode like the other
  channel suites.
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
        email: "hostask-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Taco Night"
      })

    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _reply, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})

    %{socket: socket}
  end

  test "an unnamed guest's question is refused with the code the app acts on", %{socket: socket} do
    ref = push(socket, "host_ask", %{"text" => "Can I bring my dog?"})
    assert_reply ref, :error, %{code: "name_required", message: message}, 2_000
    assert message =~ "Add your name"
  end
end
