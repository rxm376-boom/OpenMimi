defmodule Autogenesis.Repo.Migrations.CreateBuildEvents do
  use Ecto.Migration

  def change do
    # Append-only build lifecycle facts. Deliberately NO foreign key to builds:
    # these rows must survive build deletion (that is their entire purpose).
    create table(:build_events) do
      add :build_id, :integer, null: false
      add :owner_id, :integer
      add :event, :string, null: false
      add :at, :utc_datetime, null: false
      add :props, :map, default: %{}
    end

    create index(:build_events, [:build_id, :at])
    create index(:build_events, [:owner_id, :at])
    create index(:build_events, [:event, :at])
  end
end
