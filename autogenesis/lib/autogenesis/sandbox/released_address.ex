defmodule Autogenesis.Sandbox.ReleasedAddress do
  @moduledoc """
  A custom address after its event became a memory (PUBLIC-MEMORIES-PLAN).

  A memory lives at its host's path, `mimi.example/<handle>/<event>`, which
  never breaks, so the short name goes back to everybody. This row is what
  keeps that from breaking the old links: while it is young the name still
  reaches the event it pointed at, and nobody else may claim it.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "released_addresses" do
    belongs_to :build, Autogenesis.Sandbox.Build

    field :slug, :string
    field :released_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(row, attrs) do
    row
    |> cast(attrs, [:slug, :build_id, :released_at])
    |> validate_required([:slug, :build_id, :released_at])
    |> unique_constraint(:slug)
  end
end
