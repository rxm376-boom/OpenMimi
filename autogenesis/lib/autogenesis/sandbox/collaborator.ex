defmodule Autogenesis.Sandbox.Collaborator do
  use Ecto.Schema
  import Ecto.Changeset

  schema "collaborators" do
    belongs_to :build, Autogenesis.Sandbox.Build
    belongs_to :user, Autogenesis.Accounts.User

    # Per-user pin for this attached app (shared or added-public). Floats the
    # app to the top of the Public tab. Per-user + synced (lives on the row).
    field :pinned, :boolean, default: false

    # HOST-PLAN §2 — CO-HOST: a platform elevation on the roster row (server-
    # owned identity, never an AST role). A co-host passes the HOST gates —
    # Blast, close/open RSVPs, set someone's RSVP, lock a date, start the next
    # round, edit event details, invite — and never the OWNER-only ones
    # (delete, visibility, edit mode, slug, exports). Set only by the owner
    # (set_cohost) or carried by an accepted invite flagged as_cohost.
    field :cohost, :boolean, default: false

    # HOW THEY GOT ON THE LIST (Sep 17 2026, migration add_source_to_members):
    # "invite" | "approved" | "claim" | "owner_copy" are MEMBERS; "link" took
    # part through the event's link and keeps the guest experience without the
    # member privileges. Platform-written only (Sandbox.add_member/3 and
    # set_member_source/3) — deliberately NOT in `cast` below, so no client
    # attr can name its own standing. Every privilege check reads it through
    # `Sandbox.full_member?/2`, never a bare `collaborator?/2`.
    field :source, :string, default: "invite"

    # TEAMS-PLAN §2: a co-host seat the event's TEAM gave – added when an
    # organizer joins the team (or the event joins it) and taken away when
    # either leaves. A seat somebody was given by hand is never one of these,
    # so leaving a team never takes it. Platform-written, not cast.
    field :team_seat, :boolean, default: false

    timestamps()
  end

  def changeset(collaborator, attrs) do
    collaborator
    |> cast(attrs, [:build_id, :user_id, :cohost])
    |> validate_required([:build_id, :user_id])
    |> unique_constraint([:build_id, :user_id])
  end

  @doc "Set the co-host elevation on an existing collaborator row (owner-gated upstream)."
  def cohost_changeset(collaborator, cohost) when is_boolean(cohost) do
    cast(collaborator, %{cohost: cohost}, [:cohost])
  end

  @doc "Toggle/set the per-user pin on an existing collaborator row."
  def pin_changeset(collaborator, pinned) when is_boolean(pinned) do
    cast(collaborator, %{pinned: pinned}, [:pinned])
  end
end