defmodule Autogenesis.Repo.Migrations.CreateHostMessages do
  @moduledoc """
  UX-AUDIT-2 M5 — A GUEST'S PRIVATE LINE TO THE HOST, AND THE HOST'S ANSWER.

  One row per message in a guest's thread with the hosts of one event:
  `direction` "in" (the guest's words – an "Ask the host", the RSVP's "anything
  else the host should know", a reply to an event email) or "out" (a host's
  answer). `member_key` is the guest's unified key (an account id as a string,
  or a participant token). `answered_at` stamps an "in" once a host replied,
  which is what the desk reads for "waiting on you".

  See `Autogenesis.HostMessages`.
  """
  use Ecto.Migration

  def change do
    create table(:host_messages) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :member_key, :string, null: false
      add :name, :string
      add :direction, :string, null: false
      add :source, :string, null: false, default: "ask"
      add :body, :text, null: false
      add :author_id, references(:users, on_delete: :nilify_all)
      add :answered_at, :utc_datetime
      add :read_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:host_messages, [:build_id, :member_key, :inserted_at])
    create index(:host_messages, [:build_id, :direction, :answered_at])
  end
end
