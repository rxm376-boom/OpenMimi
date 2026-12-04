defmodule Autogenesis.Repo.Migrations.AddNeeds do
  @moduledoc """
  CARE-PLAN §1 — the NEEDS profile primitive: dietary + access needs, the
  one slow-changing fact an event has to take care of. Lives beside
  pronouns and venmo on the account, mirrored on the participant row for
  link guests, and copied per event onto the RSVP (a "for this event" edit
  never rewrites the profile unless the person asked to remember it).

  Shape everywhere: %{"dietary" => [...], "access" => [...], "note" => "…"}
  over the closed vocabulary in Autogenesis.Needs.
  """
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :needs, :map, null: false, default: %{}
    end

    alter table(:participants) do
      add :needs, :map, null: false, default: %{}
    end

    alter table(:rsvps) do
      add :needs, :map, null: false, default: %{}
    end
  end
end
