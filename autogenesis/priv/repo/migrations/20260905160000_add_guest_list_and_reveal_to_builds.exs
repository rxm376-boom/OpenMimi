defmodule Autogenesis.Repo.Migrations.AddGuestListAndRevealToBuilds do
  use Ecto.Migration

  # OCCASION-PLAN §2 — the guest-privacy gate splits, and grows a time term.
  #
  # `guest_privacy` gated the address AND the who's-going list through one
  # predicate, so "show everyone where it is, keep the guest list to myself"
  # was not sayable. `guest_privacy` stays as the ADDRESS gate and keeps its
  # writer; `guest_list` is the list gate.
  #
  # NULLABLE ON PURPOSE, and there is deliberately NO BACKFILL: NULL means
  # "follows the address gate", resolved on read by
  # `Autogenesis.GuestPrivacy.list_level/1`. Every event that exists behaves
  # exactly as it did, and a host who later moves the address gate moves both
  # — which is the reading that matches what they actually said. Its fourth
  # value `hosts` is the new capability: counts stay, names go.
  #
  # `reveal_at` is an ISO8601 UTC instant gating the ADDRESS only. Stored as a
  # string like every other time on this table, and compared to utc_now — a
  # reveal is a moment in real time that everyone crosses together, unlike
  # `start_time`, which is a wall-clock fact about a place.
  def change do
    alter table(:builds) do
      add :guest_list, :string
      add :reveal_at, :string
    end
  end
end
