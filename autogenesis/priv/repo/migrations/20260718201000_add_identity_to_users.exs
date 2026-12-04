defmodule Autogenesis.Repo.Migrations.AddIdentityToUsers do
  use Ecto.Migration

  # PERSONAL CAPABILITY LAYER — Phase 3 (identity group).
  #
  # A small sanitized map for identity attributes the platform doesn't already
  # have a column for. v1 holds ONLY `pronouns` (name = signature_name, avatar =
  # profile_icon_*, already exist). Deliberately NOT a professional network: no
  # bio/org/occupation/website/verified. Same shape/handling as `socials`.
  def change do
    alter table(:users) do
      add :identity, :map, default: %{}
    end
  end
end
