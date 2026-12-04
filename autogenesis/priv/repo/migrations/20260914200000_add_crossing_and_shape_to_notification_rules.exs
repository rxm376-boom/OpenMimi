defmodule Autogenesis.Repo.Migrations.AddCrossingAndShapeToNotificationRules do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.1 and §7 — three things, one pass.

  `last_matched`: whether the rule's clauses matched at its last evaluation.
  An alert fires when they go from not matching to matching, never while they
  stay matched. Every rule that has already fired is backfilled as matching, so
  deploying this does not re-send every alert that happens to be true today; a
  rule backfilled wrongly re-arms on its first false evaluation and costs one
  missed crossing at most.

  `shape`: the `Autogenesis.EventAlert` shape an event alert was compiled from,
  so "Change it" can re-preview from it. Not part of the dedup key (the clauses
  are the rule's identity); not in `params` (that would split the sweeper's
  one-fetch-per-viewer grouping).

  The scrub (§7 R1): both fire paths used to write an event rule's facts into
  the page's SHARED state under `"event"`, which pushed host-only facts to every
  guest. The writers are fixed; this removes the snapshots already saved, on
  builds that have event rules and whose tree never reads `$state.event`.
  """
  use Ecto.Migration

  def up do
    alter table(:notification_rules) do
      add :last_matched, :boolean, default: false, null: false
      add :shape, :map
    end

    flush()

    execute("UPDATE notification_rules SET last_matched = true WHERE last_fired_at IS NOT NULL")

    execute("""
    UPDATE build_stores AS s
    SET value = s.value - 'event'
    FROM builds AS b
    WHERE s.build_id = b.id
      AND s.key = 'app_state'
      AND s.value ? 'event'
      AND COALESCE(b.raw_code, '') NOT LIKE '%$state.event%'
      AND EXISTS (
        SELECT 1 FROM notification_rules r
        WHERE r.build_id = b.id AND r.topic = 'event'
      )
    """)
  end

  def down do
    alter table(:notification_rules) do
      remove :last_matched
      remove :shape
    end
  end
end
