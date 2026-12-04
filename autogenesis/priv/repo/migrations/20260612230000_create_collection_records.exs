defmodule Autogenesis.Repo.Migrations.CreateCollectionRecords do
  use Ecto.Migration

  def change do
    # One row per durable-collection record. Replaces the single-JSONB-blob-
    # per-collection model in build_stores ("collection:<name>" keys), which
    # rewrote the ENTIRE array on every insert/update/delete. Legacy blobs
    # are lifted into this table lazily on first touch (see
    # Autogenesis.Collections.ensure_migrated/2).
    create table(:collection_records) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :collection, :string, null: false
      add :record_id, :string, null: false
      add :data, :map, null: false, default: %{}
      # Mirrors data["created_by"] for indexed per-user queries in shared apps.
      add :created_by, :integer

      timestamps()
    end

    create index(:collection_records, [:build_id, :collection])
    create index(:collection_records, [:build_id, :collection, :created_by])
    create unique_index(:collection_records, [:build_id, :collection, :record_id])
  end
end
