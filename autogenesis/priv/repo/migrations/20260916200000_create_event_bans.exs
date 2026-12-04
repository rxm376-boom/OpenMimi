defmodule Autogenesis.Repo.Migrations.CreateEventBans do
  @moduledoc """
  NOT ALLOWED BACK IN (owner, Sep 16 2026: "needs to be enabled").

  "Remove" tidies a list: the person comes off the roster and can be invited
  again. A ban is the other act — they come off AND every door stays shut to
  them on this one event: the link, the public page, the slug, an invite, a
  join request, a claim code, or a page they still have open.

  One row per banned subject. An ACCOUNT is banned by `user_id`. A GUEST has
  no account, so the row carries the device `guest_token` they were using AND
  the `email` they gave, if any: a guest can clear a device token, and the
  address is the only durable handle the platform holds on them. Best effort
  by nature, and `Autogenesis.EventBans` says so.

  `name` is a snapshot for the host's "Not allowed back" list: a guest's
  participant row is deleted by the ban, so without it the host would be
  looking at a nameless row they cannot recognise.
  """
  use Ecto.Migration

  def change do
    create table(:event_bans) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all)
      add :guest_token, :string
      # Always stored downcased and trimmed.
      add :email, :string
      add :name, :string
      # Who did it. Nil when a token participant holding a manage role banned,
      # or when that account is later deleted.
      add :banned_by, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # One row per subject per event. Partial, because each subject column is
    # nullable and a guest row carries no user_id.
    create unique_index(:event_bans, [:build_id, :user_id],
             where: "user_id IS NOT NULL",
             name: :event_bans_build_user_index
           )

    create unique_index(:event_bans, [:build_id, :guest_token],
             where: "guest_token IS NOT NULL",
             name: :event_bans_build_token_index
           )

    create index(:event_bans, [:build_id, :email], where: "email IS NOT NULL")
  end
end
