defmodule Autogenesis.Repo.Migrations.CreateScheduledMessages do
  use Ecto.Migration

  # UX-AUDIT-3 M9: a host writes a message now and it goes later – "the
  # morning of", "an hour before", "the day after", or a time they pick.
  # `anchor` is kept rather than a fixed time so a message follows its event
  # when the date moves; `for_date` pins which occurrence of a series it was
  # written for. `Workers.ScheduledMessages` sweeps the unsent rows.
  def change do
    create table(:scheduled_messages) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :sender_id, references(:users, on_delete: :nilify_all)
      add :message, :text, null: false
      add :subject, :string
      add :audience, :string, null: false, default: "everyone"
      add :anchor, :string, null: false
      add :at, :utc_datetime
      add :for_date, :date
      add :sent_at, :utc_datetime
      add :cancelled_at, :utc_datetime
      add :cancelled_reason, :string

      timestamps(type: :utc_datetime)
    end

    create index(:scheduled_messages, [:build_id])
    create index(:scheduled_messages, [:sent_at, :cancelled_at])
  end
end
