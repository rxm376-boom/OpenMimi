defmodule Autogenesis.Repo.Migrations.AddEmailFailureToUsers do
  use Ecto.Migration

  # CAN WE REACH THIS PERSON AT ALL (Autogenesis.Reach).
  #
  # The manager can chase somebody for a week down a channel that has been
  # dead the whole time, and neither it nor the host has any way of knowing.
  # Push already answers this by construction — Push.send_to_token/3 prunes a
  # token on FCM's 404, so "no live token" IS the fact — and email had nowhere
  # to record the same thing.
  #
  # Nullable, and nil is meaningful: it means nothing has ever failed, which
  # is the state almost every address is in. A recorded failure is about ONE
  # address, so `User.email_changeset/3` clears it when the address changes —
  # a new address has not failed.
  #
  # `email_failed_reason` is kept short and is for a person to read on the
  # desk ("the address bounced"), not for code to branch on: the fact that
  # matters is that it failed.
  def change do
    alter table(:users) do
      add :email_failed_at, :utc_datetime
      add :email_failed_reason, :string, size: 200
    end
  end
end
