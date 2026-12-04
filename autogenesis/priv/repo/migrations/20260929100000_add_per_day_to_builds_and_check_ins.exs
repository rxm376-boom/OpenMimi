defmodule Autogenesis.Repo.Migrations.AddPerDayToBuildsAndCheckIns do
  @moduledoc """
  DAYS-AND-SLOTS-PLAN §A (Sep 29 2026) — EACH DAY, WHERE THE HOST WANTS IT.

  `builds.per_day` is one map for every per-day choice on an event that runs
  several days, keyed by DAY NUMBER (1-based, the `rsvps.days` precedent, so a
  moved weekend keeps its choices): `%{"2" => %{"door" => true, "capacity" =>
  40}}`. One column, so the next per-day fact joins it.

  `check_ins.day` is which day's door an arrival was recorded at: 0 for the
  whole event (every check-in before this, and every one-day event), N for day
  N of a several-day event whose host counts that day. One check-in per person
  per DAY now, so the unique index gains the day.
  """
  use Ecto.Migration

  def up do
    alter table(:builds) do
      add :per_day, :map, default: %{}, null: false
    end

    alter table(:check_ins) do
      add :day, :integer, default: 0, null: false
    end

    drop_if_exists unique_index(:check_ins, [:build_id, :member_key], name: :check_ins_build_id_member_key_index)

    create unique_index(:check_ins, [:build_id, :member_key, :day],
             where: "member_key IS NOT NULL",
             name: :check_ins_build_id_member_key_day_index
           )
  end

  def down do
    drop_if_exists index(:check_ins, [:build_id, :member_key, :day], name: :check_ins_build_id_member_key_day_index)

    # Keep each person's earliest arrival so the old one-per-person index fits.
    execute("""
    DELETE FROM check_ins c USING check_ins d
    WHERE c.member_key IS NOT NULL AND c.build_id = d.build_id
      AND c.member_key = d.member_key AND c.id > d.id
    """)

    create unique_index(:check_ins, [:build_id, :member_key], where: "member_key IS NOT NULL")

    alter table(:check_ins) do
      remove :day
    end

    alter table(:builds) do
      remove :per_day
    end
  end
end
