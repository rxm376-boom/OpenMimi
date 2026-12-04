defmodule Autogenesis.Repo.Migrations.WarehouseV2 do
  use Ecto.Migration

  @moduledoc """
  Warehouse v2: turn the append-only warehouse_cache table into a real
  upsert cache.

    1. add expires_at (nullable — nil means the caller owns freshness)
    2. dedupe: keep only the newest row per (topic, lookup_keys) — required
       before the unique index can be created over historical data
    3. unique index on (topic, lookup_keys) — the upsert target
    4. GIN index on lookup_keys — the @> containment lookup has been a
       sequential scan since day one
    5. (topic, inserted_at desc) — the ordered lookup path
  """

  def up do
    alter table(:warehouse_cache) do
      add :expires_at, :naive_datetime
    end

    # Keep the newest row per (topic, lookup_keys); ctid disambiguates
    # same-second inserts (v1 truncated timestamps to the second).
    execute """
    DELETE FROM warehouse_cache a
    USING warehouse_cache b
    WHERE a.topic = b.topic
      AND a.lookup_keys = b.lookup_keys
      AND (a.inserted_at < b.inserted_at
           OR (a.inserted_at = b.inserted_at AND a.ctid < b.ctid))
    """

    create unique_index(:warehouse_cache, [:topic, :lookup_keys],
             name: :warehouse_cache_topic_lookup_keys_index
           )

    execute "CREATE INDEX IF NOT EXISTS warehouse_cache_lookup_keys_gin ON warehouse_cache USING GIN (lookup_keys)"

    create index(:warehouse_cache, [:topic, "inserted_at DESC"],
             name: :warehouse_cache_topic_inserted_at_index
           )
  end

  def down do
    drop_if_exists index(:warehouse_cache, [:topic, "inserted_at DESC"],
                     name: :warehouse_cache_topic_inserted_at_index
                   )

    execute "DROP INDEX IF EXISTS warehouse_cache_lookup_keys_gin"

    drop_if_exists unique_index(:warehouse_cache, [:topic, :lookup_keys],
                     name: :warehouse_cache_topic_lookup_keys_index
                   )

    alter table(:warehouse_cache) do
      remove :expires_at
    end
  end
end
