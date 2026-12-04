defmodule Autogenesis.SavedPlaces.SavedPlace do
  @moduledoc """
  One place a host saved: a name, the street and its pin, and how to get in.
  See `Autogenesis.SavedPlaces`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @name_max 80
  @address_max 240
  @note_max 400

  schema "saved_places" do
    belongs_to :user, Autogenesis.Accounts.User
    field :name, :string
    field :address, :string
    field :lat, :float
    field :lon, :float
    field :arrival_note, :string
    field :starts_events, :boolean, default: false
    field :last_used_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def name_max, do: @name_max

  @doc "Insert/edit. The context has already trimmed; this is the backstop."
  def changeset(place, attrs) do
    place
    |> cast(attrs, [:user_id, :name, :address, :lat, :lon, :arrival_note, :starts_events, :last_used_at])
    |> validate_required([:user_id, :name])
    |> validate_length(:name, min: 1, max: @name_max)
    |> validate_length(:address, max: @address_max)
    |> validate_length(:arrival_note, max: @note_max)
    |> validate_number(:lat, greater_than_or_equal_to: -90, less_than_or_equal_to: 90)
    |> validate_number(:lon, greater_than_or_equal_to: -180, less_than_or_equal_to: 180)
    |> foreign_key_constraint(:user_id)
    |> unique_constraint(:user_id, name: :saved_places_one_start_per_user)
  end
end
