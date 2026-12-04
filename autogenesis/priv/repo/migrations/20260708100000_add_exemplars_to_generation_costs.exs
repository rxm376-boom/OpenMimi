defmodule Autogenesis.Repo.Migrations.AddExemplarsToGenerationCosts do
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      # Template slugs injected as few-shot exemplars for this generation.
      add :exemplars, {:array, :string}, default: []
    end
  end
end
