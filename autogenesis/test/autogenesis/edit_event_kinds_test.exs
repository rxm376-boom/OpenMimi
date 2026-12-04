defmodule Autogenesis.EditEventKindsTest do
  @moduledoc """
  WALK-LOG journey 7: adding "Your logo" from the block list logged
  `edit_event insert failed: kind is invalid`. `draft_node_op` records every
  op as "node_<op>", and only delete and the two moves were allowed – so every
  insert, restyle and drag went uncounted in the table that answers whether
  the hands-on door earns its place.
  """
  use ExUnit.Case

  import Ecto.Query
  alias Autogenesis.{EditEvent, Repo}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  test "every node op the edit bar sends is a kind the table takes" do
    build_id = System.unique_integer([:positive])

    for op <- ~w(delete move_up move_down set_style insert move_node) do
      assert :ok = EditEvent.record(%{build_id: build_id, kind: "node_#{op}", node_type: "Section"})
    end

    kinds = Repo.all(from e in EditEvent, where: e.build_id == ^build_id, select: e.kind)
    assert Enum.sort(kinds) == Enum.sort(~w(node_delete node_move_up node_move_down node_set_style node_insert node_move_node))
  end
end
