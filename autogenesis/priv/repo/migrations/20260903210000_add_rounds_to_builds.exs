defmodule Autogenesis.Repo.Migrations.AddRoundsToBuilds do
  use Ecto.Migration

  # ROUNDS-PLAN §1/§2: the platform-owned next occurrence of a recurring
  # event (an override of the cadence's projection, cleared once it rolls
  # over) and the round-reset setting.
  def change do
    alter table(:builds) do
      add :next_date, :string
      add :round_reset, :string, default: "next_day"
    end
  end
end
