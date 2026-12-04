defmodule Autogenesis.TableTournamentEntryTest do
  @moduledoc """
  THE DRAW IS WHO'S GOING, AND A FRESH DRAW EACH ROUND.

  Walk, Journey 33 (Oct 3 2026): a guest on the link tapped "Put my team in"
  twice and the draw took her twice, a waitlisted guest entered it, and one
  who said Can't stayed in. The draw was a list of its own beside the RSVP.
  Since the teams ruling the bracket draws everyone going (`from_rsvp`) – one
  answer, one place in the draw, by construction – and the list beside it
  holds only the walk-ins a host adds on the night.

  The same walk ran the Cup monthly: the morning after the final, next
  month's page still showed last month's draw and crowned champion, and the
  host's only ways to clear them – Start it over, Run it again – also threw
  away the regulars or the link. The exemplar now declares the draw and the
  results per round (`epochs`), as Game Night and Poker Night do, so the
  platform's round rollover archives them as last month's and opens an empty
  draw; on a one-off tournament the block is inert.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Repo, Sandbox, Templates}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "cup-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    tpl = Enum.find(Templates.corpus(), &(&1["slug"] == "table-tournament"))
    ast = Templates.materialize_ast(tpl["ast"])

    {:ok, build} =
      Sandbox.create_build(%{prompt: "cup", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Cup"})

    %{build: build, ast: ast}
  end

  # TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1, Oct 3 2026): the draw was a
  # list of its own beside the RSVP, so a waitlisted guest could enter and a
  # guest who said Can't stayed in. The bracket now draws everyone going
  # (`from_rsvp`), and the list beside it is the host's walk-ins only.
  test "the draw follows the RSVP; only a host adds or removes a name", %{ast: ast} do
    bracket = find(ast, "Bracket")
    assert bracket["from_rsvp"] == true

    for {id, action} <- ast["actions"], inserts_into_entrants?(action) or removes_from_entrants?(action) do
      assert action["host_only"] == true, "#{id} lets a guest change the draw"
    end
  end

  test "a host-added walk-in still lands in the draw", %{build: build, ast: ast} do
    ActionExecutor.execute(ast["actions"]["add_entrant"], %{"$local" => %{"entrant_draft" => "Jo and Lin"}}, %{
      "build_id" => build.id,
      "caller_id" => "host",
      "is_host" => true,
      "local_state" => %{"entrant_draft" => "Jo and Lin"}
    })

    assert Enum.map(entrants(build), & &1["name"]) == ["Jo and Lin"]
  end

  defp find(%{"type" => t} = n, t), do: n
  defp find(%{} = m, t), do: Enum.find_value(Map.values(m), &find(&1, t))
  defp find(l, t) when is_list(l), do: Enum.find_value(l, &find(&1, t))
  defp find(_, _), do: nil

  defp inserts_into_entrants?(a), do: step?(a, "collection_insert")
  defp removes_from_entrants?(a), do: step?(a, "collection_delete")

  defp step?(%{"type" => t, "collection" => "entrants"}, t), do: true
  defp step?(%{"steps" => steps}, t), do: Enum.any?(steps, &step?(&1, t))
  defp step?(_, _), do: false

  defp entrants(build),
    do: Autogenesis.ActionExecutor.CollectionOps.load_collection(build.id, "entrants")

  test "the draw and the results are per round, so the next month opens empty" do
    tpl = Enum.find(Templates.corpus(), &(&1["slug"] == "table-tournament"))
    ast = Templates.materialize_ast(tpl["ast"])

    assert %{"collections" => colls} = Autogenesis.Epochs.declared(ast)
    assert "entrants" in colls
    assert "results" in colls
  end
end
