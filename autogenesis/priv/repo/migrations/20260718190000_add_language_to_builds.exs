defmodule Autogenesis.Repo.Migrations.AddLanguageToBuilds do
  use Ecto.Migration

  # The language the app's user-facing copy is written in (ISO 639-1, e.g. "en",
  # "es"). Decided at generation time from the language of the prompt and stamped
  # alongside title/icon. Drives the Discover feed's per-user language filter, so
  # a viewer only sees public apps in their chosen content language. Existing rows
  # default to "en"; the column is backfillable but the default keeps them valid.
  def change do
    alter table(:builds) do
      add :language, :string, default: "en"
    end

    # Discover filters public builds by language, so index it for that path.
    create index(:builds, [:language])
  end
end
