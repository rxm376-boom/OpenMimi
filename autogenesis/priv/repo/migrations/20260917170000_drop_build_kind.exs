defmodule Autogenesis.Repo.Migrations.DropBuildKind do
  use Ecto.Migration

  # `builds.kind` told an event ("app") from a My Page ("profile"). My Page was
  # deleted (20260915180000_drop_my_page_storage removed every profile row and
  # its unique index), so every row reads "app" and nothing reads a different
  # value. Owner, Sep 16 2026: remove the column and its always-true checks.
  #
  # Irreversible: the column carries one value.

  def up do
    alter table(:builds) do
      remove_if_exists :kind, :string
    end
  end

  def down do
    raise Ecto.MigrationError, "irreversible: builds.kind held one value and was dropped"
  end
end
