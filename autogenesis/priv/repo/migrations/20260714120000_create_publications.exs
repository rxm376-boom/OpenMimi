defmodule Autogenesis.Repo.Migrations.CreatePublications do
  use Ecto.Migration

  # One row per DECISION a user made about showing an app's data on their
  # public My Page — the consent record for the My Page ↔ builds loop.
  #
  # Only DECIDED views are stored (status placed | declined | paused); the set
  # of AVAILABLE views is computed deterministically at read time by
  # Autogenesis.PublishableViews, so we never persist a row per offer.
  #
  # This is a SEPARATE axis from builds.visibility: a fully PRIVATE app can
  # still publish a summary tile to the owner's public page. The publication
  # is the boundary — combined with the runtime app_data SAME-OWNER rule, a
  # section can only ever read the page owner's OWN app data.
  #
  #   SELECT count(*) FROM publications WHERE status = 'placed';        -- page richness
  #   SELECT count(DISTINCT source_build_id) FROM publications;         -- publish reach
  def change do
    create table(:publications) do
      add :owner_id, references(:users, on_delete: :delete_all), null: false
      # The app the data comes from. Delete the app -> the publication (and the
      # section's data flow) goes with it.
      add :source_build_id, references(:builds, on_delete: :delete_all), null: false
      add :collection, :string, null: false
      # Stable id of the deterministic view (e.g. "workouts.streak").
      add :view_id, :string, null: false
      add :label, :string
      # "stat" | "chart" | "log" | "gallery"
      add :render_kind, :string, null: false, default: "stat"
      # "summary" (aggregates leave) | "detail" (rows leave — deferred, gated).
      add :sensitivity, :string, null: false, default: "summary"
      # The SERVER-PINNED app_data spec (build_id + collection + summary op)
      # embedded verbatim into the placement evolve. Nullable at the DB layer;
      # the changeset always provides it.
      add :config, :map
      # "placed" (live on the page) | "declined" (dismissed — suppress nudges)
      # | "paused" (source schema changed; needs attention).
      add :status, :string, null: false, default: "placed"
      # Best-effort id of the placed section node, when the evolve tags one.
      add :section_id, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:publications, [:owner_id, :source_build_id, :collection, :view_id],
             name: :publications_owner_view_unique_idx
           )

    create index(:publications, [:owner_id])
    create index(:publications, [:source_build_id])
    create index(:publications, [:status])
  end
end
