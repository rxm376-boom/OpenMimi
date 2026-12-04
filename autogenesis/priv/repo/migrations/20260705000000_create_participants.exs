defmodule Autogenesis.Repo.Migrations.CreateParticipants do
  use Ecto.Migration

  # A PARTICIPANT is a lightweight, account-less member of ONE build: a guest who
  # gave a name (and optionally contact for reach). Keyed by the guest's stable
  # caller token, so it plugs straight into the existing identity — caller_id,
  # roles, scoping, and the roster — with no auth change. `claim_code` lets the
  # same person re-attach their identity on another device.
  def change do
    create table(:participants) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      # The caller token ("guest:<...>") this participant is bound to. This is the
      # same value used as caller_id, so member_roles / scoping resolve directly.
      add :token, :string, null: false
      add :name, :string, null: false
      add :email, :string
      add :phone, :string
      # Optional signature identity (the platform's premier "who is this").
      add :signature_name, :string
      add :signature_font, :string
      # Short code emailed/texted so the identity can be reclaimed on a new device.
      add :claim_code, :string
      # CAN-SPAM/CASL: a member can opt out of email; honored in fan-out.
      add :email_opt_out, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    # One participant per (build, token). Onboarding upserts on this.
    create unique_index(:participants, [:build_id, :token])
    # Invite/claim lookups by email, and roster listing by build.
    create index(:participants, [:build_id, :email])
    create index(:participants, [:build_id])
    create index(:participants, [:claim_code])
  end
end
