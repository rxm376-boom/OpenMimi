defmodule Autogenesis.Repo.Migrations.AddOpenToAndInvitePolicyToBuilds do
  use Ecto.Migration

  # OCCASION-PLAN §3 — the fourth axis, and "open to these people".
  #
  # The product named who can OPEN an event (`visibility`), who is SHOWN it
  # (`share_with`) and who was TOLD (invites). It never named WHO MAY BRING
  # SOMEONE — three handlers each wrote out "owner or any collaborator" by
  # hand, so a host could not tighten it and nobody could discover it.
  # `invite_policy` defaults to "members", which is precisely what those
  # three lines did, so no event changes behaviour.
  #
  # `open_to_ids` is the ids `share_with: "people"` means: the event appears
  # on THEIR rail, friendship or not. Deliberately not an invite — being
  # shown a thing is not being asked to it, and collapsing the two would make
  # "let Priya see this" send Priya a summons.
  def change do
    alter table(:builds) do
      add :open_to_ids, {:array, :integer}, default: []
      add :invite_policy, :string, default: "members"
    end

    # The rail asks "is this person named on any upcoming event", which is a
    # containment test over the array.
    create index(:builds, [:open_to_ids], using: "GIN")
  end
end
