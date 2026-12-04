defmodule Autogenesis.Repo.Migrations.CreateSavedSections do
  use Ecto.Migration

  def change do
    create table(:saved_sections, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :fragment, :map, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:saved_sections, [:user_id])
  end
end
