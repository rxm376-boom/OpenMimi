defmodule Autogenesis.Repo.Migrations.UniqueAppVersions do
  use Ecto.Migration

  def up do
    # The pre-fix double-persist (persist_evolution ran once per open owner
    # socket) could leave duplicate (build_id, version_number) rows. Keep the
    # earliest row of each pair, then lock the invariant in with a unique
    # index so any future race fails loudly instead of duplicating history.
    execute """
    DELETE FROM app_versions a
    USING app_versions b
    WHERE a.build_id = b.build_id
      AND a.version_number = b.version_number
      AND a.id > b.id
    """

    create unique_index(:app_versions, [:build_id, :version_number],
             name: :app_versions_build_version_unique_idx
           )
  end

  def down do
    drop index(:app_versions, [:build_id, :version_number],
           name: :app_versions_build_version_unique_idx
         )
  end
end
