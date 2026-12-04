defmodule Autogenesis.Repo.Migrations.CreateUserEmailsAndAbsorbParticipants do
  @moduledoc """
  ONE PERSON, ONE IDENTITY (IDENTITY-PLAN).

  Two halves of one mechanism:

  `user_emails` is the set of addresses a user has proven control of. Invite
  resolution goes through it instead of `Repo.get_by(User, email: ...)`, which
  is one exact match on one column and is why an invite to a second address you
  own mints a token participant beside the account you already have.

  The participant columns record an ABSORB: the token identity has been folded
  into an account (Autogenesis.Identity). The row is marked rather than deleted
  — hidden-but-plumbed is never deleted, and the row still carries the name,
  the contact and the needs the guest gave.

  Nullable throughout, no backfill: every existing row reads nil and behaves
  exactly as it did. `users.email` is treated as a member of the set by
  Accounts without needing a row here, so nothing has to be migrated in.
  """
  use Ecto.Migration

  def change do
    create table(:user_emails) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :email, :string, null: false
      # HOW control of this address was proven. "registration" is the account's
      # own confirmed address; "invite_claim" is a code the platform mailed
      # there and somebody redeemed while signed in.
      add :source, :string, null: false, default: "invite_claim"
      add :verified_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    # One address belongs to at most one account. A second account claiming it
    # must fail loudly rather than quietly shadowing invite resolution.
    create unique_index(:user_emails, [:email])
    create index(:user_emails, [:user_id])

    alter table(:participants) do
      add :user_id, references(:users, on_delete: :nilify_all)
      add :absorbed_at, :utc_datetime
    end

    create index(:participants, [:user_id])
    # Identity reads filter absorbed rows out, and the absorb itself looks a
    # token up across every build it appears on.
    create index(:participants, [:token, :absorbed_at])
  end
end
