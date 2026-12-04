defmodule Autogenesis.Repo.Migrations.AddPeopleListedToBuilds do
  use Ecto.Migration

  @moduledoc """
  Profile discovery: the owner's opt-in to the Discover "People" shelf.

  ORTHOGONAL to the visibility rung (Autogenesis.Visibility) — a profile can be
  web-public (Mylinks) AND listed, or listed while otherwise private. When true,
  the build-channel join gate admits any authed viewer at the external tier
  (guests never; "hidden" overrides). Apps are listed via `discoverable`;
  profiles via this flag. Defaults false — nobody is listed until they opt in.
  """

  def change do
    alter table(:builds) do
      add :people_listed, :boolean, default: false, null: false
    end

    # The People feed filters on (kind, people_listed) — partial index keeps it
    # cheap as the builds table grows (only profiles that opted in).
    create index(:builds, [:people_listed],
             where: "people_listed = true AND kind = 'profile'",
             name: :builds_people_listed_profiles_idx
           )
  end
end
