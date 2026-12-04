defmodule Autogenesis.Repo.Migrations.CreateDispatchEvents do
  use Ecto.Migration

  def change do
    # Dispatch event log. Each row represents one action dispatched against
    # a build, written only for builds where visibility != "private". The
    # user_activity topic reads from this table.
    #
    # The "hybrid" design: private apps don't write here (zero cost), while
    # sharable/public apps generate a row per dispatch. The sweeper polls
    # by `build_id` + filter, which is supported by the index below.
    create table(:dispatch_events) do
      add :build_id, :integer, null: false
      add :user_id, :integer, null: false
      add :action_id, :string, null: false

      # Optional snapshot of the action's payload at dispatch time.
      # Useful for notifications like "Bob added 'milk' to the list" where
      # the payload tells you what was added. JSON-typed for flexibility.
      add :payload, :map, default: %{}

      # When the event occurred. Indexed below for time-range queries.
      add :inserted_at, :utc_datetime_usec, null: false
    end

    # The user_activity resolver's query shape:
    #   WHERE build_id = ? AND inserted_at > ?  ORDER BY inserted_at DESC
    # The composite index on (build_id, inserted_at) gives us efficient
    # per-build time-range scans without sequential scanning the whole table.
    create index(:dispatch_events, [:build_id, :inserted_at])

    # Retention policy is left as future work. Recommended: a periodic Oban
    # job that deletes rows older than 7 days. Not added now because we don't
    # have data growth observations to size it from.
  end
end
