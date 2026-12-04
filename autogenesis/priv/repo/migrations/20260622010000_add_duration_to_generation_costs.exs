defmodule Autogenesis.Repo.Migrations.AddDurationToGenerationCosts do
  use Ecto.Migration

  # Total wall-clock (ms) for the whole generation — all tool-loop turns + fix
  # retries. Nullable: pre-existing rows have no timing. Combine with `calls` for
  # avg per-round-trip latency, and GROUP BY `model` to compare model speed.
  def change do
    alter table(:generation_costs) do
      add :duration_ms, :integer
    end
  end
end
