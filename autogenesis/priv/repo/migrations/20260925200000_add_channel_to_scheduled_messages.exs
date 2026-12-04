defmodule Autogenesis.Repo.Migrations.AddChannelToScheduledMessages do
  @moduledoc """
  SCHEDULE IT IN THE CHAT (owner, Sep 25 2026): a host writes a message in the
  event's chat and picks when it goes, instead of opening a separate one-way
  composer. `channel` says where a scheduled message lands when its moment
  comes: "alerts" (each person's Alerts, the composer's "Later" – every row
  before this) or "chat" (a post in the event's chat, as the host).
  """
  use Ecto.Migration

  def change do
    alter table(:scheduled_messages) do
      add :channel, :string, default: "alerts", null: false
    end
  end
end
