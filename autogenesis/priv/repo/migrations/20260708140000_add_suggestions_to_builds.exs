defmodule Autogenesis.Repo.Migrations.AddSuggestionsToBuilds do
  use Ecto.Migration

  # Model-emitted next-step suggestion chips for Edit Mode. Overwritten by each
  # build/evolve; safe default so existing rows stay valid.
  def change do
    alter table(:builds) do
      add :suggestions, {:array, :string}, default: []
    end
  end
end
