defmodule Autogenesis.Repo.Migrations.CreateGenerationCosts do
  use Ecto.Migration

  # One row per generation EVENT (a build or an evolve), not per build — a build
  # is evolved repeatedly, so cost is event-scoped. Tokens are summed across all
  # the Claude calls a single generation makes (tool-loop turns, forced-final,
  # and every fix_code retry). cost_micro_usd = millionths of a US dollar
  # (integer money; $0.0234 -> 23_400). Rows are written even on failure so the
  # cost of failed/fallback builds is visible.
  def change do
    create table(:generation_costs) do
      add :build_id, :integer
      add :kind, :string, null: false
      add :model, :string
      add :input_tokens, :integer, null: false, default: 0
      add :output_tokens, :integer, null: false, default: 0
      add :cache_write_tokens, :integer, null: false, default: 0
      add :cache_read_tokens, :integer, null: false, default: 0
      add :calls, :integer, null: false, default: 0
      add :cost_micro_usd, :integer, null: false, default: 0
      add :success, :boolean, null: false, default: true
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:generation_costs, [:build_id])
    create index(:generation_costs, [:inserted_at])
  end
end
