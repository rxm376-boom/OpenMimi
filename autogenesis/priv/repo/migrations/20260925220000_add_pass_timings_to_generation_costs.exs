defmodule Autogenesis.Repo.Migrations.AddPassTimingsToGenerationCosts do
  @moduledoc """
  LLM-CALLS-PLAN B (owner, Sep 25 2026): how long a new event's copy pass and
  ideas pass each took. The page is handed over when both are done – so the
  host never sees its words change – and these say which one they waited on.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :copy_ms, :integer
      add :ideas_ms, :integer
    end
  end
end
