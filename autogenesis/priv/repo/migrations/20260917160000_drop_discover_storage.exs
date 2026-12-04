defmodule Autogenesis.Repo.Migrations.DropDiscoverStorage do
  use Ecto.Migration

  # Discover is deleted (owner, Sep 16 2026). What it stored on builds:
  #
  #   discoverable  — the owner's opt-in to the "From everyone" feed. Nothing
  #                   in the app ever set it, so the feed was always empty.
  #   description   — the public blurb that feed required on every card.
  #   language (+ its index)
  #                 — the owner's content language stamped at build time, read
  #                   only by the feed's per-viewer language filter. A person's
  #                   own `users.content_language` stays: it is the `language`
  #                   primitive pages read.
  #
  # "Show it to people you know" (`share_with`, the home rail's friends'
  # events) was never Discover and is untouched.
  #
  # Irreversible: the columns carry nothing any reader uses.

  def up do
    drop_if_exists index(:builds, [:language])

    alter table(:builds) do
      remove_if_exists :discoverable, :boolean
      remove_if_exists :description, :text
      remove_if_exists :language, :string
    end
  end

  def down do
    raise Ecto.MigrationError, "DropDiscoverStorage is irreversible"
  end
end
