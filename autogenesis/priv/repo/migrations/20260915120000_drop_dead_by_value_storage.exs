defmodule Autogenesis.Repo.Migrations.DropDeadByValueStorage do
  use Ecto.Migration

  # CLEANUP-PLAN §9 (the dead-by-value sweep, owner-ruled Sep 15 2026).
  #
  #   row 22 — `publications` and `publication_events` were the My Page
  #   page-sections loop's consent record and funnel. Their modules were
  #   already emptied to tombstone files; nothing reads or writes either table.
  #
  #   row 16 — a guest's `signature_name` / `signature_font`. `set_participant`
  #   stored them when sent, and no client ever sent them: the only caller
  #   `setParticipant` has ever had (onboarding, from its first commit) passes a
  #   name and a contact. Every read already fell back to the plain name, so
  #   every value is NULL. Account holders keep their signature on `users`.
  #
  # Irreversible on purpose: there is nothing in any of these to restore.

  def up do
    drop_if_exists table(:publication_events)
    drop_if_exists table(:publications)

    alter table(:participants) do
      remove_if_exists :signature_name, :string
      remove_if_exists :signature_font, :string
    end
  end

  def down do
    raise Ecto.MigrationError, "irreversible: the dropped storage held no data"
  end
end
