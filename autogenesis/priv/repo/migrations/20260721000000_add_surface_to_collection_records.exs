defmodule Autogenesis.Repo.Migrations.AddSurfaceToCollectionRecords do
  use Ecto.Migration

  # PHASE 1 of per-surface state isolation — schema only, provably a no-op.
  #
  # Adds a `surface` dimension to durable collections so a profile build's three
  # tabs (Personal = "private", My Page = "internal", My Links = "external") can
  # hold independent rows under the same collection name. The column defaults to
  # "internal", so every existing row and every existing caller (which pass no
  # surface, i.e. "internal") behaves exactly as before. Isolation goes live in
  # Phase 2, when writers start passing a real surface.

  def up do
    # Postgres backfills existing rows with the default in a single statement.
    alter table(:collection_records) do
      add :surface, :string, null: false, default: "internal"
    end

    # Uniqueness becomes per-surface: two surfaces of the same build may each
    # hold the same (collection, record_id) independently.
    drop unique_index(:collection_records, [:build_id, :collection, :record_id])
    create unique_index(:collection_records, [:build_id, :surface, :collection, :record_id])

    # Surface-scoped hot paths: list/query filter, and insertion-ordered reads,
    # both now key on (build_id, surface, collection).
    create index(:collection_records, [:build_id, :surface, :collection])
    create index(:collection_records, [:build_id, :surface, :collection, :inserted_at, :id])
  end

  def down do
    drop index(:collection_records, [:build_id, :surface, :collection, :inserted_at, :id])
    drop index(:collection_records, [:build_id, :surface, :collection])
    drop unique_index(:collection_records, [:build_id, :surface, :collection, :record_id])
    create unique_index(:collection_records, [:build_id, :collection, :record_id])

    alter table(:collection_records) do
      remove :surface
    end
  end
end
