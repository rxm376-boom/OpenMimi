defmodule Autogenesis.MessageReads.Read do
  use Ecto.Schema
  import Ecto.Changeset
 
  schema "build_message_reads" do
    field :user_id, :integer
    field :build_id, :integer
    field :last_read_message_id, :integer, default: 0
 
    timestamps()
  end
 
  def changeset(read, attrs) do
    read
    |> cast(attrs, [:user_id, :build_id, :last_read_message_id])
    |> validate_required([:user_id, :build_id, :last_read_message_id])
    |> unique_constraint([:user_id, :build_id])
  end
end