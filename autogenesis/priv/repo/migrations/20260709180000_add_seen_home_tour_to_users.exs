defmodule Autogenesis.Repo.Migrations.AddSeenHomeTourToUsers do
  use Ecto.Migration

  # The home welcome tour's seen-flag moves from device-local SharedPreferences
  # to the account (like seen_first_build_hint), so a veteran isn't re-toured on
  # every new device and a new account on a shared device still gets toured.
  # Default false: existing users see the (rewritten, new-shell) tour once —
  # intentional, since the shell they were toured on no longer exists.
  def change do
    alter table(:users) do
      add :seen_home_tour, :boolean, default: false, null: false
    end
  end
end
