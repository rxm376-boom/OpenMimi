defmodule Autogenesis.Repo.Migrations.CreateWarehouseCache do
  use Ecto.Migration

  def change do
    create table(:warehouse_cache) do
      add :topic, :string, null: false
      # :map in Ecto translates to JSONB in Postgres
      add :lookup_keys, :map, default: %{} 
      add :payload, :map, null: false

      timestamps()
    end

    # The GIN Index: This is the Postgres magic that makes querying JSON instantly fast
    create index(:warehouse_cache, [:lookup_keys], using: "GIN")
    create index(:warehouse_cache, [:topic])
  end
end