defmodule Autogenesis.Repo.Migrations.CreateBuildLastSeen do
  @moduledoc """
  WHEN DID THIS PERSON LAST OPEN THIS EVENT (UX-AUDIT-7 H2, H3).

  Two findings asked for the same missing fact and nothing else. "Who hasn't
  seen the change" could only read `notification_deliveries.read_at`, which
  exists for accounts alone, so on a link-shared event it reported nobody and
  the silence read as reassurance. And a standing "every week" carried a
  regular's Going for ever with no evidence behind it, because the platform had
  no way to notice that somebody stopped turning up.

  `member_key` is the roster's unified id — an account id as a string, or a
  participant token — so one row shape covers both kinds of person, which is
  the whole point: a reading only account holders have is the gap H2 names.

  ONE ROW PER PERSON PER EVENT, holding the LATEST open and nothing else. A log
  of opens would grow without bound on a recurring event and answer no question
  this platform asks: "have they looked since we told them" and "have they
  looked in the last four rounds" are both answered by the newest timestamp
  alone. So the table is bounded by the roster, not by how often people look,
  and the write is one single-row upsert against this index with no read in
  front of it.

  WHAT THIS IS NOT is proof of anything. `Autogenesis.Reach`'s asymmetry
  governs every read of it: a recent open is a reason to stand down, an old one
  is a reason to ask the host or the guest, never a reason to conclude that
  somebody does not know.
  """
  use Ecto.Migration

  def change do
    create table(:build_last_seen) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :member_key, :string, null: false
      add :seen_at, :utc_datetime, null: false
    end

    # Both readers ask about one build and a set of member keys, so the unique
    # index that keeps the row single is also the index they run on.
    create unique_index(:build_last_seen, [:build_id, :member_key])
  end
end
