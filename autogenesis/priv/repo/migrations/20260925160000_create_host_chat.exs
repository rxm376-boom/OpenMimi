defmodule Autogenesis.Repo.Migrations.CreateHostChat do
  @moduledoc """
  THE CO-HOSTS CHAT (owner, Sep 25 2026): a room for the event's hosting team –
  the owner and the co-hosts – beside the event's group chat, once there are
  at least two of them.

  Its OWN table rather than a "room" column on `build_messages`, on purpose:
  about sixteen modules read the event chat (Mimi's screening and answers,
  her room posts, the desk, Run it again, unread counts, account removal…),
  and a column would have needed a filter in every one of them – the one that
  was missed would hand the hosts' talk to the guests. A table nobody else
  reads is private by construction.
  """
  use Ecto.Migration

  def change do
    create table(:host_chat_messages) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      # nilified, not deleted, when an account goes: the rest of the team's
      # conversation keeps its shape ("A former host").
      add :user_id, references(:users, on_delete: :nilify_all)
      add :body, :text, null: false
      add :edited_at, :naive_datetime
      add :deleted_at, :naive_datetime

      timestamps(updated_at: false)
    end

    create index(:host_chat_messages, [:build_id, :id])

    # Where each host has read up to, per event – cross-device, like the event
    # chat's `message_reads`.
    create table(:host_chat_reads) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :last_read_id, :bigint, null: false, default: 0
    end

    create unique_index(:host_chat_reads, [:user_id, :build_id])
  end
end
