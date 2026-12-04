defmodule Autogenesis.Repo.Migrations.AddGuestsToRsvps do
  @moduledoc """
  GUESTS §1: the people one guest is bringing, BY NAME.

  `plus_ones` stays the count and stays authoritative for capacity — a guest
  who knows they are bringing two but not yet who must still be able to answer,
  and the seats have to be held either way. This column is what is KNOWN so
  far: a list of `%{"name" => "Ana"}`, never longer than the count.

  The exception is a page whose Rsvp declares `"guest_names": "required"`,
  where the party size IS the number of names and `plus_ones` is derived from
  them (Autogenesis.Guests.seats/3 is the one place that rule lives).

  A named plus-one is a NAME, not an identity: no member key, no roster row,
  unreachable by a Blast and unaddressable by the manager. That is the same
  refusal Claims and Commitments make — the platform never matches a typed
  name back to a person.

  Per EVENT, exactly like needs, transport and answers.
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      add :guests, {:array, :map}, default: []
    end
  end
end
