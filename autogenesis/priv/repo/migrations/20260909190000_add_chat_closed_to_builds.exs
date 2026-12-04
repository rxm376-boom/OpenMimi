defmodule Autogenesis.Repo.Migrations.AddChatClosedToBuilds do
  @moduledoc """
  THE ONE-WAY ROOM (ALERTS-PLAN §2.6).

  An event with many guests the host does not know is the case where a group
  chat is a liability rather than a feature. Until now the only answer was to
  have no room at all — which, once the platform's own facts post there, would
  also cost those guests the one surface where the event narrates itself.

  So this closes the COMPOSER, never the feed. Guests keep reading; the host
  and Mimi keep posting. That distinction is the whole reason the column is
  named for what it does to writing rather than `chat_enabled`.

  Written only through `details_changeset`, with the other event gates.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :chat_closed, :boolean, default: false, null: false
    end
  end
end
