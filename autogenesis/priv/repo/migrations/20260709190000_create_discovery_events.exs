defmodule Autogenesis.Repo.Migrations.CreateDiscoveryEvents do
  use Ecto.Migration

  # One row per SUBMISSION that originated from a discovery surface — the
  # unified funnel across every "the platform showed me what to ask for"
  # entry point:
  #
  #   build_chip      — Edit Mode suggestion chip (evolve)
  #   idea_card       — Edit Mode "Ideas" capability card (evolve)
  #   automation_chip — Automations & Notifications suggested prompt
  #   page_idea_chip  — My Page creation starter chip
  #   instant_start   — My Page "ready-made page" button
  #
  # generation_costs.from_suggestion keeps powering the kept-vs-reverted
  # analysis for evolves; this table is the cross-surface view:
  #
  #   SELECT surface, count(*) FROM discovery_events GROUP BY 1;
  #   SELECT surface, avg(CASE WHEN edited THEN 1 ELSE 0 END)
  #   FROM discovery_events WHERE edited IS NOT NULL GROUP BY 1;
  def change do
    create table(:discovery_events) do
      add :user_id, :bigint
      add :build_id, :bigint
      add :surface, :string, null: false
      # The chip phrase or card id that was tapped.
      add :suggestion, :text
      # What was actually submitted (may differ — the fill-don't-submit
      # pattern invites editing).
      add :prompt, :text
      # Whether the user changed the prefilled text before sending. NULL when
      # not comparable (e.g. idea cards carry an id, not the phrase).
      add :edited, :boolean

      timestamps(updated_at: false, type: :utc_datetime)
    end

    create index(:discovery_events, [:surface])
    create index(:discovery_events, [:build_id])
    create index(:discovery_events, [:user_id])
  end
end
