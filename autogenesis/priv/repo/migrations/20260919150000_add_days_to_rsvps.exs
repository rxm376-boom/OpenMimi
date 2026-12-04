defmodule Autogenesis.Repo.Migrations.AddDaysToRsvps do
  use Ecto.Migration

  # MULTIDAY-PLAN §4 – "Which days?". The days of a several-day event a going
  # guest is coming to, as DAY NUMBERS (1-based), never dates: moving the
  # event keeps "days 1 and 2". Empty = the whole event, which is also what
  # every answer written before this column means. Platform-owned, per event,
  # like transport and answers.
  def change do
    alter table(:rsvps) do
      add :days, {:array, :integer}, null: false, default: []
    end
  end
end
