defmodule Autogenesis.Repo.Migrations.CreateBuildFailures do
  use Ecto.Migration

  # One row each time a build/evolve does NOT ship a real app — the queryable
  # answer to "why did build X fail" that the logs alone used to hold. Covers
  # every failure mode:
  #   stage = "llm_error"            — the model call itself errored/timed out
  #           "validation_exhausted" — fix_code loop hit the 3-retry breaker
  #           "json_exhausted"       — output never parsed after retries
  #           "crash"                — an exception in the generation job
  # `reason` is the human-readable detail (top validator errors / exception
  # message). Distinct from build_validation_failures, which logs the per-pass
  # validator categories for builds that DID eventually succeed-or-fallback.
  def change do
    create table(:build_failures) do
      add :build_id, :integer
      add :kind, :string
      add :stage, :string, null: false
      add :reason, :text
      add :model, :string
      add :attempt, :integer
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:build_failures, [:build_id])
    create index(:build_failures, [:stage])
  end
end
