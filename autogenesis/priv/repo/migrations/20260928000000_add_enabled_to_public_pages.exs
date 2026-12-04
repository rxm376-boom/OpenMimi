defmodule Autogenesis.Repo.Migrations.AddEnabledToPublicPages do
  use Ecto.Migration

  # THE PUBLIC PAGE IS SWITCHED ON, never assumed (owner, Sep 27 2026: "its
  # mostly for businesses and most wont want, they'll just want the normal
  # in-platform profile"). Until now a page existed for anybody who hosted one
  # anyone-with-the-link event. OFF by default and not backfilled: pre-launch,
  # the owner is the only account (their call – "dont worry about it"). A host
  # with no row has no page, which `PublicPages.on?/1` reads as false.
  def change do
    alter table(:public_pages) do
      add :enabled, :boolean, null: false, default: false
    end
  end
end
