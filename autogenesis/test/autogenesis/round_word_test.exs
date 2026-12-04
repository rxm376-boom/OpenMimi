defmodule Autogenesis.RoundWordTest do
  @moduledoc """
  ONE WORD FOR A ROUND, EVERYWHERE.

  Walk, Journey 33 (Oct 3 2026): a monthly beer pong cup's event said "Past
  months" and "Start next month", and its memory said "Every round so far ·
  Round 1". The memory read only the page's own noun; the event fell back to
  the cadence's. Both now ask `Occurrence.round_label/2`: the page's word,
  else the cadence's.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp series(epochs) do
    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "round-word-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    ast = %{
      "initial_screen" => "home",
      "state" => %{},
      "epochs" => epochs,
      "screens" => %{"home" => %{"type" => "Page", "children" => []}}
    }

    {:ok, build} = Sandbox.create_build(%{prompt: "cup", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Cup"})

    build =
      build.id
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(lifecycle: "recurring", lifecycle_param: "monthly:1:thu")
      |> Repo.update!()

    {build, owner}
  end

  test "a monthly series with no word of its own is a Month in its memory" do
    {build, owner} = series(%{"collections" => ["entrants"]})
    assert Autogenesis.Archive.memory(build, owner.id)["round_label"] == "Month"
  end

  test "the page's own word still wins" do
    {build, owner} = series(%{"collections" => ["entrants"], "label" => "cup"})
    assert Autogenesis.Archive.memory(build, owner.id)["round_label"] == "Cup"
  end
end
