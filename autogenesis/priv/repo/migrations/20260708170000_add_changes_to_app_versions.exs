defmodule Autogenesis.Repo.Migrations.AddChangesToAppVersions do
  use Ecto.Migration

  # Plain-language what-changed summary per version ({added,changed,removed}) —
  # a readable edit history. nil for baseline/original versions.
  def change do
    alter table(:app_versions) do
      add :changes, :map
    end
  end
end
