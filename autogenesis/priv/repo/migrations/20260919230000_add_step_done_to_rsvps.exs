defmodule Autogenesis.Repo.Migrations.AddStepDoneToRsvps do
  @moduledoc """
  UX-AUDIT-5 L (audit review, Sep 19 2026) — WHEN SOMEBODY WENT THROUGH THE
  GOING STEP, and which questions it asked them.

  `going_step?/3` could only ask "is every visible question answered", so a
  guest who deliberately SKIPPED an optional one looked exactly like a guest
  who had never seen the step: every later one-tap Going from the home screen
  or an invitation was refused and dragged them into the event, for good.

  `step_done_at` is the moment they finished it; `step_keys` is the set of
  questions it put in front of them. A question the host adds LATER is not in
  that set, so the step re-opens for it — which is what the rule was always
  meant to mean.
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      add :step_done_at, :utc_datetime
      add :step_keys, {:array, :string}
    end
  end
end
