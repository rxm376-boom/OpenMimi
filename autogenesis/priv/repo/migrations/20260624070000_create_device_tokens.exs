defmodule Autogenesis.Repo.Migrations.CreateDeviceTokens do
  use Ecto.Migration

  # Per-device push tokens (FCM/APNs). Populated by the client once Firebase is
  # configured; resolved by Autogenesis.Push.notify/3. Unique on token so a
  # device re-registering updates its row rather than duplicating.
  def change do
    create_if_not_exists table(:device_tokens) do
      add(:user_id, :integer, null: false)
      add(:token, :text, null: false)
      add(:platform, :string)

      timestamps(type: :utc_datetime)
    end

    create_if_not_exists(unique_index(:device_tokens, [:token]))
    create_if_not_exists(index(:device_tokens, [:user_id]))
  end
end
