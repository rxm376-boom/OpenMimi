defmodule Autogenesis.Repo.Migrations.AddCopyPassTelemetry do
  @moduledoc """
  THE SAME BUG AS `AddEditLadderTelemetry`, one lane later, found the same way.

  `AI.add_aux_usage/2` guards on `@aux_lanes` and its catch-all clause returns
  `:ok` for anything unlisted. `CopyPass.ask/3` has always called it with
  `:copy`, which was never in that map — so every copy pass since ONE-PASS N5
  shipped has discarded its tokens silently. No error, no log, just a zero.

  That the identical mistake was made twice is the argument for the index at
  the bottom: the lane columns are only worth having if somebody queries them,
  and a lane nobody queries is a lane nobody notices is empty.

  ## Why the copy pass needs its OWN columns rather than riding intake's

  Both run on the fast model, so pooling them would have cost nothing to
  compute — and would have destroyed the measurement ONE-PASS is built on.
  The plan's case for composing rather than generating rests on intake being
  ~237 output tokens in ~2.6s; fold a ~30-string copy map into that column and
  the number that justified the whole front door becomes unreadable. Same
  reason intake and targeted were split, and structural from scoped.

  ## And the row that was never written at all

  `AdditionRunner` calls `ScopedEdit.attempt_fragment/3` directly rather than
  through `AI.evolve_code`, so an accepted addition wrote NO cost row — its
  planning call was as invisible as the copy pass, and no column could have
  fixed that because there was no row to put one on. The runner now opens and
  closes a `"addition"` row around the job. Nothing to migrate for it: `kind`
  is already a string column.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :copy_input_tokens, :integer, default: 0
      add :copy_output_tokens, :integer, default: 0
      add :copy_cost_micro_usd, :integer, default: 0
      add :copy_calls, :integer, default: 0
    end

    # "What does a composed build actually cost, and what does an addition
    # cost" are both `group by kind` — and until this migration `kind` only
    # ever held "build" and the evolve kinds, so nobody had reason to index it.
    # A composed build and an addition are now the two rows ONE-PASS is
    # measured by, and both are found this way.
    create index(:generation_costs, [:kind])
  end
end
