defmodule Autogenesis.BracketGateTest do
  @moduledoc """
  WHO RECORDS A WINNER (TOURNAMENT-AND-MONEY-RULINGS §2, Oct 3 2026).

  Walk, Journey 33: at a bar's beer pong night anybody could tap any winner,
  and Mia crowned herself. A Bracket's `recorded_by` – the two sides playing
  and the hosts by default, anyone, or hosts only – is held by the server on
  the dispatch, from the same pairings the renderer draws.
  """
  use ExUnit.Case

  alias Autogenesis.{BracketGate, Collections, Repo, Sandbox}

  @entrants [
    %{"name" => "Mia", "user_id" => "guest:mia"},
    %{"name" => "Theo", "user_id" => "guest:theo"},
    %{"name" => "Sam", "user_id" => "guest:sam"}
  ]

  defp page(mode) do
    node =
      %{
        "type" => "Bracket",
        "entrants_source" => "$state.entrants",
        "results_source" => "$state.results",
        "advance_action" => "advance"
      }
      |> then(&if(mode, do: Map.put(&1, "recorded_by", mode), else: &1))

    %{"screens" => %{"home" => %{"type" => "Page", "children" => [node]}}}
  end

  defp lists(entrants, results) do
    fn
      "$state.entrants" -> entrants
      "$state.results" -> results
      _ -> []
    end
  end

  defp check(mode, match, caller, host? \\ false, results \\ [], entrants \\ @entrants),
    do: BracketGate.check(page(mode), "advance", %{"match_id" => match, "winner" => "x"}, caller, host?, lists(entrants, results))

  test "by default the two sides of a match record it, and the hosts" do
    # Round one: Mia v Theo; Sam has the bye.
    assert check(nil, "r1m0", "guest:mia") == :ok
    assert check(nil, "r1m0", "guest:theo") == :ok
    assert check(nil, "r1m0", "guest:sam") == {:error, {:bracket, "players"}}
    assert check(nil, "r1m0", "user:carla", true) == :ok
  end

  test "the final is the semifinal winner's and the bye team's" do
    won = [%{"match_id" => "r1m0", "winner" => "Mia"}]
    assert check(nil, "r2m0", "guest:sam", false, won) == :ok
    assert check(nil, "r2m0", "guest:mia", false, won) == :ok
    assert check(nil, "r2m0", "guest:theo", false, won) == {:error, {:bracket, "players"}}
    # Before the semifinal is played, nobody is in the final yet.
    assert check(nil, "r2m0", "guest:sam") == {:error, {:bracket, "players"}}
  end

  test "teams the host typed in are the hosts' to record" do
    typed = [%{"name" => "Rae and Kit"}, %{"name" => "Jo and Lin"}]
    assert check(nil, "r1m0", "guest:mia", false, [], typed) == {:error, {:bracket, "players"}}
    assert check(nil, "r1m0", "user:carla", true, [], typed) == :ok
  end

  test "anyone, and hosts only (a mirrored pair)" do
    assert check("anyone", "r1m0", "guest:sam") == :ok
    assert check("hosts", "r1m0", "guest:mia") == {:error, {:bracket, "hosts"}}
    assert check("hosts", "r1m0", "user:carla", true) == :ok
  end

  test "an action no bracket fires is not this gate's" do
    assert BracketGate.check(page(nil), "something_else", %{}, "guest:sam", false, lists(@entrants, [])) == :ok
  end

  describe "through the dispatch's own reading of the rows" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
      :ok
    end

    test "the Table Tournament: a guest records their own match and nobody else's" do
      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "cup-gate-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      tpl = Enum.find(Autogenesis.Templates.corpus(), &(&1["slug"] == "table-tournament"))
      ast = Autogenesis.Templates.materialize_ast(tpl["ast"])
      {:ok, build} = Sandbox.create_build(%{prompt: "cup", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Cup"})

      for {e, i} <- Enum.with_index(@entrants), do: :ok = Collections.insert(build.id, "entrants", Map.put(e, "id", "e#{i}"))

      [node] = ast |> Jason.encode!() |> then(&Regex.scan(~r/"advance_action":"([a-z_]+)"/, &1)) |> Enum.map(&List.last/1) |> Enum.uniq()
      payload = %{"match_id" => "r1m0", "winner" => "Mia"}

      assert AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, node, payload, "guest:mia", build) == :ok

      assert AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, node, payload, "guest:sam", build) ==
               {:error, {:bracket, "players"}}

      assert AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, node, payload, owner.id, build) == :ok
    end
  end
end
