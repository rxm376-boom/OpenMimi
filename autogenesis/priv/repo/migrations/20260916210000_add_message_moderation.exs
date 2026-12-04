defmodule Autogenesis.Repo.Migrations.AddMessageModeration do
  @moduledoc """
  EVENT CHAT: a message can be DELETED and REPORTED.

  DELETE IS SOFT. `deleted_at` / `deleted_by` rather than a row removal, for
  one reason: a report has to keep its evidence. A host who removes the
  message somebody reported must not also erase what the platform queue was
  asked to look at. Every reader of the room (history, unread counts, the
  digest email, the desk's chat facts) filters on `deleted_at IS NULL`.
  `deleted_by` is the roster member key of whoever removed it (an account id
  as a string, or a participant token) so "the sender took it back" and "a
  host removed it" stay distinguishable.

  REPORTS EXTEND `content_reports` rather than growing a second table: the
  platform queue is one queue (status "pending"), and the old audio-clip kind
  keeps working untouched. A chat report adds:

    * `message_id`      – the build_messages (or direct_messages) row. No FK on
                          purpose: account deletion and "start it over" hard-
                          delete messages, and the report must outlive both.
    * `reporter_token`  – a named guest's participant token, when the reporter
                          has no account (`reporter_id` stays the account).
    * `reason`          – one of a small closed list, or nil.
    * `excerpt`         – the body as it read when reported: the evidence,
                          for the same hard-delete reason as the missing FK.
    * `reported_key`    – the sender's member key, so the hosts' desk can
                          point at the person without re-reading the message.
    * `host_status`     – the HOSTS' view of it, separate from the platform's
                          `status`: nil = open on the desk, "kept" / "removed"
                          = a host decided, "platform_only" = the message was
                          a host's (or Mimi's) own, so it never reaches the
                          hosts' desk at all. A host's decision never touches
                          `status` – the platform queue stays pending.

  The per-reporter unique indexes make "the same person reports the same
  message twice" one row, which is also what hides the message for them.
  """
  use Ecto.Migration

  def change do
    alter table(:build_messages) do
      add :deleted_at, :naive_datetime
      add :deleted_by, :string
    end

    alter table(:content_reports) do
      add :message_id, :integer
      add :reporter_token, :string
      add :reason, :string
      add :excerpt, :text
      add :reported_key, :string
      add :host_status, :string
    end

    create index(:content_reports, [:kind, :message_id])

    create unique_index(:content_reports, [:kind, :message_id, :reporter_id],
             where: "message_id IS NOT NULL AND reporter_id IS NOT NULL",
             name: :content_reports_message_account_once
           )

    create unique_index(:content_reports, [:kind, :message_id, :reporter_token],
             where: "message_id IS NOT NULL AND reporter_token IS NOT NULL",
             name: :content_reports_message_guest_once
           )

    alter table(:direct_messages) do
      add :deleted_at, :utc_datetime
    end
  end
end
