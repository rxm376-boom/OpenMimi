defmodule AutogenesisWeb.RsvpTeamsTest do
  @moduledoc """
  TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1, Oct 3 2026).

  Walk, Journey 33: a beer pong night is played in teams of two, and the
  RSVP, the draw and the bracket were three lists that never met – the host
  retyped teams on the night, a waitlisted guest entered the draw and one who
  said Can't stayed in it. An Rsvp declaring `teams` makes each going answer
  one team: a name, and the teammates named (they hold the seats). A Bracket
  with `from_rsvp` draws the going teams, so the draw is who's coming.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.{BracketGate, Guests, Repo, Sandbox}

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp page(teams) do
    %{
      "initial_screen" => "home",
      "state" => %{"results" => []},
      "actions" => %{
        "advance" => %{
          "type" => "collection_insert",
          "collection" => "results",
          "unique_by" => "match_id",
          "open_to" => "everyone",
          "value_source" => %{"match_id" => "$action_payload.match_id", "winner" => "$action_payload.winner"}
        }
      },
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Rsvp", "title" => "In?", "teams" => teams},
            %{"type" => "Bracket", "from_rsvp" => true, "results_source" => "$state.results", "advance_action" => "advance"}
          ]
        }
      }
    }
  end

  defp event(teams \\ 2) do
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "teams-#{stamp()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "cup", raw_code: Jason.encode!(page(teams)), owner_id: owner.id, title: "The Cup"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())
    {owner, Sandbox.get_build!(build.id)}
  end

  defp guest(build, name) do
    {:ok, sock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _reply, sock} = subscribe_and_join(sock, "build:#{build.id}", %{"share_token" => build.share_token})
    ref = push(sock, "set_participant", %{"name" => name, "email" => "#{String.downcase(name)}-#{stamp()}@example.com"})
    assert_reply ref, :ok, _
    sock
  end

  defp going(build) do
    ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)

    build
    |> Autogenesis.Rsvps.payload(AutogenesisWeb.BuildChannel.Access.roster_members(build), nil, Date.utc_today(), ast)
    |> Map.get("going")
  end

  test "the declaration: a size, read tolerantly; teams name everyone" do
    assert Guests.team_size(page(2)) == 2
    assert Guests.team_size(page("3")) == 3
    assert Guests.team_size(page(9)) == nil
    assert Guests.mode(page(2)) == "required"
    assert Guests.team_label(nil, "Mia", ["Kit"]) == "Mia & Kit"
    assert Guests.team_label("Cup Runneth Over", "Mia", ["Kit"]) == "Cup Runneth Over"
  end

  test "a going answer is a team: its name, its teammates, its seats – no more than the size" do
    {_owner, build} = event(2)
    mia = guest(build, "Mia")

    ref = push(mia, "rsvp_set", %{"status" => "going", "plus_ones" => 3, "guests" => ["Kit", "Extra", "More"], "team" => "Cup Runneth Over"})
    assert_reply ref, :ok, _, 2_000

    [row] = going(build)
    assert row["team"] == "Cup Runneth Over"
    assert row["guests"] == ["Kit"], "a team of two brings one teammate"
    assert row["plus_ones"] == 1

    theo = guest(build, "Theo")
    ref = push(theo, "rsvp_set", %{"status" => "going", "plus_ones" => 1, "guests" => ["Ana"]})
    assert_reply ref, :ok, _, 2_000

    assert going(build) |> Enum.map(& &1["team"]) |> Enum.sort() == ["Cup Runneth Over", "Theo & Ana"]
  end

  test "an event without teams has no team, whatever the client sends" do
    {_owner, build} = event(false)
    mia = guest(build, "Mia")
    ref = push(mia, "rsvp_set", %{"status" => "going", "team" => "Should not stick"})
    assert_reply ref, :ok, _, 2_000

    [row] = going(build)
    refute Map.has_key?(row, "team")
  end

  test "the bracket draws the going teams, and a team records its own match" do
    {owner, build} = event(2)

    for {name, mate} <- [{"Mia", "Kit"}, {"Theo", "Ana"}] do
      ref = push(guest(build, name), "rsvp_set", %{"status" => "going", "guests" => [mate]})
      assert_reply ref, :ok, _, 2_000
    end

    sam = guest(build, "Sam")
    ref = push(sam, "rsvp_set", %{"status" => "no"})
    assert_reply ref, :ok, _, 2_000

    ast = Jason.decode!(build.raw_code)
    [node] = for %{"type" => "Bracket"} = n <- ast["screens"]["home"]["children"], do: n
    keys = Enum.map(going(build), & &1["key"])
    lists = fn "$rsvp.going" -> going(build); _ -> [] end

    # Only the two going teams are drawn – Sam said Can't.
    assert length(BracketGate.match_ids(node, "r1m0", lists)) == 2
    assert Enum.sort(BracketGate.match_ids(node, "r1m0", lists)) == Enum.sort(keys)

    payload = %{"match_id" => "r1m0", "winner" => "Mia & Kit"}
    [mia_key | _] = keys
    assert AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, "advance", payload, mia_key, build) == :ok
    assert AutogenesisWeb.BuildChannel.Writes.bracket_gate(ast, "advance", payload, owner.id, build) == :ok
  end
end
