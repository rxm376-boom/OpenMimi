defmodule Autogenesis.Repo.Migrations.CreateUserIdentities do
  use Ecto.Migration

  def change do
    create table(:user_identities) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      # "google" | "apple"
      add :provider, :string, null: false
      # The provider's STABLE subject id ("sub"). Never the email — an email is
      # reassignable and is not an identity.
      add :provider_uid, :string, null: false
      # Whatever address the provider asserted at link time, for support/debug
      # only. Never read as identity, and never kept in sync.
      add :email, :string
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    # One provider account maps to exactly one user, forever.
    create unique_index(:user_identities, [:provider, :provider_uid])
    # A user may hold at most one identity per provider.
    create unique_index(:user_identities, [:user_id, :provider])
  end
end
