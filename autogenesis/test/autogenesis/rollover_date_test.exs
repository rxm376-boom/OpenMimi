defmodule Autogenesis.RolloverDateTest do
  @moduledoc """
  THE ROUND BEING CLOSED IS NAMED (doctrine test, Sep 30 2026). By the time a
  series' round ends, $context.event.date already names the next one, so a
  page's `on_rollover` logging "this week's route" could not say which week it
  was. The platform now hands the action the round's own day as
  `$action_payload.date`.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "rollover-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    raw =
      Jason.encode!(%{
        "initial_screen" => "home",
        "state" => %{"route" => "", "past" => []},
        "epochs" => %{"state" => ["route"], "on_rollover" => "log_route"},
        "actions" => %{
          "log_route" => %{
            "type" => "array_push",
            "target" => "past",
            "host_only" => true,
            "value_source" => %{"day" => "$action_payload.date", "route" => "$state.route"}
          }
        },
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "title" => "In?"}]}}
      })

    {:ok, build} = Sandbox.create_build(%{prompt: "run club", raw_code: raw, owner_id: owner.id, title: "Run club"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:wed")
    %{build: build}
  end

  test "on_rollover reads the closing round's day as $action_payload.date", %{build: build} do
    assert {:ok, _} = Autogenesis.Epochs.rollover(build.id, "internal", date: "2026-10-07")

    {:ok, state} = StateServer.update_on(build.id, "internal", fn s -> {s, s} end)
    assert [%{"day" => "2026-10-07"}] = state["past"]
  end
end
