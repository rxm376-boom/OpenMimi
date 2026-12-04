defmodule Autogenesis.Repo.Migrations.CreateAgentReminders do
  use Ecto.Migration

  def change do
    create table(:agent_reminders) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :approved_by_id, references(:users, on_delete: :delete_all), null: false
      # An approved reminder belongs to the event after the client disconnects.
      add :grant_id, :bigint
      add :reminder_id, :string, null: false
      add :digest, :string, null: false
      add :enabled, :boolean, null: false, default: true
      add :last_run_at, :utc_datetime
    end

    create unique_index(:agent_reminders, [:build_id, :reminder_id])
    create index(:agent_reminders, [:grant_id])
  end
end
