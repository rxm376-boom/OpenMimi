defmodule Autogenesis.SavedLooks.SavedLook do
  @moduledoc """
  One look a host saved: a name and a COMPLETE, sanitized theme token map
  (`Autogenesis.SavedLooks.complete/1`). See `Autogenesis.SavedLooks`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @name_max 40

  schema "saved_looks" do
    belongs_to :user, Autogenesis.Accounts.User
    field :name, :string
    field :theme, :map, default: %{}
    field :is_default, :boolean, default: false

    timestamps(type: :utc_datetime)
  end

  def name_max, do: @name_max

  @doc "Insert/rename. The context has already trimmed and completed; this is the backstop."
  def changeset(look, attrs) do
    look
    |> cast(attrs, [:user_id, :name, :theme, :is_default])
    |> validate_required([:user_id, :name, :theme])
    |> validate_length(:name, min: 1, max: @name_max)
    |> foreign_key_constraint(:user_id)
    |> unique_constraint(:user_id, name: :saved_looks_one_default_per_user)
  end
end
