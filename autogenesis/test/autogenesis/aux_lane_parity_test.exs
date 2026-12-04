defmodule Autogenesis.AuxLaneParityTest do
  @moduledoc """
  EVERY HELPER LANE REACHES A COLUMN.

  `AI.add_aux_usage/2` guards on `@aux_lanes` and its catch-all clause returns
  `:ok` for anything unlisted. So a lane that calls it and is not in that map
  discards its tokens SILENTLY — no error, no log, just a zero that reads
  exactly like "this lane was not used".

  That has happened twice. `structural` and `scoped` shipped counted-by-nobody
  until `AddEditLadderTelemetry`, and `copy` did the same from ONE-PASS N5
  until Sep 16 2026. Both were found by somebody wondering why a number was
  zero, which is not a mechanism.

  This is the mechanism: drive each lane end to end — put usage in, write the
  row, read the column back out — and fail when one of them lands nowhere.
  A NEW LANE FAILS THIS TEST until its columns exist, which is the point.
  """
  use ExUnit.Case

  alias Autogenesis.{AI, GenerationCost, Repo}
  alias Autogenesis.AI.Cost

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "auxlane-#{unique}@example.com"})

    {:ok, build} =
      Autogenesis.Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: owner.id})

    {:ok, build: build}
  end

  test "every lane in AI.aux_lanes/0 lands on its own columns", %{build: build} do
    lanes = AI.aux_lanes()

    assert :copy in lanes, "the lane this test was written for is gone"
    assert length(lanes) == length(Enum.uniq(lanes))

    # Distinct numbers per lane, so a row that pools two lanes into one column
    # fails rather than coincidentally matching.
    numbered = Enum.with_index(lanes, 1)

    Cost.reset_usage()

    for {lane, i} <- numbered do
      AI.add_aux_usage(%{input_tokens: i * 100, output_tokens: i * 10}, lane)
    end

    Cost.record_generation_cost(build.id, "test", true)

    row = Repo.one!(from c in GenerationCost, where: c.build_id == ^build.id)

    for {lane, i} <- numbered do
      assert Map.fetch!(row, :"#{lane}_input_tokens") == i * 100,
             "#{lane} tokens went nowhere - is :#{lane} missing its columns, " <>
               "or is it pooled into another lane's?"

      assert Map.fetch!(row, :"#{lane}_output_tokens") == i * 10
      assert Map.fetch!(row, :"#{lane}_calls") == 1
      assert Map.fetch!(row, :"#{lane}_cost_micro_usd") > 0
    end
  end

  test "a lane nobody declared is still swallowed - which is why the list matters",
       %{build: build} do
    Cost.reset_usage()

    # The failure mode itself, pinned: this does not raise, it just vanishes.
    assert :ok = AI.add_aux_usage(%{input_tokens: 999, output_tokens: 999}, :not_a_lane)

    Cost.record_generation_cost(build.id, "test", true)

    row = Repo.one!(from c in GenerationCost, where: c.build_id == ^build.id)

    for lane <- AI.aux_lanes() do
      assert Map.fetch!(row, :"#{lane}_input_tokens") == 0
    end
  end
end
