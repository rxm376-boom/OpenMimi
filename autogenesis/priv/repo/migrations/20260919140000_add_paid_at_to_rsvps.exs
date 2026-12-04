defmodule Autogenesis.Repo.Migrations.AddPaidAtToRsvps do
  use Ecto.Migration

  # UX-AUDIT-3 M7: on an event with a price, the host ticks who has paid.
  # Host-set only (never cast from a guest's answer), per answer – so a
  # series' new round starts everyone unpaid with the answers.
  def change do
    alter table(:rsvps) do
      add :paid_at, :utc_datetime
    end
  end
end
