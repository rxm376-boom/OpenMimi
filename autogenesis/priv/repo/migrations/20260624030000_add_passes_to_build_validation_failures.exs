defmodule Autogenesis.Repo.Migrations.AddPassesToBuildValidationFailures do
  use Ecto.Migration

  # Schema drift repair: a deployed build_validation_failures table was created
  # before `passes` (and possibly other) columns were part of the create
  # migration, so inserts blew up with "column passes does not exist" and crashed
  # builds. Add every column the schema expects, idempotently, so any drift is
  # healed without caring what's already there.
  def change do
    alter table(:build_validation_failures) do
      add_if_not_exists :model, :string
      add_if_not_exists :first_pass_categories, {:array, :string}, default: []
      add_if_not_exists :json_error, :boolean, default: false, null: false
      add_if_not_exists :retries_used, :integer, default: 0, null: false
      add_if_not_exists :passes, {:array, :map}, default: []
      add_if_not_exists :success, :boolean, default: true, null: false
    end
  end
end
