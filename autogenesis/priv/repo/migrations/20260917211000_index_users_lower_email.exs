defmodule Autogenesis.Repo.Migrations.IndexUsersLowerEmail do
  @moduledoc """
  ONE SPELLING OF AN ADDRESS (Sep 2026, `Accounts.get_user_by_email/1`).

  `users.email` was stored as typed, and every lookup lowercases what it is
  given, so an account registered as "Ana@Example.com" could not be found by
  its own magic link, by OAuth, by invite resolution or by the exact-email
  people search. Writes normalise now (`User.email_changeset/3`); reads compare
  `lower(email)` so the rows written before still match.

  NOT a data migration that lowercases in place: two legacy rows differing
  only by case would collide on `users_email_index` and fail the deploy. And
  NOT a unique index, for the same reason. A plain expression index — the
  lookup's own expression, `lower(email)` — built concurrently.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("CREATE INDEX CONCURRENTLY IF NOT EXISTS users_lower_email_index ON users (lower(email))")
  end

  def down do
    execute("DROP INDEX CONCURRENTLY IF EXISTS users_lower_email_index")
  end
end
