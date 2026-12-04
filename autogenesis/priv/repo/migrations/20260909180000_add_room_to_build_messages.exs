defmodule Autogenesis.Repo.Migrations.AddRoomToBuildMessages do
  @moduledoc """
  THE ROOM IS ITS OWN LEDGER (ALERTS-PLAN §2).

  Mimi could already post in the group chat, but only ever as a
  participant-shaped row under the reserved "mimi" token — which meant a
  reader could not tell a host-approved sentence Mimi was asked to post from a
  platform fact that posted itself, and nothing could ask what the room had
  already said.

  `kind` answers the first question and `meta` the second. A platform fact
  carries `room:<kind>` and a `marker` naming the exact thing it announced
  ("rsvp:going:10"), so "has this already been said" is a query against the
  room rather than a fifth once-only Store row beside the four this codebase
  already keeps. The daily cap reads the same column.

  Null `kind` is every message a person has ever sent, which is the honest
  default: this column describes platform speech and people do not have a
  kind.
  """
  use Ecto.Migration

  def change do
    alter table(:build_messages) do
      add :kind, :string
      add :meta, :map, default: %{}
    end

    # Both reads this column exists for are per build and per kind — what did
    # the room last say about the RSVP, and how much has it said today.
    create index(:build_messages, [:build_id, :kind])
  end
end
