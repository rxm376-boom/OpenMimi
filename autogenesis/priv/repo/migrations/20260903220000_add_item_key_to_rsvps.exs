defmodule Autogenesis.Repo.Migrations.AddItemKeyToRsvps do
  @moduledoc """
  ROUNDS-PLAN (sessions): an event with several dated sessions under it — a
  run club's three runs a week, a rehearsal schedule, a class series — needs
  one answer per person PER SESSION. `item_key` is the session the row is
  for; "" is the event itself (every existing row).
  """
  use Ecto.Migration

  def change do
    alter table(:rsvps) do
      add :item_key, :string, null: false, default: ""
    end

    drop unique_index(:rsvps, [:build_id, :member_key])
    create unique_index(:rsvps, [:build_id, :member_key, :item_key])
    create index(:rsvps, [:build_id, :item_key])
  end
end
