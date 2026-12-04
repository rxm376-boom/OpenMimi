defmodule Autogenesis.Repo.Migrations.CreateLinkedAccounts do
  use Ecto.Migration

  def change do
    create table(:linked_accounts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :provider_uid, :string
      add :display_name, :string
      # Sealed (AES-256-GCM) by the owning integration module, never plaintext.
      # :text because a sealed+base64'd Spotify refresh token exceeds 255 bytes.
      add :access_token, :text
      add :refresh_token, :text
      add :expires_at, :utc_datetime
      add :scopes, {:array, :string}, default: [], null: false

      timestamps(type: :utc_datetime)
    end

    # ONE connection per provider per user — this is what makes the upsert in
    # Integrations.Spotify.store/3 (on_conflict + conflict_target) idempotent,
    # so reconnecting replaces the grant instead of accumulating dead rows.
    create unique_index(:linked_accounts, [:user_id, :provider])

    # NOTE: intentionally NO global unique index on {provider, provider_uid}.
    # `user_identities` has one because an identity is a login and must map to
    # exactly one account. A service connection is not a login: two people
    # sharing a Spotify Family login should each be able to connect it.
    create index(:linked_accounts, [:provider, :provider_uid])
  end
end
