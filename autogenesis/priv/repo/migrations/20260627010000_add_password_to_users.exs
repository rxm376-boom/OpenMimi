defmodule Autogenesis.Repo.Migrations.AddPasswordToUsers do
  use Ecto.Migration

  # Re-introduces password-based login alongside the existing magic-link flow.
  # Nullable: existing users (and anyone who only ever uses magic links) simply
  # have no password set. Provision a password explicitly (e.g. the App Store /
  # Play review account) via Accounts.set_user_password/2.
  def change do
    alter table(:users) do
      add :hashed_password, :string
    end
  end
end
