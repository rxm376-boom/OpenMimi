defmodule Autogenesis.Repo.Migrations.AddIntakeTelemetryToGenerationCosts do
  use Ecto.Migration

  # Haiku helper-lane telemetry: the intake triage pass and the targeted
  # prop-splice edits/fixes run on Anthropic Haiku, separately from the build
  # backend. Their usage/cost lands in these columns; `targeted` marks evolves
  # that shipped via the prop-splice lane instead of a full regeneration.
  def change do
    alter table(:generation_costs) do
      add :intake_input_tokens, :integer, default: 0, null: false
      add :intake_output_tokens, :integer, default: 0, null: false
      add :intake_cost_micro_usd, :bigint, default: 0, null: false
      add :targeted, :boolean, default: false, null: false
    end
  end
end
