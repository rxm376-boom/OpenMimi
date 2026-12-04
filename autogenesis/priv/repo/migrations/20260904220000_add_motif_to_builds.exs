defmodule Autogenesis.Repo.Migrations.AddMotifToBuilds do
  use Ecto.Migration

  # VISUAL-PLAN — the event's generated visual identity.
  #
  # `motif` is the chosen spec; `motif_options` holds the alternates from the
  # same generation pass so an owner can swap looks without another model call.
  # Both are nullable and default-empty: an event without a motif renders
  # exactly as it does today, which is what makes this migration safe to run
  # ahead of the code that writes it.
  def change do
    alter table(:builds) do
      add :motif, :map
      add :motif_options, {:array, :map}, default: []
    end
  end
end
