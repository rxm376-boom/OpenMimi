defmodule Autogenesis.Repo.Migrations.AddArrivalNoteToBuilds do
  @moduledoc """
  The wifi password, the gate code, which entrance, where to park.

  Until now a page had nowhere to put one: `$state` is synced to every device
  that can open the event, so three shipped exemplars typed the secret into
  page state under copy promising it appeared "once you've said you're
  coming". This column rides the ADDRESS gate — same rung, same reveal_at —
  so the promise is true.

  Nullable, no backfill: every existing event reads nil and behaves exactly
  as it did.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :arrival_note, :text
    end
  end
end
