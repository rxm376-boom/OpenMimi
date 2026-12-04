defmodule Autogenesis.Repo.Migrations.AddRevertSignalToGenerationCosts do
  use Ecto.Migration

  # Acceptance signal: did the owner undo this change right after making it, and
  # how long it survived. reverted_within_ms is nullable (nil = never reverted).
  def change do
    alter table(:generation_costs) do
      add :reverted, :boolean, default: false, null: false
      add :reverted_within_ms, :bigint
    end

    create index(:generation_costs, [:kind, :reverted])
  end
end
