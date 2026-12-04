defmodule Autogenesis.Repo.Migrations.AddEditmodeSignalsToGenerationCosts do
  use Ecto.Migration

  # Analysis signals for conversational evolve / Edit Mode. All added with
  # safe defaults so existing rows and in-flight writes remain valid; ast_bytes
  # is nullable (nil = size was unavailable, distinct from a real 0).
  def change do
    alter table(:generation_costs) do
      add :theme_only, :boolean, default: false, null: false
      add :fix_code_retries, :integer, default: 0, null: false
      add :recent_context_count, :integer, default: 0, null: false
      add :ast_bytes, :integer
    end

    # Fast slicing of the common analysis cuts (kind + theme split over time).
    create index(:generation_costs, [:kind, :theme_only])
  end
end
