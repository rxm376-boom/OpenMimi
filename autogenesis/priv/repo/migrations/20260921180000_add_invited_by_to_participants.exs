defmodule Autogenesis.Repo.Migrations.AddInvitedByToParticipants do
  use Ecto.Migration

  # ASSISTANT-BLUEPRINT D6 (owner, Sep 21 2026): on an event that lets people
  # in one by one, the people a HOST invited by name skip the wait – the host
  # already chose them. An account invitation records its sender (`invites`);
  # an email or text invitation to someone without an account did not, and a
  # guest may invite by name too, so "source: invite" alone could not tell a
  # host's choice from a guest's. Nullable: rows from before this say nobody,
  # and those people wait, as they always did.
  def change do
    alter table(:participants) do
      add :invited_by_id, references(:users, on_delete: :nilify_all)
    end
  end
end
