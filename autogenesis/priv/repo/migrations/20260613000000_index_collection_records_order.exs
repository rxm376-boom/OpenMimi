defmodule Autogenesis.Repo.Migrations.IndexCollectionRecordsOrder do
  use Ecto.Migration

  # collection_records.list/2 and the pushed query path order by
  # (inserted_at, id) within a (build_id, collection). This composite index
  # lets Postgres return rows already ordered (index scan) instead of sorting
  # the whole collection on every read — the difference between snappy and
  # sluggish once a collection gets large.
  def change do
    create index(:collection_records, [:build_id, :collection, :inserted_at, :id])
  end
end
