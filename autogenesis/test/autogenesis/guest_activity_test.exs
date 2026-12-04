defmodule Autogenesis.GuestActivityTest do
  @moduledoc """
  EVENTS PIVOT — activity alerts on every rung. A named guest's dispatches
  are recorded with their name, surface through the user_activity provider
  under the same `username` field a member's would, and the roster the
  Alerts translator matches `user_filter` against includes them.
  """
  use ExUnit.Case

  alias Autogenesis.{Participants, Repo, Sandbox}
  alias Autogenesis.Providers.UserActivity

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "friendsgiving",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{"rsvp":{"type":"update_state","target":"x","value_source":"$action_payload"}}}),
        owner_id: owner.id,
        title: "Friendsgiving",
        icon: "🦃"
      })

    %{build: build, owner: owner}
  end

  test "a named guest's action is recorded and reads back under their name", %{build: build} do
    token = "guest-#{System.unique_integer([:positive])}"
    assert {:ok, _} = Sandbox.log_dispatch_event(build.id, {:guest, token, "Sam"}, "rsvp", %{"going" => true})

    # A nameless guest is not recorded at all.
    assert :ok = Sandbox.log_dispatch_event(build.id, {:guest, token <> "x", "  "}, "rsvp", %{})

    {:ok, data} = UserActivity.fetch(%{"build_id" => build.id})
    [event] = data["events"]
    assert event["username"] == "Sam"
    assert event["display_handle"] == "Sam"
    assert event["user_id"] == nil
    assert data["latest_event"]["username"] == "Sam"
  end

  test "the roster used for user_filter includes joined participants by name", %{build: build} do
    {:ok, _} = Participants.upsert(build.id, "tok-#{System.unique_integer([:positive])}", %{"name" => "Priya"})

    # Private helper exercised through the translator's public surface: the
    # roster block lists the guest, so the model is told her exact spelling.
    ctx = Autogenesis.Notifications.__roster_names_for_test__(build)
    assert "Priya" in ctx
  end

  test "an unknown person is refused with the aggregate offer, on the link rung", %{build: build} do
    assert build.visibility == "link"

    parsed = %{"topic" => "user_activity", "user_filter" => "Nobody Here"}
    assert {:error, msg} = Autogenesis.Notifications.__check_user_filter_for_test__(parsed, build)
    assert msg =~ "Nobody Here"
    assert msg =~ "when anyone"

    {:ok, _} = Participants.upsert(build.id, "tok-#{System.unique_integer([:positive])}", %{"name" => "Sam"})
    assert :ok = Autogenesis.Notifications.__check_user_filter_for_test__(%{"topic" => "user_activity", "user_filter" => "sam"}, build)
  end
end
