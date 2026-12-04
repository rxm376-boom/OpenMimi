defmodule Autogenesis.NotificationSwitchesTest do
  @moduledoc """
  PRODUCT-FLOW "Switches that do more than they say". Each switch in the
  notification sheet does what its row says, on the server:

    * in-app off means no badge counts it, on any device;
    * direct messages are their own switch, inheriting the old "messages"
      choice until one is made;
    * friend requests are read at last.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Notifications, Repo}
  alias Autogenesis.Accounts.User

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp user(prefs) do
    stamp = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, u} = Accounts.register_user(%{email: "switches-#{stamp}@example.com"})
    u |> Ecto.Changeset.change(notification_prefs: prefs) |> Repo.update!()
  end

  describe "reading a switch" do
    test "a channel the person chose is what they chose" do
      u = %User{notification_prefs: %{"event" => %{"push" => false, "in_app" => true}}}
      assert Accounts.notification_channel_muted?(u, "event", "push")
      refute Accounts.notification_channel_muted?(u, "event", "in_app")
      refute Accounts.notification_channel_muted?(u, "event", "email")
    end

    test "direct messages keep the old messages choice until they have their own" do
      muted_chat = %User{notification_prefs: %{"messages" => %{"push" => false}}}
      assert Accounts.notification_channel_muted?(muted_chat, "direct_messages", "push")

      own = %User{notification_prefs: %{"messages" => %{"push" => false}, "direct_messages" => %{"push" => true}}}
      refute Accounts.notification_channel_muted?(own, "direct_messages", "push")
    end

    test "the legacy bool was the in-app list, and only that" do
      u = %User{notification_prefs: %{"social" => false}}
      assert Accounts.notification_channel_muted?(u, "social", "in_app")
      refute Accounts.notification_channel_muted?(u, "social", "push")
    end
  end

  describe "the badge" do
    test "a category muted in-app keeps its row but never counts toward unread" do
      u = user(%{"app_activity" => %{"in_app" => false}})
      before = Notifications.unread_count(u.id)

      Notifications.deliver(
        %{id: nil, user_id: u.id, build_id: nil, channels: ["in_app"]},
        %{rule_id: nil, origin: :others, user_id: u.id, build_id: nil, topic: "test", message: "hello", data: %{}}
      )

      assert Notifications.unread_count(u.id) == before
      assert [row | _] = Notifications.list_recent(u.id)
      assert row.message == "hello"
      assert row.read_at
    end

    test "an unmuted category still counts" do
      u = user(%{})
      before = Notifications.unread_count(u.id)

      Notifications.deliver(
        %{id: nil, user_id: u.id, build_id: nil, channels: ["in_app"]},
        %{rule_id: nil, origin: :others, user_id: u.id, build_id: nil, topic: "test", message: "hi", data: %{}}
      )

      assert Notifications.unread_count(u.id) == before + 1
    end
  end
end
