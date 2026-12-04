defmodule Autogenesis.Repo.Migrations.AddDescriptionToBuilds do
  use Ecto.Migration

  # Owner-authored public blurb. Required (non-empty) for a build to be listed
  # in Discover's "From everyone" feed — see Autogenesis.Sandbox.set_discoverable/4.
  # Nullable at the DB level so existing rows and non-discoverable builds are
  # unaffected; the "From everyone" gate is enforced in application code.
  def change do
    alter table(:builds) do
      add :description, :text
    end
  end
end
