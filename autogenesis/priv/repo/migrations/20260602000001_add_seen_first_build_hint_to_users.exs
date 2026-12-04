defmodule Autogenesis.Repo.Migrations.AddSeenFirstBuildHintToUsers do
  use Ecto.Migration

  def change do
    # Two-step approach so new users default to FALSE (need to see the
    # hint) but existing users get backfilled to TRUE (they're not new
    # and shouldn't be onboarded).
    #
    # Step 1: add the column without a default. All existing rows get NULL
    # initially, which we backfill.
    alter table(:users) do
      add :seen_first_build_hint, :boolean
    end

    # Step 2: backfill existing rows to TRUE (don't onboard them).
    execute(
      "UPDATE users SET seen_first_build_hint = TRUE WHERE seen_first_build_hint IS NULL",
      "UPDATE users SET seen_first_build_hint = NULL"
    )

    # Step 3: lock the column down: NOT NULL with DB-level default FALSE
    # for any future inserts that bypass the Ecto schema default.
    alter table(:users) do
      modify :seen_first_build_hint, :boolean, null: false, default: false
    end
  end
end
