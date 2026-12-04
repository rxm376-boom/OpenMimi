defmodule Autogenesis.DataWindowRulesTest do
  # LIVE-DATA-PLAN §3 — a past event's alerts about the world stop with a
  # sentence, its alerts about itself keep running, and moving the date forward
  # brings the stopped ones back.
  use ExUnit.Case

  alias Autogenesis.{DataWindow, Repo, Sandbox}
  alias Autogenesis.Notifications.Rule

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event(date) do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "window-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: user.id, title: "Watch party"})

    build =
      build
      |> Ecto.Changeset.change(lifecycle: "dated", lifecycle_param: date, archetype: "gathering")
      |> Repo.update!()

    {user, build}
  end

  defp rule(user, build, topic) do
    %Rule{}
    |> Rule.changeset(%{
      user_id: user.id,
      build_id: build.id,
      topic: topic,
      params: %{"league" => "epl"},
      trigger_clauses: [%{"field" => "status", "op" => "==", "value" => "Final"}],
      trigger_combinator: "all",
      enabled: true
    })
    |> Repo.insert!()
  end

  test "world alerts pause on a frozen event, event alerts do not, and a moved date resumes them" do
    {user, build} = event("2026-09-01")
    world = rule(user, build, "sports")
    own = rule(user, build, "event")

    DataWindow.sweep_rules(~D[2026-09-13])

    world = Repo.get!(Rule, world.id)
    assert world.enabled == false
    assert world.paused_reason == DataWindow.over_reason()
    assert Repo.get!(Rule, own.id).enabled == true

    build |> Ecto.Changeset.change(lifecycle_param: "2026-10-01") |> Repo.update!()
    DataWindow.sweep_rules(~D[2026-09-13])

    world = Repo.get!(Rule, world.id)
    assert world.enabled == true
    assert is_nil(world.paused_reason)
  end

  test "an alert paused for another reason is left alone when the event is live" do
    {user, build} = event("2026-10-01")
    r = rule(user, build, "sports")
    r = r |> Ecto.Changeset.change(enabled: false, paused_reason: "This event changed.") |> Repo.update!()

    DataWindow.sweep_rules(~D[2026-09-13])

    assert Repo.get!(Rule, r.id).paused_reason == "This event changed."
  end
end
