defmodule Autogenesis.Repo.Migrations.PeopleSearchTrigramIndexes do
  @moduledoc """
  PEOPLE SEARCH WITHOUT A TABLE SCAN (Sep 2026, `Social.search_users/2`).

  A name search is a substring match, `lower(username) LIKE '%ana%' OR
  lower(signature_name) LIKE '%ana%'`, and a leading wildcard can use no btree
  index: every keystroke past the third read the whole users table. A
  trigram GIN index serves `LIKE '%…%'` directly.

  THE INDEX EXPRESSIONS ARE THE QUERY'S EXPRESSIONS, character for character —
  `lower(username)` and `lower(signature_name)` — because Postgres matches an
  expression index only against the identical expression. The query side is
  `Social.name_filter/2`; `people_search_index_test.exs` EXPLAINs it and fails
  if the planner cannot reach both indexes.

  Built concurrently so no sign-up or profile edit waits on it.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")

    execute("""
    CREATE INDEX CONCURRENTLY IF NOT EXISTS users_lower_username_trgm_index
      ON users USING gin (lower(username) gin_trgm_ops)
    """)

    execute("""
    CREATE INDEX CONCURRENTLY IF NOT EXISTS users_lower_signature_name_trgm_index
      ON users USING gin (lower(signature_name) gin_trgm_ops)
    """)
  end

  def down do
    execute("DROP INDEX CONCURRENTLY IF EXISTS users_lower_signature_name_trgm_index")
    execute("DROP INDEX CONCURRENTLY IF EXISTS users_lower_username_trgm_index")
  end
end
