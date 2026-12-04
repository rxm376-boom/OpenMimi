defmodule Autogenesis.Repo.Migrations.AllowGlobalNotificationRules do
  use Ecto.Migration

  def change do
    alter table(:notification_rules) do
      modify :build_id, :integer, null: true
    end

    create unique_index(
             :notification_rules,
             [:user_id, :dedup_key],
             where: "build_id IS NULL",
             name: :notification_rules_user_global_dedup_idx
           )
  end
end
