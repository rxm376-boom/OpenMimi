defmodule Autogenesis.Repo.Migrations.CreateMemoryApprovals do
  @moduledoc """
  PHOTO APPROVAL — the host's gate on what the album shows other people.

  THE PROBLEM IT SOLVES is a big guest list. On a dinner for eight the wall
  polices itself; on a party for two hundred a host may want to see a picture
  before everybody else does. Off by default, and unimportant on most events —
  which is exactly why it must cost nothing to leave off.

  ## An approval is a PERMISSION, so it is the platform's

  It is a side table, not a field on the photograph's row, and that is the
  decisive design point rather than a preference. The `memories` pointer is a
  READ-THROUGH: the page owns those rows and its own generated actions can
  rewrite them. A permission a `collection_update` could clear — or worse,
  SET — is not server-owned, and the governing rule is that permissions are
  never delegated to generated AST logic. `memory_likes` reached the same
  answer from the other direction ("the platform must never write into rows
  the page owns") and this table is its sibling in shape and in reasoning.

  `media_ref` is the page's own row id, as the `memories` pointer reads it —
  safe for the same reason likes are: media is durable and never epochal, so
  `EpochValidator` refuses a memories source in an `epochs` block and rollover
  cannot clear the rows out from under their approvals.

  ## The invariant, which is what makes this simple

  **A photograph is visible to other guests if and only if it has a row here.**

  No timestamps, no "pending since", no comparison against when the gate was
  switched on. Turning the gate ON therefore APPROVES EVERYTHING ALREADY IN
  THE ALBUM in one batch: those pictures were already visible to everyone, and
  retroactively hiding them is a change nobody asked for and would be read as
  a bug. Only what arrives afterwards waits.

  With the gate OFF the table is simply never consulted, so an event that
  never turns it on pays nothing — no rows, no reads, no rule in its scope
  config.

  ## builds.photo_approval

  The switch itself joins `guest_privacy` and `guest_list` on the build row.
  OCCASION-PLAN §2 split the ADDRESS gate from the GUEST-LIST gate on the
  argument that one predicate could not answer two questions; this is the
  third question — who may see the pictures — and it is the same family, the
  same writer (`details_changeset`) and the same host-only authority.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :photo_approval, :boolean, default: false, null: false
    end

    create table(:memory_approvals) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false

      # The page's own row id for the photograph, as the `memories` pointer
      # reads it. A row the platform cannot identify can never be approved,
      # which under the invariant above means it stays private to whoever
      # added it — the safe direction to fail.
      add :media_ref, :string, null: false

      # WHO let it through, kept because "who approved this" is the first
      # question asked when something gets through that should not have.
      # Nullable: the batch that runs when the gate is switched on is the
      # platform's own act, not a person's.
      add :approved_by, :string

      timestamps(type: :utc_datetime)
    end

    # One approval per photograph. Approving twice is not a second approval.
    create unique_index(:memory_approvals, [:build_id, :media_ref])
    # The projection's read: every approved ref on this event in one query,
    # turned into a set. This index is what keeps the scope config cheap.
    create index(:memory_approvals, [:build_id])
  end
end
