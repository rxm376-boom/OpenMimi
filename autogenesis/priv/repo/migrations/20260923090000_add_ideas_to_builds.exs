defmodule Autogenesis.Repo.Migrations.AddIdeasToBuilds do
  use Ecto.Migration

  # IDEAS THAT FIT THE EVENT (owner, Sep 23 2026, after the create walk).
  #
  # `builds.ideas` is what `Autogenesis.IdeasPass` read out of a new event:
  # the catalog cards that suit THIS event, its theme when it has one, and the
  # media ideas written for that theme. Read by `Shape.additions_for/2` (the
  # desk's Ideas and "Make it yours") and by `AdditionRunner.start/4` (a
  # themed idea builds with its own request). Null on every older event, which
  # keeps the catalog ranking it always had.
  #
  # The `ideas_*` cost columns are the pass's own lane, beside `copy_*`: it
  # runs beside the words pass on every new event.
  def change do
    alter table(:builds) do
      add :ideas, :map
    end

    alter table(:generation_costs) do
      add :ideas_input_tokens, :integer, default: 0
      add :ideas_output_tokens, :integer, default: 0
      add :ideas_cost_micro_usd, :integer, default: 0
      add :ideas_calls, :integer, default: 0
    end
  end
end
