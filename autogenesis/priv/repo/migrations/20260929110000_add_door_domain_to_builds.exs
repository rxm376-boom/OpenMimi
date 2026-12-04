defmodule Autogenesis.Repo.Migrations.AddDoorDomainToBuilds do
  @moduledoc """
  TEAMS-PLAN §1 (Sep 29 2026) — "ANYONE AT LINCOLN.EDU".

  The fourth value `builds.visibility` can hold is "domain", and this is the
  domain it opens to: set whenever the rung is "domain", left in place when a
  host moves off it (so moving back offers the same one), and read only while
  the rung is "domain" (`Autogenesis.DomainDoor.of/1`).
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :door_domain, :string, size: 253
    end
  end
end
