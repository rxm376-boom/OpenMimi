defmodule Autogenesis.Repo.Migrations.AddForkedFromToBuilds do
  @moduledoc """
  RUN-IT-AGAIN — the clone remembers its source.

  `Reuse.fork/3` makes a new event from an old one and, until now, forgot
  where it came from the moment it was made. A later pass shows the lineage in
  Memories ("the March potluck, again in June"); this is the fact it will read.

  Nullable because nearly every event is nobody's copy, and NILIFIED on delete
  because the copy is its own event: deleting last year's does not take this
  year's with it, it only stops knowing what it was a copy of.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :forked_from_id, references(:builds, on_delete: :nilify_all)
    end

    create index(:builds, [:forked_from_id])
  end
end
