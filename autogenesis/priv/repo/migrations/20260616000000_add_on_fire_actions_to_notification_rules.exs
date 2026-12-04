defmodule Autogenesis.Repo.Migrations.AddOnFireActionsToNotificationRules do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      # Inline actions run server-side when the rule fires (jsonb array).
      add :on_fire_actions, {:array, :map}, default: []
    end
  end
end
