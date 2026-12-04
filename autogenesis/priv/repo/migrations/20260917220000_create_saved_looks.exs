defmodule Autogenesis.Repo.Migrations.CreateSavedLooks do
  @moduledoc """
  SAVED LOOKS (Sep 17 2026, owner). A host saves an event's look under a name
  and quick-selects it on their other events; one may be marked "Use on new
  events". A look is the host's, not an event's, so it hangs off the user and
  goes with the account (`on_delete: :delete_all`).

  At most one default per host is a DATABASE rule (the partial unique index),
  not only the context's transaction, so two devices racing "Use on new events"
  cannot both win.
  """
  use Ecto.Migration

  def change do
    create table(:saved_looks) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :theme, :map, null: false, default: %{}
      add :is_default, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create index(:saved_looks, [:user_id])

    create unique_index(:saved_looks, [:user_id],
             where: "is_default",
             name: :saved_looks_one_default_per_user
           )
  end
end
