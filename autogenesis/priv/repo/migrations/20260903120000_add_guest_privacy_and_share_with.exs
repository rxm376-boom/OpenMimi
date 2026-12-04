defmodule Autogenesis.Repo.Migrations.AddGuestPrivacyAndShareWith do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # Who sees the address and the who's-going list:
      # open (anyone who can open the event) · rsvp (after answering) ·
      # approval (the host admits each answer first).
      add :guest_privacy, :string, null: false, default: "open"
      # Who gets SHOWN the event in their Discover (orthogonal to visibility):
      # none · friends · mutuals (friends of friends).
      add :share_with, :string, null: false, default: "none"
    end

    alter table(:rsvps) do
      # nil (the event doesn't gate) · pending · approved · declined
      add :approval, :string
    end

    create index(:builds, [:share_with, :lifecycle_param])
  end
end
