defmodule Autogenesis.IdeaChangeRouteTest do
  @moduledoc """
  WALK-LOG journey 7: "Let people react to things" changes a list already on
  the page. The add lane can only insert, so it planned twice, gave up, and
  the whole-page builder rewrote the page ($0.89). An idea that changes what
  is there skips the add planner and goes to the small-change rungs first
  (`change_only`); the full rewrite runs only if they cannot express it.
  """
  use ExUnit.Case
  import Ecto.Query

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Workers.AdditionRunner

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "route-#{System.os_time(:microsecond)}@example.com"})
    raw = ~s({"initial_screen":"home","state":{"items":[]},"schemas":{"items":{}},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"List","data_source":"$state.items"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "potluck", raw_code: raw, owner_id: owner.id, title: "Potluck"})
    %{build: build, owner: owner}
  end

  defp jobs(worker, build_id) do
    Repo.all(from j in Oban.Job, where: j.worker == ^worker and fragment("(?->>'build_id')::int = ?", j.args, ^build_id))
  end

  test "the change ideas are the ones that alter a block rather than add one" do
    for id <- ~w(reactions waitlist_cap kanban), do: assert(Autogenesis.CapabilityCards.changes_page?(id))
    for id <- ~w(guestbook photo_wall day_of), do: refute(Autogenesis.CapabilityCards.changes_page?(id))
  end

  test "reactions skip the add planner and reach the edit ladder as a small change", %{build: build, owner: owner} do
    {:ok, rec} = AdditionRunner.start(build, "reactions", owner.id)
    [add_job] = jobs("Autogenesis.Workers.AdditionRunner", build.id)
    assert add_job.args["change"] == true

    # No model call is made here: the change route hands straight over.
    :ok = AdditionRunner.perform(%Oban.Job{args: add_job.args})

    [evolve] = jobs("Autogenesis.Workers.BuildRunner", build.id)
    assert evolve.args["change_only"] == true
    assert evolve.args["addition"]["id"] == rec["id"]
  end
end
