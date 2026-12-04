defmodule Autogenesis.Repo.Migrations.AddPinnedToCollaborators do
  use Ecto.Migration

  # Per-user pin for a joined/added app. A collaborator row is how both a shared
  # (private) app and an added public app attach to a user, so pinning lives here:
  # it's per-user and syncs across devices (unlike an ephemeral client-local pin).
  # Pinned apps float to the top of the Public tab. Default false.
  def change do
    alter table(:collaborators) do
      add :pinned, :boolean, default: false, null: false
    end
  end
end
