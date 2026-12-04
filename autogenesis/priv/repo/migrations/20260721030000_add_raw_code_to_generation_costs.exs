defmodule Autogenesis.Repo.Migrations.AddRawCodeToGenerationCosts do
  use Ecto.Migration

  # The produced AST, alongside the prompt that produced it — one table now
  # answers "what did this LLM call take in and put out" for EVERY lane,
  # including draft-session edits whose AST previously lived only in the
  # transient draft row. TOAST keeps big documents off the hot row pages;
  # if growth ever matters, prune old raw_code with the DataPruner.
  def change do
    alter table(:generation_costs) do
      add :raw_code, :text
    end
  end
end
