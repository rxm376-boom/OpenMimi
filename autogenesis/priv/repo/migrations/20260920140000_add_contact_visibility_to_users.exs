defmodule Autogenesis.Repo.Migrations.AddContactVisibilityToUsers do
  @moduledoc """
  WHO MAY SEE MY EMAIL (owner, Sep 20 2026).

  A signed-in person can land on an open event where the host does not know
  them and they do not know the room. They never gave their address to that
  event — Mimi already had it — so who sees it is theirs to decide.

  `hide_email_from_others` could only say everybody or nobody. The middle
  answer is the one people want, and `Autogenesis.Social` is a real mutual
  friendship graph, so "friends" is a fact rather than a guess.

  No carry-over: there are no accounts yet (owner, Sep 20 2026). Everyone
  starts on "friends".
  """
  use Ecto.Migration

  def up do
    alter table(:users) do
      add :contact_visibility, :string, null: false, default: "friends"
    end

    create constraint(:users, :contact_visibility_known,
             check: "contact_visibility IN ('everyone','friends','nobody')"
           )
  end

  def down do
    drop constraint(:users, :contact_visibility_known)

    alter table(:users) do
      remove :contact_visibility
    end
  end
end
