defmodule Autogenesis.Repo.Migrations.AddBroughtByToParticipants do
  use Ecto.Migration

  # UX-AUDIT-6 M1 – a plus-one or a walk-in who left an email is a guest record
  # of their own (`Autogenesis.Companions`). `brought_by` is the member key of
  # whoever brought a plus-one; a walk-in has none.
  def change do
    alter table(:participants) do
      add :brought_by, :string
    end

    create index(:participants, [:build_id, :brought_by])
  end
end
