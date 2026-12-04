defmodule Autogenesis.Repo.Migrations.AddEnabledToNotificationRules do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      add :enabled, :boolean, default: true, null: false
    end
  end
end
