defmodule Autogenesis.Repo.Migrations.CreatePublicationEvents do
  use Ecto.Migration

  # Telemetry for the My Page ↔ builds loop — one row per lifecycle event, so
  # the funnel survives even when a publication row is deleted on removal.
  #
  #   added      — a view was placed on the page (surface: capture_card | tray)
  #   declined   — an offered view was dismissed
  #   removed    — a placed section was taken off the page
  #   reconciled — the page was rebuilt to match the table (one LLM evolve;
  #                section_count = tiles present, for cost/richness correlation)
  #
  # Adoption / richness / time-to-publish come from the `publications` table
  # directly; this table adds the flow signals that table can't retain
  # (removals, and WHERE an add came from).
  def change do
    create table(:publication_events) do
      add :owner_id, :bigint
      add :source_build_id, :bigint
      add :view_id, :string
      add :event, :string, null: false
      add :surface, :string
      add :section_count, :integer

      timestamps(updated_at: false, type: :utc_datetime)
    end

    create index(:publication_events, [:event])
    create index(:publication_events, [:owner_id])
    create index(:publication_events, [:inserted_at])
  end
end
