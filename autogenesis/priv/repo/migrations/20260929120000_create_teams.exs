defmodule Autogenesis.Repo.Migrations.CreateTeams do
  @moduledoc """
  TEAMS-PLAN §2 (Sep 29 2026) — A HOST THAT IS A GROUP.

  A team is kept as a host ACCOUNT nobody signs in to (`users.kind = "team"`),
  so its address, public page, brand, looks, places and followers run through
  the machinery a person's already do – handle history, links that never rot,
  follow and stop – rather than a second copy of each. `retired_at` is a
  deleted team: its address stays reserved so the links sent under it keep
  opening their events.

  `team_members` is who runs it: one owner and any organizers. An invitation
  is a row in state "invited" – to an account (`user_id`) or, for an address
  with no account yet, to the address alone (`email`), claimed when that
  account appears.

  `builds.team_id` is the team an event is hosted by (nil: its owner, as
  ever). `collaborators.team_seat` marks a co-host seat the TEAM gave – added
  and taken away with team membership, never touching a seat somebody was
  given by hand.
  """
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :kind, :string, size: 16, default: "person", null: false
      add :retired_at, :utc_datetime
    end

    create index(:users, [:kind], where: "kind <> 'person'")

    create table(:team_members) do
      add :team_id, references(:users, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all)
      add :email, :string, size: 254
      add :role, :string, size: 16, null: false, default: "organizer"
      add :state, :string, size: 16, null: false, default: "invited"
      add :invited_by_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:team_members, [:team_id, :user_id], where: "user_id IS NOT NULL")
    create unique_index(:team_members, [:team_id, "lower(email)"], where: "user_id IS NULL", name: :team_members_team_id_email_index)
    create index(:team_members, [:user_id])
    create index(:team_members, ["lower(email)"], where: "user_id IS NULL", name: :team_members_email_index)

    alter table(:builds) do
      add :team_id, references(:users, on_delete: :nilify_all)
    end

    create index(:builds, [:team_id], where: "team_id IS NOT NULL")

    alter table(:collaborators) do
      add :team_seat, :boolean, default: false, null: false
    end
  end
end
