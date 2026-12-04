defmodule Autogenesis.Repo.Migrations.AddDarkModeToUsers do
  use Ecto.Migration

  # DARK MODE (HOUSE-PALETTE-PLAN, owner, Sep 28 2026). The account's own look
  # for the platform's screens – home, Memories, settings – set in Profile
  # settings and the same on every device the person signs in on. Off unless
  # set; the device's own light/dark setting is never read. Events keep their
  # host's theme whatever this says.
  def change do
    alter table(:users) do
      add :dark_mode, :boolean, null: false, default: false
    end
  end
end
