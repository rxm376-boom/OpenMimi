defmodule Autogenesis.Repo.Migrations.AddContentLanguageToUsers do
  use Ecto.Migration

  # The user's platform-wide content language (ISO 639-1, default "en"). A viewer
  # preference — it filters the Discover/Public feed to apps whose language
  # matches, so people browse public apps in the language they read. Set from
  # profile settings; unrelated to UI chrome localization.
  def change do
    alter table(:users) do
      add :content_language, :string, default: "en"
    end
  end
end
