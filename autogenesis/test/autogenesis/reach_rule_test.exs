defmodule Autogenesis.ReachRuleTest do
  @moduledoc """
  REACH (Sep 2026) — the owner's rule for every message a person gets: in-app
  AND push, and email as the backup when they have no app.

  Before this, `Notifications.deliver/2` sent in-app only unless the sender
  asked for more, and push defaulted OFF for every category nobody had
  switched on — so a push the platform did ask for was silently dropped for
  nearly everyone. Each rule below is a mirrored pair that flips on the one
  input it names.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Notifications, Repo}

  describe "pick_channels/3 (pure)" do
    test "a message reaches in-app and push; email only when there's no app" do
      assert Notifications.pick_channels(nil, false, true) == {[:in_app, :push], false}
      assert Notifications.pick_channels(nil, false, false) == {[:in_app, :push, :email], true}
    end

    test "a sender that asked for in-app only still reaches push" do
      assert Notifications.pick_channels(["in_app"], false, true) == {[:in_app, :push], false}
    end

    test "an explicit email is sent with the app too, and is not a fallback" do
      assert Notifications.pick_channels(["email"], false, true) == {[:in_app, :push, :email], false}
      assert Notifications.pick_channels(["push"], false, true) == {[:in_app, :push], false}
    end

    test "a pre-read automation log is a record, not a message" do
      assert Notifications.pick_channels(["email", "push"], true, false) == {[:in_app], false}
      assert Notifications.pick_channels(["email", "push"], false, false) == {[:in_app, :push, :email], false}
    end
  end

  describe "the defaults" do
    test "push is on for a person who never opened settings, and their own off still wins" do
      user = %Accounts.User{notification_prefs: %{}}
      refute Accounts.notification_channel_muted?(user, "event", "push")
      refute Accounts.notification_channel_muted?(user, "app_activity", "push")

      off = %Accounts.User{notification_prefs: %{"event" => %{"push" => false}}}
      assert Accounts.notification_channel_muted?(off, "event", "push")
      refute Accounts.notification_channel_muted?(off, "app_activity", "push")
    end

    test "with push not configured on this server, nobody has the app" do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, u} =
        Accounts.register_user(%{email: "reach-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

      Autogenesis.Push.register_token(u.id, "tok-#{u.id}", "iOS")
      assert Autogenesis.Reach.push?(u.id)
      assert Notifications.has_app?(u.id) == Autogenesis.Push.configured?()
    end
  end
end
