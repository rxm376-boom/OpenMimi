defmodule Autogenesis.Repo.Migrations.CreateAutomationEvents do
  use Ecto.Migration

  def change do
    # Owner-facing observability for everything the platform does ON ITS OWN:
    # rule fires (push + sweeper), on_fire effects and their failures, manual
    # test-fires, scheduled-action runs, due-reminder fires, and in-app
    # trigger executions. Append-only; pruned by DataPruner after 30 days.
    create table(:automation_events) do
      add :kind, :string, null: false
      add :rule_id, references(:notification_rules, on_delete: :nilify_all)
      add :build_id, references(:builds, on_delete: :nilify_all)
      add :user_id, references(:users, on_delete: :nilify_all)
      add :ok, :boolean, null: false, default: true
      add :detail, :map, null: false, default: %{}

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:automation_events, [:rule_id])
    create index(:automation_events, [:build_id])
    create index(:automation_events, [:kind])
    create index(:automation_events, [:inserted_at])

    # Quick health reads without scanning events.
    alter table(:notification_rules) do
      add :last_fired_at, :utc_datetime
      add :last_error, :string
      add :fire_count, :integer, null: false, default: 0
    end
  end
end
