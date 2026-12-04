defmodule Autogenesis.Repo.Migrations.CreatePageQualityCaptures do
  use Ecto.Migration

  def change do
    create table(:page_quality_captures) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :revision, :string, size: 64, null: false
      add :capture, :text, null: false
      add :grade, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:page_quality_captures, [:build_id, :revision])

    create constraint(:page_quality_captures, :valid_page_quality_grade,
             check: "grade IN ('proud', 'fine', 'embarrassing')"
           )
  end
end
