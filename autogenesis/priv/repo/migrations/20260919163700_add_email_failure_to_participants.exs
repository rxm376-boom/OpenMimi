defmodule Autogenesis.Repo.Migrations.AddEmailFailureToParticipants do
  use Ecto.Migration

  # UX-AUDIT-4 M2 — A MISTYPED INVITATION ADDRESS FAILED SILENTLY.
  #
  # The bounce webhook recorded a failure on an ACCOUNT only
  # (`users.email_failed_at`, 20260910120000). A guest record had nowhere to
  # hold one, so "ana@gmial.com" stayed "invited" on the host's list for ever,
  # counted as somebody who had not opened the invitation, and was mailed again
  # by Resend and by the automatic chase – the fastest way to get the sending
  # domain marked as spam, for every host on Mimi.
  #
  # The same two columns the account has, with the same meaning: nil is the
  # state almost every address is in (nothing has ever failed), and a recorded
  # failure belongs to ONE address, so `Participant.changeset/2` clears both
  # when the address changes. `email_failed_reason` is for a person to read,
  # never for code to branch on.
  def change do
    alter table(:participants) do
      add :email_failed_at, :utc_datetime
      add :email_failed_reason, :string, size: 200
    end
  end
end
