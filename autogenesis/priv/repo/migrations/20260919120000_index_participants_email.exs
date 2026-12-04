defmodule Autogenesis.Repo.Migrations.IndexParticipantsEmail do
  use Ecto.Migration

  # UX-AUDIT-3 M8: a sign-in folds every guest record under the account's
  # confirmed addresses (`Identity.absorb_by_email/1`), which looks
  # participants up by email across events. The existing index leads with
  # build_id and cannot serve that.
  def change do
    create_if_not_exists index(:participants, [:email])
  end
end
