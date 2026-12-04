defmodule Autogenesis.Repo.Migrations.AddEditLadderTelemetry do
  @moduledoc """
  The edit path became a ladder — targeted (prop splice) → structural (nid-
  addressed op batches) → scoped (an added region + its deltas) → full → rehaul
  — and none of it was measurable.

  Three gaps, all of the same kind: the code computed the number and then
  dropped it.

  1. SPEND PER LANE. AI.add_aux_usage/2 guards on @aux_lanes and its catch-all
     clause returns :ok for anything unlisted. StructuralEdit and ScopedEdit
     called it with :structural / :scoped, which were not in that map, so both
     lanes' tokens were discarded silently — no error, no log, just a zero.
     Counted separately rather than pooled for the same reason intake and
     targeted are separate: a shared column cannot answer "which rung is this
     spend", and watching traffic move down the rungs is the entire point.

  2. WHICH RUNG SHIPPED. The `targeted` boolean predates the ladder and can
     only say "some cheap lane did it". `rung` says which. Read against
     intake_edit_scope it gives the escalation rate the EDIT SCOPE intake
     policy is explicitly tuned against — intake_edit_scope "structural" +
     rung "full" means the lane was entered and fell through, which is a
     mis-routing, while rung "structural" means it landed.

  3. DECLINE CLASS. fail_reason already carries the user-facing sentence, but
     declines could not be GROUPED, so nobody could sample them by kind and
     look for false positives. This matters more than the other two: a bad
     build costs one fix_code round and shows up as success=false, whereas a
     false decline costs the user the entire app and currently leaves no trace
     anyone can query. gibberish | out_of_scope | unsafe | unclassified.

  (doctrine_withheld arrived after this migration had already been applied, so
  it lives in its own migration rather than being edited into this one.)
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :structural_input_tokens, :integer, default: 0
      add :structural_output_tokens, :integer, default: 0
      add :structural_cost_micro_usd, :integer, default: 0
      add :structural_calls, :integer, default: 0

      add :scoped_input_tokens, :integer, default: 0
      add :scoped_output_tokens, :integer, default: 0
      add :scoped_cost_micro_usd, :integer, default: 0
      add :scoped_calls, :integer, default: 0

      # "targeted" | "structural" | "scoped" | "full" | "rehaul"
      add :rung, :string
      # Declines only; nil otherwise.
      add :decline_class, :string
    end

    # "Where does edit traffic actually land" is a group-by on this column, and
    # it is the query the whole ladder exists to answer.
    create index(:generation_costs, [:rung])
    # "Which kinds of request are we refusing" — same shape as the fail_stage
    # index this table already carries.
    create index(:generation_costs, [:decline_class])
  end
end
