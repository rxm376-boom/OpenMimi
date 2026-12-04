defmodule Autogenesis.Repo.Migrations.AddSourceToMembers do
  @moduledoc """
  TOOK PART IS NOT A MEMBERSHIP (Sep 17 2026).

  An account's first RSVP, vote or chat post used to insert the very same
  collaborator row an accepted invitation inserts, so somebody who tapped a
  group-chat link and voted on a date became indistinguishable from somebody
  the host asked: they could send email invitations, read invitee addresses,
  pull other members' payment handles and contact, open profile cards across
  every account on the event, and walk straight back in after the host made
  the event invite-only. Nothing recorded HOW a person got on the list, so no
  check could tell the two apart.

  `source` records it, on both halves of the roster:

    * collaborators — "invite" (accepted an invitation), "approved" (the host
      let them in: an ask-to-join approval, or kept when going invite-only),
      "claim" (redeemed an emailed invite code), "link" (took part through the
      event's link), "owner_copy" (put on a copy by its maker).
    * participants — "invite" (pre-provisioned by an email invitation),
      "link" (a guest who named themselves), "approved" (kept by the host).

  ## The backfill decision

  Existing rows carry no history, so this infers conservatively and says so:

    * A collaborator on an event that is CURRENTLY open to the link, who is not
      a co-host, holds no accepted invitation and redeemed no invite code, is
      marked "link". On that rung nothing about getting in changes for them;
      what they lose is the member-only privileges, which is the point. If the
      host later goes invite-only they are counted in the "came by the link –
      keep them?" question, so a real invitee mis-marked here is one tap from
      being kept, never silently locked out.
    * Every collaborator on an INVITE-ONLY event keeps "invite". They are on
      the list of an event that is already closed – the host either invited
      them or went private with them on it – so demoting them would lock real
      members out with nobody asked.
    * Participants: joined (non-"pending:") rows on a link event become "link"
      for the same reason; everything else stays "invite".
  """
  use Ecto.Migration

  def up do
    alter table(:collaborators) do
      add :source, :string, null: false, default: "invite"
    end

    alter table(:participants) do
      add :source, :string, null: false, default: "invite"
    end

    create index(:collaborators, [:build_id, :source])

    execute("""
    UPDATE collaborators c SET source = 'link'
    FROM builds b
    WHERE b.id = c.build_id
      AND b.visibility IN ('link', 'public', 'unlisted')
      AND c.cohost = false
      AND NOT EXISTS (
        SELECT 1 FROM invites i
        WHERE i.build_id = c.build_id AND i.receiver_id = c.user_id AND i.status = 'accepted'
      )
      AND NOT EXISTS (
        SELECT 1 FROM participants p
        WHERE p.build_id = c.build_id AND p.user_id = c.user_id AND p.token LIKE 'pending:%'
      )
    """)

    execute("""
    UPDATE participants p SET source = 'link'
    FROM builds b
    WHERE b.id = p.build_id
      AND b.visibility IN ('link', 'public', 'unlisted')
      AND p.token NOT LIKE 'pending:%'
    """)
  end

  def down do
    drop_if_exists index(:collaborators, [:build_id, :source])

    alter table(:participants) do
      remove :source
    end

    alter table(:collaborators) do
      remove :source
    end
  end
end
