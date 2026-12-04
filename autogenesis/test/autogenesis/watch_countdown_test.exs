defmodule Autogenesis.WatchCountdownTest do
  @moduledoc """
  Words for everyone at a moment the countdown already marks are that
  message's words (owner, Oct 1 2026): "remind everyone the day before to
  bring their dish" made an alert that told everyone the day before, beside
  the countdown's own day-before message – two that morning.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox, Templates, Watch}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "countdown-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "potluck",
        raw_code: Jason.encode!(Templates.get_by_slug("potluck")["ast"]),
        owner_id: owner.id,
        title: "Potluck"
      })

    day = Date.utc_today() |> Date.add(20) |> Date.to_iso8601()
    {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", day)
    %{owner: owner, build: build}
  end

  defp stub(shape), do: fn _s, _u, _t, _o -> {:ok, shape, %{}} end

  @words "Friendsgiving is tomorrow – bring your dish!"

  test "the day before, to everyone: the countdown's own message", %{owner: owner, build: build} do
    shape = %{"kind" => "time", "anchor" => "day", "offset_days" => -1, "tell_everyone" => @words}

    assert {:ok, reply} = Watch.preview(build, owner.id, "remind everyone the day before to bring their dish", tool_call: stub(shape))
    assert reply["kind"] == "countdown_words"
    assert reply["line"] == "arc.d1"
    assert reply["words"] == @words
    refute Map.has_key?(reply, "token")
  end

  test "a time of its own, or no words for guests, stays an alert", %{owner: owner, build: build} do
    at_six = %{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00", "tell_everyone" => @words}
    assert {:ok, %{"token" => _} = r} = Watch.preview(build, owner.id, "the day before at 6pm tell everyone", tool_call: stub(at_six))
    refute r["kind"] == "countdown_words"

    just_me = %{"kind" => "time", "anchor" => "day", "offset_days" => -1}
    assert {:ok, %{"token" => _} = r} = Watch.preview(build, owner.id, "remind me the day before", tool_call: stub(just_me))
    refute r["kind"] == "countdown_words"
  end
end
