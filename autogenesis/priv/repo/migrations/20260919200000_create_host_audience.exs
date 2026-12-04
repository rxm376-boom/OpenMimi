defmodule Autogenesis.Repo.Migrations.CreateHostAudience do
  use Ecto.Migration

  # UX-AUDIT-6 H1 – one row per (host, email): whether that person FOLLOWS
  # the host ("tell me about their next one"), and whether they asked to STOP
  # hearing from the host at all. `Autogenesis.HostAudience`.
  def change do
    create table(:host_audience) do
      add :host_id, references(:users, on_delete: :delete_all), null: false
      add :email, :string, null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :name, :string
      add :following, :boolean, null: false, default: false
      # A sign-up from the public page follows only once the address confirms
      # it; every other door is somebody already on the host's event.
      add :confirmed, :boolean, null: false, default: true
      add :followed_at, :utc_datetime
      add :stopped_at, :utc_datetime
      add :source_build_id, references(:builds, on_delete: :nilify_all)
      add :door, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:host_audience, [:host_id, :email])
    create index(:host_audience, [:host_id, :following])
    create index(:host_audience, [:user_id])
  end
end
