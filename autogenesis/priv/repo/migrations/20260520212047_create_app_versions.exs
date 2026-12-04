defmodule Autogenesis.Repo.Migrations.CreateAppVersions do
  use Ecto.Migration

  def change do
    create table(:app_versions) do
      add :build_id, references(:builds, on_delete: :delete_all)
      add :prompt, :text
      add :raw_code, :text
      add :version_number, :integer

      timestamps(type: :utc_datetime)
    end
  end
end
