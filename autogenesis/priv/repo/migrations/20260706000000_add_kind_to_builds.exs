defmodule Autogenesis.Repo.Migrations.AddKindToBuilds do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      # "app" (default, everything that exists today) or "profile" — a user's
      # personal page, generated through the same AST pipeline but surfaced
      # through its own entry points instead of the app launcher.
      add :kind, :string, null: false, default: "app"
    end

    # One profile page per user. Partial index so regular apps are unaffected.
    create unique_index(:builds, [:owner_id],
             where: "kind = 'profile'",
             name: :builds_owner_profile_unique_idx
           )
  end
end
