defmodule Autogenesis.Repo.Migrations.CreateBuildDataSnapshots do
  use Ecto.Migration
 
  def change do
    create table(:build_data_snapshots) do
      add :topic, :string, null: false
      add :params_hash, :string, null: false
      add :data, :text, null: false
      add :captured_at, :utc_datetime, null: false
 
      timestamps(updated_at: false)
    end
 
    create index(:build_data_snapshots, [:topic, :params_hash, :captured_at])
  end
end