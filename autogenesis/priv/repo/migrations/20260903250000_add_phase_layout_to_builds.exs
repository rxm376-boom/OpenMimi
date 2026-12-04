defmodule Autogenesis.Repo.Migrations.AddPhaseLayoutToBuilds do
  @moduledoc """
  PHASE-PLAN §1: does this page follow the day?

  The phase projection is computed per request and applied by the renderer,
  so the only thing that needs storing is the host's answer to whether it
  applies at all. "auto" is the default because the projection is already
  inert on any page it has nothing to say about — it only ever acts when the
  page has sections that belong to the phase the event is in.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :phase_layout, :string, default: "auto"
    end
  end
end
