defmodule Autogenesis.Sandbox.MemoryApproval do
  @moduledoc """
  One photograph a host has decided about, on one event.

  The row IS the permission — see the migration for why this is a side table
  and not a field on the picture's own row. `media_ref` is the page's own row
  id, read through the `memories` pointer; `approved_by` is the member key of
  whoever let it through, or nil when the platform approved it in the batch
  that runs as the gate is switched on.

  `state` is `approved` or `hidden` (Sep 16 2026, reversing §10's "no
  rejected state" — see the migration `20260916230000`). The invariant did
  not move: visible to others IF AND ONLY IF this row says `approved`. No row
  is "waiting"; `hidden` is a host's "Keep it hidden" or a taken-back
  approval, which the person who added it still sees and the desk no longer
  counts. `hidden_by` / `hidden_at` record the last hide; `approved_by` /
  `updated_at` the last approval.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @states ~w(approved hidden)

  schema "memory_approvals" do
    belongs_to :build, Autogenesis.Sandbox.Build

    field :media_ref, :string
    field :approved_by, :string
    field :state, :string, default: "approved"
    field :hidden_by, :string
    field :hidden_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(approval, attrs) do
    approval
    |> cast(attrs, [:build_id, :media_ref, :approved_by, :state, :hidden_by, :hidden_at])
    |> validate_required([:build_id, :media_ref, :state])
    |> validate_inclusion(:state, @states)
    |> validate_length(:media_ref, max: 200)
    |> validate_length(:approved_by, max: 200)
    |> validate_length(:hidden_by, max: 200)
    |> unique_constraint([:build_id, :media_ref])
  end
end
