defmodule Autogenesis.Repo.Migrations.AddPaymentsToUsers do
  use Ecto.Migration

  # PERSONAL CAPABILITY LAYER — Phase 5 (payments group).
  #
  # Per-provider payment destinations (%{"venmo" => "raf-m", "paypal" => ...}).
  # A member's payment handle is a `:mediated` facet — NEVER a readable value,
  # NEVER in synced state; reachable only through the `pay_member` /
  # `request_from_member` capability actions. The OWNER's outbound tip handle
  # stays public-fill via the existing `$profile.owner.*` path (the one exception).
  #
  # No data backfill: `User.payments/1` lazily falls back to the legacy
  # `socials` venmo/cashapp until the user saves the payments section, so existing
  # tip links keep working with no destructive migration.
  def change do
    alter table(:users) do
      add :payments, :map, default: %{}
    end
  end
end
