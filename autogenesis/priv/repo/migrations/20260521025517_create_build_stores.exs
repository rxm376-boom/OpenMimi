defmodule Autogenesis.Repo.Migrations.CreateBuildStores do
  use Ecto.Migration

  def change do
    create table(:build_stores) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :key, :string, null: false
      add :value, :map, default: %{}

      timestamps()
    end

    # Enforce that a build can only have one specific key at a time
    create unique_index(:build_stores, [:build_id, :key])
  end
end