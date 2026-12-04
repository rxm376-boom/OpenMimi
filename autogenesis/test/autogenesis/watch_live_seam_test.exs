defmodule Autogenesis.WatchLiveSeamTest do
  @moduledoc """
  WALK-LOG journey 3 (Sep 23 2026): EVERY ALERT A HOST WROTE ON THE DESK FAILED.

  `Watch.preview/4` hands `EventAlert.read/3` a `:tool_call` option on every
  call, and outside a test its value is nil. `Keyword.get/3` only uses its
  default when the key is ABSENT, so the reader called nil, raised, and the
  desk said "Mimi couldn't read that just now" before any model was asked.
  Every test in `watch_test.exs` passes its own stub, which is why none of
  them saw it.

  This one goes the app's way: no `:tool_call`, so the reader must reach
  `AI.tool_call/4` – answered here by the global `:tool_call_fixture` (the
  seam that stands in for the network), which is why this file is not async.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox, Watch}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    previous = Application.get_env(:autogenesis, :tool_call_fixture)

    Application.put_env(:autogenesis, :tool_call_fixture, fn
      "event_alert", _system, _user -> {:ok, %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 5}, %{}}
      other, _system, _user -> {:error, {:unexpected_tool, other}}
    end)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:autogenesis, :tool_call_fixture, previous),
        else: Application.delete_env(:autogenesis, :tool_call_fixture)

      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "watch-seam-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "taco night", raw_code: raw, owner_id: owner.id, title: "Taco Night"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(17) |> Date.to_iso8601())

    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  test "a host's sentence is read by the model when no stub is passed", %{build: build, owner: owner} do
    assert {:ok, %{"kind" => "count", "token" => token}} = Watch.preview(build, owner.id, "Tell me when 5 people are going")
    assert is_binary(token)
  end
end
