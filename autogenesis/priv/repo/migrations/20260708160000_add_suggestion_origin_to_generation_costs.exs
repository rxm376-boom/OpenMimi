defmodule Autogenesis.Repo.Migrations.AddSuggestionOriginToGenerationCosts do
  use Ecto.Migration

  # Did an evolve start from a tapped suggestion chip, and which one. Powers the
  # anti-laziness monitor: chip uptake + whether chip-originated edits get kept.
  def change do
    alter table(:generation_costs) do
      add :from_suggestion, :boolean, default: false, null: false
      add :suggestion_text, :text
    end

    create index(:generation_costs, [:from_suggestion])
  end
end
