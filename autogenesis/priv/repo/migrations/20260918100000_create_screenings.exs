defmodule Autogenesis.Repo.Migrations.CreateScreenings do
  @moduledoc """
  SCREENING (Sep 18 2026, owner). Mimi checks what guests add to an event –
  photos in the drop, chat messages, reported messages – and says what is not
  acceptable. See `Autogenesis.Screening`.

    * `screenings` – one verdict per checked thing, and what became of it.
      Unique per (build, subject, ref) so a retry or a second report is the
      same row, never a second desk item.
    * `builds.screening` – the job is on. A COLUMN, not only the Store row
      the job's switch lives in, because `MemoryApprovals.gated?/1` must stay
      a DB-free read of the build: while Mimi checks photos, a new one waits
      for her verdict exactly as it waits for a host's.
    * `build_messages.held_at` / `held_by` – a message taken out of the chat
      until someone puts it back. Like `deleted_at` it keeps the row; unlike a
      delete, its sender still sees it and a host can undo it.
  """
  use Ecto.Migration

  def change do
    create table(:screenings) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      # photo (the drop) | message | report | entry (a guestbook entry or a
      # review) | upload (an image a guest put on the page itself)
      add :subject, :string, null: false
      # the media ref (a photo row's id), the message id, the entry's
      # "<collection>:<row id>", or the upload key, as a string
      add :ref, :string, null: false
      # whose it is – the roster member key (account id string or guest token)
      add :author_key, :string
      # …and what to call them on the desk, frozen at check time like a chat
      # message's `actor_name`
      add :author_name, :string
      # what was checked, for the desk: the words, or the photo's URL
      add :excerpt, :text
      # ok | flag | error
      add :verdict, :string, null: false
      add :category, :string
      add :description, :text
      # tell | handle – which position the job was in when it checked
      add :mode, :string
      # nil while a flag waits for a host; otherwise what happened:
      # shown | hidden | held | released | removed | kept
      add :outcome, :string
      # "mimi" or the deciding host's account id
      add :decided_by, :string
      add :decided_at, :utc_datetime
      # What an Undo needs and the row does not otherwise keep: for a
      # guestbook entry or review Mimi took down, the collection, the row as
      # it was and the surface it lived on.
      add :payload, :map
      # WHAT THE CHECK COST. Screening runs outside any generation, so it has
      # no `generation_costs` row to ride; the price lives on the verdict it
      # bought, at the Haiku lane's rates (AI.Cost.haiku_micro_usd/2).
      add :input_tokens, :integer, null: false, default: 0
      add :output_tokens, :integer, null: false, default: 0
      add :cost_micro_usd, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:screenings, [:build_id, :subject, :ref])
    create index(:screenings, [:build_id], where: "verdict = 'flag' and outcome is null", name: :screenings_open_flags)

    alter table(:builds) do
      add :screening, :boolean, null: false, default: false
    end

    alter table(:build_messages) do
      add :held_at, :naive_datetime
      add :held_by, :string
    end
  end
end
