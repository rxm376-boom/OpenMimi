defmodule Autogenesis.DataSnapshots.Snapshot do
  use Ecto.Schema
  import Ecto.Changeset
 
  schema "build_data_snapshots" do
    field :topic, :string
    field :params_hash, :string
    field :data, :string
    field :captured_at, :utc_datetime
 
    timestamps(updated_at: false)
  end
 
  def changeset(snapshot, attrs) do
    snapshot
    |> cast(attrs, [:topic, :params_hash, :data, :captured_at])
    |> validate_required([:topic, :params_hash, :data, :captured_at])
  end
end