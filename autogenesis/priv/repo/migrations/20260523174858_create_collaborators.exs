defmodule Autogenesis.Repo.Migrations.CreateCollaborators do
  use Ecto.Migration

  def change do
    create table(:collaborators) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    # A user can only be invited to the same app once
    create unique_index(:collaborators, [:build_id, :user_id])
  end
end