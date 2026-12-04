defmodule Autogenesis.Repo.Migrations.AddVibeToGenerationCosts do
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :vibe, :string
    end
  end
end
