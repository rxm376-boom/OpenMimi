defmodule Autogenesis.Visibility do
  @moduledoc """
  The visibility ladder + audience-tier derivation (single source of truth).

  TWO RUNGS an event can be on (ADDRESS-PLAN, Sep 2026 — "public" folded
  into "link"):

    * "private" — INVITE-ONLY: owner + allowlist (server-confirmed invitees/
      collaborators/claimed participants). Inviting is an ACTION, not a mode.
      Anyone else who opens an address lands on ask-to-join.
    * "link"    — ANYONE WITH THE LINK: every address the event has (its
      handle path, its custom address, an old /e/<token> link) opens it for
      anyone, authed or account-less guest, at the external tier. The
      default for new events: guests arrive from a group-chat link.

    * "domain"  — ANYONE AT A SCHOOL OR WORKPLACE (TEAMS-PLAN §1, Sep 29
      2026): the address AND a proven address at `builds.door_domain`
      (`Autogenesis.DomainDoor`). Open by who you are, not by holding the link,
      so everything that means "open to the world" reads it as closed.
  Plus "hidden", the owner-only rung nothing an event does reaches.

  Who is SHOWN an event without an invite is not a rung either: that is
  `share_with` (nobody / friends / friends of friends / people I pick /
  everyone, which adds the host's public page – PUBLIC-PAGE-PLAN).

  THE SHARE TOKEN IS STILL CHECKED, and that is deliberate. An address is not
  a secret — `mimi.example/sam/bbq` is guessable, and meant to be — but ids
  count up, and a join that admitted a bare id would let anyone walk every
  event on the platform. Every address resolves to the token
  (`Autogenesis.Addresses`, the resolve doors) and the join checks it, so the
  cost of reaching an event is knowing its address, never its number.

  Old values map: sharable→private, unlisted→link, public→link.

  AUDIENCE TIER = f(visibility, viewer relationship):

    | visibility | owner    | member   | authed     | guest      |
    |------------|----------|----------|------------|------------|
    | private    | internal | internal | denied     | denied     |
    | link       | internal | internal | external¹  | external¹  |

    ¹ presenting the share token, which every address hands over — the join
      gate compares it constant-time against build.share_token.

  WHY: an events product is an anonymous-guest product. The organizer drops
  one link in the group chat and every guest must be interacting within
  seconds — an account wall or ask-to-join round-trip kills the moment the
  product exists for. Owners who want allowlist semantics use "private".

  (The owner's tier is "private": Phase 2's surface resolution
  (Autogenesis.Audiences) falls it back to the internal tree unless a private
  fork exists.) Denied-authed → platform snackbar; denied-guest → the branded
  sorry page. The tier is injected as `$context.viewer_tier` and drives
  surface selection, read projection, and the write-side visitor gate.
  """

  import Ecto.Query, warn: false
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.{Collaborator, Participant}

  # "hidden" is the owner-only rung: nobody but the owner may enter, members
  # included. It never grants guest or token access.
  @values ~w(private link domain hidden)

  def values, do: @values
  def valid?(v), do: v in @values

  @doc "Map an old-world visibility value onto the ladder."
  def migrate_value("sharable"), do: "private"
  def migrate_value("unlisted"), do: "link"
  def migrate_value("public"), do: "link"
  def migrate_value(v) when v in @values, do: v
  def migrate_value(_), do: "private"

  @doc """
  Does presenting the share token admit a non-member (authed or guest) at the
  external tier? True on the "link" rung, where every address hands it over.
  The caller still must present a token that MATCHES; see `token_matches?/2`.
  """
  def token_admits?(visibility), do: visibility == "link"

  @doc """
  Does the door still count somebody who CAME BY IT (an account on the list
  with source "link", a guest who named themselves)? On the link rung, always;
  on the domain rung, only somebody at the domain – an account that has proven
  an address there (`DomainDoor.account_at?/2`); on every other rung, never.
  This is the question `token_admits?/1` used to answer for them, back when
  the link was the only door.
  """
  def door_admits_account?(%{visibility: "link"}, _user_id), do: true

  def door_admits_account?(%{visibility: "domain"} = build, user_id) when is_integer(user_id),
    do: Autogenesis.DomainDoor.account_at?(user_id, Autogenesis.DomainDoor.of(build))

  def door_admits_account?(_build, _user_id), do: false

  @doc """
  The guest half: a participant who came by a door. On the domain rung only a
  participant who PROVED the address by code (source "domain") and whose
  address is at the event's domain – a name typed on the link while it was
  open proves nothing.
  """
  def door_admits_participant?(%{visibility: "link"}, _p), do: true

  def door_admits_participant?(%{visibility: "domain"} = build, %{source: "domain", email: email}),
    do: Autogenesis.DomainDoor.at?(email, Autogenesis.DomainDoor.of(build))

  def door_admits_participant?(_build, _p), do: false

  @doc "Is this a rung somebody can come in by, not only by invitation?"
  def door?(visibility), do: visibility in ~w(link domain)

  @doc """
  Constant-time comparison of a presented share token against the build's.
  False for missing/blank/mismatched tokens and for builds without one.
  """
  def token_matches?(%{share_token: stored}, presented)
      when is_binary(stored) and stored != "" and is_binary(presented) and presented != "" do
    Plug.Crypto.secure_compare(stored, presented)
  end

  def token_matches?(_build, _presented), do: false

  @doc """
  Audience tier for a viewer relationship (:owner | :member | :authed |
  :guest). Returns "private" | "internal" | "external" | nil (denied). The
  ("link", :authed) and ("link", :guest) clauses are reached only through the
  join gate, which has already checked token possession — a tokenless
  stranger is denied
  BEFORE a tier is derived. Surface selection (Audiences.resolve/2) maps
  "private" onto the private fork when one exists, else the internal tree.
  """
  def viewer_tier(_visibility, :owner), do: "private"
  # hidden is owner-only: any non-owner relationship (even a connection that
  # would otherwise be a :member) resolves to nil = denied. Must precede the
  # generic :member clause. The join gate (fetch_authorized) already refuses
  # these viewers; this is defense in depth.
  def viewer_tier("hidden", _rel), do: nil
  def viewer_tier(_visibility, :member), do: "internal"
  # Anyone with the link: the join gate admitted this caller because they
  # presented the share token (which every address resolves to) — authed and
  # account-less alike land on the external tier.
  def viewer_tier("link", :authed), do: "external"
  def viewer_tier("link", :guest), do: "external"
  # The domain door: the join gate admitted this caller because they proved an
  # address at the domain – they land where a link guest does.
  def viewer_tier("domain", :authed), do: "external"
  def viewer_tier("domain", :guest), do: "external"
  def viewer_tier(_visibility, _rel), do: nil

  @doc """
  The multi-user predicate that used to be `visibility in ~w(sharable public)`.
  Under the ladder, members can exist on ANY rung — so "is this a shared app"
  is: open to non-members (link), or a private build whose allowlist
  has entries. Old-`sharable` builds (→ private with members) stay true; a
  solo private build stays false.
  """
  def shared?(%{visibility: v}) when v in ["link", "domain"], do: true
  def shared?(%{id: id}), do: has_members?(id)
  def shared?(_), do: false

  @doc "Does the build have any member identity besides the owner?"
  def has_members?(build_id) do
    Repo.exists?(from(c in Collaborator, where: c.build_id == ^build_id)) or
      Repo.exists?(from(p in Participant, where: p.build_id == ^build_id))
  rescue
    _ -> false
  end

  @token_bytes 16

  @doc "Mint an unguessable share token (the join key every address resolves to)."
  def mint_token do
    @token_bytes |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  end
end
