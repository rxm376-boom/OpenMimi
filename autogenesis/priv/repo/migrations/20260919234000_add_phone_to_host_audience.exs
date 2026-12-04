defmodule Autogenesis.Repo.Migrations.AddPhoneToHostAudience do
  @moduledoc """
  A NUMBER ON THE HOST'S OWN LIST (SEND-PLAN §7).

  `host_audience` is the host's people across their events, and it was keyed by
  (host, email) with nowhere to put a phone number. That is the gap under the
  host this feature is for: the restaurant, the studio, the estate agent
  running open houses – whose sign-in sheet produces guest records with numbers
  on them, and whose list could then only ever be emailed.

  The column is nullable and the key does not change. An address is still what
  identifies a person here; the number is a second way to reach the same row.

  WHAT THIS IS NOT is a phone-only contact. Somebody with a number and no
  address cannot be a row in this table at all, because the key, the stop token
  and the confirm token are all built on the address. That is a bigger change
  and it is not this one – phone-only contacts come from the device's own
  address book, which already works (`Invites.invite_by_text/3`).
  """
  use Ecto.Migration

  def change do
    alter table(:host_audience) do
      add :phone, :string
    end
  end
end
