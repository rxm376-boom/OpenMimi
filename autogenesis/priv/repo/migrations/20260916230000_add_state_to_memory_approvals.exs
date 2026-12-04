defmodule Autogenesis.Repo.Migrations.AddStateToMemoryApprovals do
  @moduledoc """
  PHOTO APPROVAL, THE MISSING HALF — a host can keep a waiting photograph
  hidden, and can take an approval back.

  The owner's call (Sep 16 2026, "needs to be enabled"), and it reverses the
  line MEMORIES-PLAN §10 wrote under "Rejected": a status column with a
  rejected state. That rejection was right about what it feared — a third
  state that has to be kept in step with the invariant — and wrong about what
  the gate needed. Without a decline, a picture the host does not want shown
  sits on the desk as "waiting for you" for ever, and the only way to clear
  it is to delete somebody's photograph.

  ## The invariant is unchanged

  **Visible to other guests IF AND ONLY IF the row says `approved`.** Every
  reader asks `MemoryApprovals.approved_refs/1`, which now filters on the
  column, so none of them had to learn the new state: a hidden photograph is
  simply not in the approved set, exactly as a pending one is not.

  The three states:

    * no row          — waiting for the host (counted on the desk)
    * `approved`      — everybody sees it
    * `hidden`        — kept hidden or taken back: only whoever added it and
                        the hosts see it, and it no longer counts as waiting

  Hidden is NOT deleted. Whoever added it keeps it exactly where they put it,
  and "Take this photo down" stays its own act.

  ## Who and when

  `approved_by` / `updated_at` already said who last let it through. A hide
  gets its own pair rather than overwriting those, because "who hid this"
  and "who approved this" are both the first question somebody asks, and a
  photograph can go through both.

  Existing rows default to `approved`, which is what every one of them means
  today.
  """
  use Ecto.Migration

  def change do
    alter table(:memory_approvals) do
      add :state, :string, null: false, default: "approved"
      add :hidden_by, :string
      add :hidden_at, :utc_datetime
    end
  end
end
