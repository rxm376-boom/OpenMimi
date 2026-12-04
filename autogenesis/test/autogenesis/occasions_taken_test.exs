defmodule Autogenesis.OccasionsTakenTest do
  @moduledoc """
  An occasion row steps aside once the person has that event (owner, Oct 1
  2026): the walk's host made "Friendsgiving" for Nov 21 and the rail still
  offered "Friendsgiving · Start one from a template" on Nov 21.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Occasions, Repo, Sandbox}

  @rows [
    %{"key" => "US-2026-11-21-thanksgiving", "label" => "Friendsgiving", "slug" => "potluck", "date" => "2026-11-21"},
    %{"key" => "US-2026-12-20-christmas", "label" => "Secret Santa", "slug" => "gift-exchange", "date" => "2026-12-20"}
  ]

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "occasion-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    %{owner: owner}
  end

  defp event(owner, title, next_date) do
    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[]}}})
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: raw, owner_id: owner.id, title: title, icon: "🦃"})
    from(x in Autogenesis.Sandbox.Build, where: x.id == ^b.id) |> Repo.update_all(set: [next_date: next_date])
    b
  end

  test "an event of that name near the day takes the row", %{owner: owner} do
    event(owner, "Friendsgiving", "2026-11-21")
    assert [%{"label" => "Secret Santa"}] = Occasions.drop_taken(@rows, owner)
  end

  test "the holiday's own word counts, and an undated one too", %{owner: owner} do
    event(owner, "Thanksgiving dinner at mine", nil)
    assert [%{"label" => "Secret Santa"}] = Occasions.drop_taken(@rows, owner)
  end

  test "a month away, another name, or called off leaves it", %{owner: owner} do
    event(owner, "Friendsgiving", "2026-10-10")
    event(owner, "Board game night", "2026-11-21")
    b = event(owner, "Secret Santa", "2026-12-19")

    from(x in Autogenesis.Sandbox.Build, where: x.id == ^b.id)
    |> Repo.update_all(set: [cancelled_at: DateTime.utc_now() |> DateTime.truncate(:second)])

    assert Occasions.drop_taken(@rows, owner) == @rows
  end
end
