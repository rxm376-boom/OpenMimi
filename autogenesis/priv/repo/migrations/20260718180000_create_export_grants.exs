defmodule Autogenesis.Repo.Migrations.CreateExportGrants do
  use Ecto.Migration

  # Phase 5 (SPEC_audience_tiers.md): component-level cross-app export grants.
  # A row = the owner made ONE component (keyed by its stable nid) available
  # to apps outside this build. Default OFF is the absence of a row. Stored
  # server-side — never in the AST — so model round-trips can't drop a grant
  # and version restores can't resurrect one.
  def change do
    create table(:export_grants) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :nid, :string, null: false

      timestamps()
    end

    create unique_index(:export_grants, [:build_id, :nid])
  end
end
