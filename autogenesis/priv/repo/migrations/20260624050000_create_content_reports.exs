defmodule Autogenesis.Repo.Migrations.CreateContentReports do
  use Ecto.Migration

  # Moderation reports for user-generated content (currently in-app audio clips).
  # Since audio can't be text-scanned, reports are the moderation backstop for
  # the "allowed everywhere" rollout.
  def change do
    create_if_not_exists table(:content_reports) do
      add(:build_id, :integer)
      add(:reporter_id, :integer)
      add(:kind, :string, null: false)
      add(:target_url, :text, null: false)
      add(:status, :string, default: "pending", null: false)

      timestamps(type: :utc_datetime)
    end

    create_if_not_exists(index(:content_reports, [:status]))
    create_if_not_exists(index(:content_reports, [:build_id]))
  end
end
