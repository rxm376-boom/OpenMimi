defmodule Autogenesis.Repo.Migrations.AddTeamToRsvps do
  use Ecto.Migration

  # TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1, Oct 3 2026): the team name a going
  # answer gave, on an event whose RSVP plays in teams. nil = none given (the
  # team reads as its people, "Mia & Kit").
  def change do
    alter table(:rsvps) do
      add_if_not_exists :team, :string
    end
  end
end
