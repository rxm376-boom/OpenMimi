defmodule Autogenesis.Repo.Migrations.CreatePageViews do
  use Ecto.Migration

  # Traffic capture for public My Pages: one row per visit (a non-owner opening
  # someone's profile page). Replaces the retired publications-loop metrics.
  def change do
    create table(:page_views) do
      add :page_build_id, references(:builds, on_delete: :delete_all), null: false
      add :viewer_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:page_views, [:page_build_id])
    create index(:page_views, [:page_build_id, :inserted_at])
  end
end
