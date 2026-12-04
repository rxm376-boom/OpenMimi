defmodule Autogenesis.Repo.Migrations.CreateMemoryLikes do
  @moduledoc """
  A LIKE IS THE PLATFORM'S, NOT THE PAGE'S (MEMORIES-PLAN §2).

  The first properly social act in the after phase, and the ranking signal the
  memories cover needs. It is a side table for the same reason the RSVP is:
  identity and one-per-person are the server's, and the `memories` pointer is a
  READ-THROUGH — the platform must never write into rows the page owns.

  NOT A COUNTER ON THE ROW. DOCTRINE-AUDIT §9c already paid for that lesson:
  `array_increment_field` addresses a write by WHAT rather than by WHO, so
  game-night's bar read two when one person tapped twice. A row keyed by who
  cannot be double-tapped into a lie, and the withdrawal is the same key.

  `media_ref` IS THE PAGE'S OWN ROW ID, which is only safe because §1 settled
  that media is durable and never epochal: a source named in the `epochs` block
  is refused by `EpochValidator`, so rollover cannot clear the rows out from
  under their likes. That decision is what removed the need for a
  platform-minted media id, and this table depends on it.

  `member_key` is the unified member id — an account id as a string, or a
  participant token — the same column the RSVP uses. Only accounts can reach
  the memory view today, so only accounts write here; the column is the wider
  shape so the day a link guest gets a surface costs no migration.
  """
  use Ecto.Migration

  def change do
    create table(:memory_likes) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false

      # The page's own row id for the photograph, as the `memories` pointer
      # reads it. A row the platform cannot identify gets no like control at
      # all rather than a key that will not survive the next edit.
      add :media_ref, :string, null: false

      add :member_key, :string, null: false

      timestamps(type: :utc_datetime)
    end

    # One person, one photograph, one like. The second tap withdraws the first
    # rather than stacking on it.
    create unique_index(:memory_likes, [:build_id, :media_ref, :member_key])
    # The memory view's own read: every like on this event in one query, then
    # counted per photograph in memory.
    create index(:memory_likes, [:build_id])
  end
end
