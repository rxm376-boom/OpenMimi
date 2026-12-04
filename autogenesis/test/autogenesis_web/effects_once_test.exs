defmodule AutogenesisWeb.EffectsOnceTest do
  @moduledoc """
  An action's client effects reach the app ONCE – in the reply that asked for
  them. The channel used to push each one as its own event as well, and the app
  queues both with no de-duplication, so every tap showed two toasts and every
  page open ran its on-mount effects twice (CLEANUP-PLAN §9 live bug "Tapped
  actions may show their effects twice").
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast Jason.encode!(%{
         "initial_screen" => "home",
         "state" => %{},
         "actions" => %{
           "hello" => %{"type" => "show_toast", "message" => "Welcome in", "tone" => "success"},
           "cheer" => %{"type" => "show_toast", "message" => "Nice one", "tone" => "success"}
         },
         "on_mount" => ["hello"],
         "screens" => %{
           "home" => %{"type" => "Page", "children" => [%{"type" => "Button", "label" => "Cheer", "action" => "cheer"}]}
         }
       })

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp join_event do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "once-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: user.id, title: "Picnic"})

    {:ok, reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    {reply, socket}
  end

  defp messages(effects), do: for(%{message: m} <- effects, do: m)

  test "a page open carries its on-mount toast in the join reply, and pushes nothing" do
    {reply, _socket} = join_event()

    assert messages(reply.effects) == ["Welcome in"]
    refute_push "toast", _, 300
  end

  test "a tap carries its toast in the reply, and pushes nothing" do
    {_reply, socket} = join_event()

    ref = push(socket, "dispatch_action", %{"action_id" => "cheer", "payload" => nil, "local_state" => %{}})
    assert_reply ref, :ok, %{effects: effects}, 3000

    assert messages(effects) == ["Nice one"]
    refute_push "toast", _, 300
  end
end
