defmodule Autogenesis.Repo.Migrations.CreateBuildActivityPreferences do
  use Ecto.Migration

  def change do
    create table(:build_activity_preferences) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :show_activity, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:build_activity_preferences, [:build_id, :user_id])
    create index(:build_activity_preferences, [:user_id])
  end
end
