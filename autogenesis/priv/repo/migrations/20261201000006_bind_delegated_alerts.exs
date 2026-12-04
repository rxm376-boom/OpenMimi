defmodule Autogenesis.Repo.Migrations.BindDelegatedAlerts do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      # Keep the event's approved rule and its origin when the client disconnects.
      add :agent_grant_id, :bigint
    end

    create index(:notification_rules, [:agent_grant_id])
  end
end
