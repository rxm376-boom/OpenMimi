defmodule Autogenesis.Repo.Migrations.AddEditedAtToMessages do
  @moduledoc """
  EDIT (Sep 17 2026) – a person may correct what they sent, in the event chat
  and in a direct message, without it going out again. `edited_at` is when the
  last correction landed, and it is what the "edited" note reads: a message
  that changed says so. A report keeps the words as they were reported
  (`content_reports.excerpt`), so an edit never erases evidence.

  A host's sent notifications need no column: the Sent log row and each
  recipient's delivery row are maps, and they carry `edited_at` there.
  """
  use Ecto.Migration

  def change do
    alter table(:build_messages) do
      add :edited_at, :naive_datetime
    end

    alter table(:direct_messages) do
      add :edited_at, :utc_datetime
    end
  end
end
