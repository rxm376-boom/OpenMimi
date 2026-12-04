defmodule Autogenesis.Repo.Migrations.AddNotificationPrefsToUsers do
  use Ecto.Migration

  # Per-category notification mutes for the Timeline feed. %{"category" => bool},
  # absent/true = shown, false = muted.
  def change do
    alter table(:users) do
      add :notification_prefs, :map, default: %{}
    end
  end
end
