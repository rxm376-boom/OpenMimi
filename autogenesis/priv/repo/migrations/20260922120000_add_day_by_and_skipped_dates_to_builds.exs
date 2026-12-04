defmodule Autogenesis.Repo.Migrations.AddDayByAndSkippedDatesToBuilds do
  use Ecto.Migration

  # ROUND-DAY-PLAN (owner, Sep 22 2026).
  #
  # `day_by` – when an event's day is not fixed, who fixes it: "guests" (a
  # vote) or "host" (announced). Nullable, and NULL reads as each shape's old
  # meaning: a tbd event's guests vote, which is what every one of them was.
  #
  # `skipped_dates` – the rounds of a series the host called off, as ISO days.
  # The next-occurrence projection skips them, so every reader follows.
  def change do
    alter table(:builds) do
      add :day_by, :string
      add :skipped_dates, {:array, :string}, default: [], null: false
    end
  end
end
