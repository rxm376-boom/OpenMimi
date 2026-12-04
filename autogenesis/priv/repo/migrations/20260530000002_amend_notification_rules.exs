defmodule Autogenesis.Repo.Migrations.AmendNotificationRules do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      # Where the sweeper writes the resolved data into the build's app_state.
      # The miniapp's UI binds to "$state.<target_state_key>". Required so we
      # always have somewhere to put the value when a rule fires.
      add :target_state_key, :string, null: false, default: "live_data"

      # Stable hash key for dedup. Computed at insert time from
      # (topic, normalized_params, trigger_expression, target_state_key).
      # Default is the empty string for backfill compatibility, but new rows
      # always set it. We use the column rather than a multi-column unique
      # index over topic/params/expression because params is a json/map field
      # and Postgres unique indexes on jsonb are awkward and version-dependent.
      add :dedup_key, :string, null: false, default: ""
    end

    # The unique index. If you have existing rows from the prior migration,
    # they'll all share dedup_key="" and conflict — backfill before running
    # this in prod. In dev with no data, this is a no-op.
    create unique_index(
             :notification_rules,
             [:user_id, :build_id, :dedup_key],
             name: :notification_rules_user_build_dedup_idx
           )
  end
end
