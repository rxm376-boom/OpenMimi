defmodule Autogenesis.Repo.Migrations.AddPlusOnesAskedToRsvps do
  use Ecto.Migration

  # UX-AUDIT-5 L4: on an event where the host lets people in one by one,
  # somebody already let in who wants to bring MORE people asks for the extra
  # seats. `plus_ones` stays at what the host let in (the seats the headcount
  # counts); this holds the bigger number until a host says yes or "just them".
  def change do
    alter table(:rsvps) do
      add :plus_ones_asked, :integer
    end
  end
end
