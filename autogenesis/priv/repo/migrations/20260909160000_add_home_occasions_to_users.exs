defmodule Autogenesis.Repo.Migrations.AddHomeOccasionsToUsers do
  @moduledoc """
  COLD-START-PLAN §1 — the occasion set a person's rail was prefilled with.

  ONE COLUMN DOES BOTH JOBS. The plan reached for a dismissal list, which is
  the right shape when the set is recomputed on every read; it is the wrong
  shape here, because the set is STAMPED ONCE and then belongs to the person.
  With the rows themselves stored, a dismissal is simply the row not being in
  them any more — so there is no second list to keep in step with the first,
  and no way for a dismissal to outlive the row it dismissed.

  NULL IS MEANINGFUL and is why this carries no default. `nil` means never
  stamped (try again when a country is known); `%{"rows" => []}` means stamped
  and empty, which is the settled answer for a country the §1.4 table cannot
  speak to. A `%{}` default would collapse the two.

      %{"country" => "US",
        "stamped_at" => "2026-09-09",
        "rows" => [%{"key" => "US-2026-11-21-thanksgiving",
                     "label" => "Friendsgiving",
                     "slug" => "potluck",
                     "date" => "2026-11-21"}]}
  """
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :home_occasions, :map
    end
  end
end
