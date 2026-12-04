defmodule Autogenesis.Repo.Migrations.CreateBuildValidationFailures do
  use Ecto.Migration

  # One row per generation that needed at least one fix_code retry (i.e. the AST
  # failed validation on the first post-repair pass). Clean first-pass builds
  # write NO row, so counting this table against generation_costs gives the
  # fix_code RATE, and unnesting first_pass_categories gives the per-validator
  # failure histogram (syntactic `json` vs the semantic validators) that should
  # drive the next round of deterministic-repair work.
  def change do
    create table(:build_validation_failures) do
      add :build_id, :integer
      add :kind, :string
      add :model, :string
      add :first_pass_categories, {:array, :string}, default: []
      add :json_error, :boolean, default: false, null: false
      add :retries_used, :integer, default: 0, null: false
      # Full retry-by-retry trail: one jsonb object per failed pass,
      # %{"retry", "categories", "errors"} (or %{"retry","json_error","errors"}).
      add :passes, {:array, :map}, default: []
      add :success, :boolean, default: true, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:build_validation_failures, [:build_id])
    create index(:build_validation_failures, [:model])
  end
end
