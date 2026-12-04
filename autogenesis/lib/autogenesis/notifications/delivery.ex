defmodule Autogenesis.Notifications.Delivery do
  @moduledoc """
  One row per fired-rule delivery to a user. Immutable except for the
  `read_at` field, which flips from nil to a timestamp when the user
  marks the alert read.
  """

  use Ecto.Schema
  import Ecto.Changeset

  # We manage inserted_at ourselves to match the dispatch_events pattern
  # and to avoid the unused updated_at field.
  @primary_key {:id, :id, autogenerate: true}

  schema "notification_deliveries" do
    field :user_id, :integer
    field :rule_id, :integer
    field :build_id, :integer
    field :topic, :string
    field :message, :string
    field :data, :map, default: %{}
    field :read_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
  end

  def insert_changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [:user_id, :rule_id, :build_id, :topic, :message, :data, :read_at, :inserted_at])
    |> validate_required([:user_id, :message, :inserted_at])
  end

  def mark_read_changeset(delivery, read_at \\ DateTime.utc_now()) do
    change(delivery, %{read_at: read_at})
  end
end