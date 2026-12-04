defmodule Autogenesis.Sandbox.Attendance do
  @moduledoc """
  You were at this event when it happened, and you are no longer on it.

  Written by `Autogenesis.Memberships.release/3` at the moment membership ends
  on an event that has already happened. Never a permission: see the migration.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @reasons ~w(removed left)

  schema "attendances" do
    belongs_to :build, Autogenesis.Sandbox.Build
    belongs_to :user, Autogenesis.Accounts.User

    field :released_at, :utc_datetime
    field :reason, :string, default: "removed"

    timestamps(type: :utc_datetime)
  end

  def changeset(attendance, attrs) do
    attendance
    |> cast(attrs, [:build_id, :user_id, :released_at, :reason])
    |> validate_required([:build_id, :user_id, :released_at])
    |> validate_inclusion(:reason, @reasons)
    |> unique_constraint([:build_id, :user_id])
  end

  def reasons, do: @reasons
end
