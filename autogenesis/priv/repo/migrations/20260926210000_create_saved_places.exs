defmodule Autogenesis.Repo.Migrations.CreateSavedPlaces do
  @moduledoc """
  SAVED PLACES (owner, Sep 26 2026). A host keeps the places they run events
  at – a name, the street, the pin and how to get in – and picks one on any
  event in a tap. One may be marked "Start events with this address"; every
  event they create after that starts there (unless the sentence names another
  of their places). A place is the host's, not an event's, so it hangs off the
  user and goes with the account (`on_delete: :delete_all`).

  At most one "start events" place per host is a DATABASE rule (the partial
  unique index), the same guard saved looks keep for their default.
  """
  use Ecto.Migration

  def change do
    create table(:saved_places) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :address, :string
      add :lat, :float
      add :lon, :float
      add :arrival_note, :text
      add :starts_events, :boolean, null: false, default: false
      # When an event last used it: the order its chips are offered in, and
      # the tie-break when a sentence could mean two of them.
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:saved_places, [:user_id])

    create unique_index(:saved_places, [:user_id],
             where: "starts_events",
             name: :saved_places_one_start_per_user
           )
  end
end
