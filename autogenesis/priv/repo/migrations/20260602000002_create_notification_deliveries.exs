defmodule Autogenesis.Repo.Migrations.CreateNotificationDeliveries do
  use Ecto.Migration

  def change do
    # Persisted delivery log for fired rules. One row per delivery to a
    # specific user. This is what powers:
    #   - the "Alerts" list UI (paginated reads, ordered desc)
    #   - the unread badge (cheap COUNT via partial index)
    #   - delivery to users who were offline when the rule fired (they
    #     get caught up on next reconnect via the initial list_notifications)
    create table(:notification_deliveries) do
      add :user_id, :integer, null: false
      # Nullable: a rule can be deleted later; we keep the historical row.
      add :rule_id, :integer
      add :build_id, :integer

      # User-facing fields the UI renders directly.
      add :topic, :string
      add :message, :text, null: false

      # Optional payload: the data from the event that triggered. e.g. for
      # user_activity, the {action_id, user_id, payload} of the dispatch
      # that fired the rule. Use JSONB for flexibility — we may add fields
      # later without migrations.
      add :data, :map, default: %{}

      # Null = unread. Set to now() on first user view / mark-read.
      add :read_at, :utc_datetime_usec

      add :inserted_at, :utc_datetime_usec, null: false
    end

    # Primary index: list query orders by inserted_at desc per user.
    create index(:notification_deliveries, [:user_id, :inserted_at])

    # Partial index for the unread badge count. Postgres uses this instead
    # of a sequential scan when COUNT(*) WHERE read_at IS NULL is queried.
    # Critical for the badge at 100k+ users — without it, badge count
    # would take seconds.
    create index(:notification_deliveries, [:user_id],
             where: "read_at IS NULL",
             name: :notification_deliveries_unread_idx
           )

    # Build-level index for "alerts on this build" filtering, if we add
    # that drilldown later.
    create index(:notification_deliveries, [:build_id, :inserted_at])
  end
end
