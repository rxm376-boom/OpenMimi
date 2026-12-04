defmodule Autogenesis.Repo.Migrations.VisibilityLadder do
  use Ecto.Migration

  @moduledoc """
  The 3-rung visibility ladder (see Autogenesis.Visibility + SPEC_audience_tiers):

    * sharable → private  (inviting is an action, not a mode; invites form the allowlist)
    * unlisted → link     (⚠ guests lose access — link now requires platform auth + token)
    * public   → public   (+ discoverable=true: old public was listed)

  Adds:
    * discoverable — public ≠ automatically listed; owner opts into Discover.
    * share_token  — unguessable key for the `link` rung (/e/<token>). Minted
      for every build (public /e/ links use it too). gen_random_uuid() is v4
      (122 random bits) — ample for a bearer link key; app-minted tokens for
      new builds use :crypto.strong_rand_bytes.
  """

  def up do
    alter table(:builds) do
      add :discoverable, :boolean, default: false, null: false
      add :share_token, :string
    end

    # Old public builds were listed in Discover — preserve that.
    execute "UPDATE builds SET discoverable = TRUE WHERE visibility = 'public'"

    execute "UPDATE builds SET visibility = 'private' WHERE visibility = 'sharable'"
    execute "UPDATE builds SET visibility = 'link' WHERE visibility = 'unlisted'"
    # Defensive: anything outside the ladder collapses to private (never widens access).
    execute "UPDATE builds SET visibility = 'private' WHERE visibility NOT IN ('private','link','public')"

    execute "UPDATE builds SET share_token = replace(gen_random_uuid()::text, '-', '') WHERE share_token IS NULL"

    create unique_index(:builds, [:share_token])
  end

  def down do
    # Lossy by design (sharable/unlisted are gone); map back conservatively.
    execute "UPDATE builds SET visibility = 'unlisted' WHERE visibility = 'link'"

    drop unique_index(:builds, [:share_token])

    alter table(:builds) do
      remove :discoverable
      remove :share_token
    end
  end
end
