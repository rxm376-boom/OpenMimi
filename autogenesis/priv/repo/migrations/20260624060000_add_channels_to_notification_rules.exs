defmodule Autogenesis.Repo.Migrations.AddChannelsToNotificationRules do
  use Ecto.Migration

  # Per-rule delivery channels. Existing rules backfill to ["in_app"], matching
  # today's behavior (in-app only).
  def change do
    alter table(:notification_rules) do
      add_if_not_exists(:channels, {:array, :string}, default: ["in_app"], null: false)
    end
  end
end
