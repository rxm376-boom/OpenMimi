defmodule Autogenesis.Sandbox.CollectionRecord do
  @moduledoc """
  One durable-collection record (see Autogenesis.Collections). `data` is the
  full string-keyed record map as apps see it; `record_id` mirrors data["id"]
  for the unique index, and `created_by` mirrors data["created_by"] for
  indexed per-user queries.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "collection_records" do
    field :build_id, :integer
    # Which audience surface owns this row: "internal" (the base) or
    # "external" (link/public viewers).
    # Defaults to "internal" so pre-isolation rows and callers are unchanged.
    field :surface, :string, default: "internal"
    field :collection, :string
    field :record_id, :string
    field :data, :map, default: %{}
    field :created_by, :integer

    timestamps()
  end

  def changeset(record, attrs) do
    record
    |> cast(attrs, [:build_id, :surface, :collection, :record_id, :data, :created_by])
    |> validate_required([:build_id, :surface, :collection, :record_id, :data])
  end
end
