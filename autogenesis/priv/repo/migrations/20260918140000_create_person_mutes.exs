defmodule Autogenesis.Repo.Migrations.CreatePersonMutes do
  @moduledoc """
  MUTE A PERSON (PERSON-MUTE, Sep 18 2026).

  One row: `user_id` does not want to be bothered by `muted_user_id`. Not a
  block – nothing about the muted person changes, and they are never told.
  What they send still arrives, silently: a row in the list, no push, no
  email, no badge. See `Autogenesis.PersonMutes`.
  """
  use Ecto.Migration

  def change do
    create table(:person_mutes) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :muted_user_id, references(:users, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:person_mutes, [:user_id, :muted_user_id])
    create index(:person_mutes, [:muted_user_id])
  end
end
