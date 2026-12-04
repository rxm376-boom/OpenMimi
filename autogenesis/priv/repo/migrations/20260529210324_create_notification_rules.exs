defmodule Autogenesis.Repo.Migrations.CreateNotificationRules do
  use Ecto.Migration

  def change do
    create table(:notification_rules) do
      add :user_id, :integer, null: false
      add :build_id, :integer, null: false
      add :topic, :string, null: false
      add :params, :map, null: false
      add :trigger_expression, :text, null: false
      add :poll_interval_minutes, :integer, default: 5, null: false
      add :last_checked_at, :utc_datetime
      add :last_known_value, :text

      timestamps()
    end

    # CRITICAL Index for scaling to 100k users.
    # Allows the sweeper to perform quick index-only range scans every minute.
    create index(:notification_rules, [:last_checked_at, :poll_interval_minutes])
    create index(:notification_rules, [:topic, :params])
  end
end