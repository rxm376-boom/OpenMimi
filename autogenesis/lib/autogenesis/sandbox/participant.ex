defmodule Autogenesis.Sandbox.Participant do
  @moduledoc """
  A lightweight, account-less member of a single build — a guest who has given a
  name (and optionally an email/phone for reach, and a signature). Bound to the
  caller `token` (the "guest:<...>" id), so it is first-class in the identity
  system: role resolution, member_roles, scoping ($context.caller_id), the
  roster, and notifications all key off the same token an account would use.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "participants" do
    belongs_to :build, Autogenesis.Sandbox.Build
    field :token, :string
    field :name, :string
    field :email, :string
    field :phone, :string
    field :claim_code, :string
    field :email_opt_out, :boolean, default: false
    # CARE-PLAN §1: remembered needs for a link guest (their row IS their
    # profile on this device). Same shape as users.needs.
    field :needs, :map, default: %{}

    # IDENTITY-PLAN: this token's identity has been folded into an account
    # (Autogenesis.Identity.absorb/2), so the token is retired and identity
    # reads in Participants filter the row out. The row itself is KEPT — it
    # still carries the name, the contact and the needs this person gave.
    #
    # DELIBERATELY NOT IN `cast` below: both are platform-written, through
    # Ecto.Changeset.change/2 at the two proof points. Letting them ride the
    # onboarding attrs would mean a client could mark itself absorbed, or
    # claim an account id, by naming the field.
    belongs_to :user, Autogenesis.Accounts.User
    field :absorbed_at, :utc_datetime

    # How this guest got on the list: "invite" (an email invitation) | "link"
    # (named themselves on the event's link) | "approved" (the host kept them
    # when the event went invite-only). Platform-written, NOT cast, for the
    # same reason as the two fields above. See Sandbox.Collaborator's `source`.
    field :source, :string, default: "invite"

    # ASSISTANT-BLUEPRINT D6: WHO invited them by name, when it was an
    # invitation (email or text). A host's pick skips "let people in one by
    # one" (`GuestPrivacy.invited_by_host?/2`); a guest's does not. Platform-
    # written, NOT cast, like `source`.
    belongs_to :invited_by, Autogenesis.Accounts.User

    # UX-AUDIT-6 M1: a plus-one who left an email is a record of their own
    # ("plus_one"), linked to whoever brought them by their member key; a
    # walk-in the host gave an email for is "walk_in". Neither takes a seat or
    # is on the roster (`Participants.list_joined/1`) – they ride their
    # bringer's answer, or the door (`Autogenesis.Companions`). Platform-written,
    # NOT cast.
    field :brought_by, :string

    # UX-AUDIT-4 M2: the address this row was mailed at BOUNCED (the Resend
    # webhook, through `Reach.note_bounce/2`). Platform-written, NOT cast –
    # a client naming the field must not be able to clear or set it. Any
    # change of `email` clears both below, because a recorded failure belongs
    # to the address that failed.
    field :email_failed_at, :utc_datetime
    field :email_failed_reason, :string

    # WHO GAVE MIMI THE ADDRESS (owner, Sep 29 2026): "self" – the guest typed
    # it (their own device, a domain code); "host" – a host, or a guest
    # bringing them, typed it. Mimi emails "self" addresses, and "host" ones
    # only at the host's own school or workplace (`Autogenesis.EmailConsent`).
    # nil reads as "host". Platform-written, NOT cast: a client naming the
    # field must not be able to consent for somebody.
    field :email_by, :string

    timestamps(type: :utc_datetime)
  end

  @doc """
  UX-AUDIT-4 M4: the token of a guest the HOST put on the list by name – a
  phoned-in booking, a yes at the school gate. No device has ever held it and
  none can: it names a row, not a caller. `named?/1` answers for a token.
  """
  def named_prefix, do: "named:"

  def named?(%__MODULE__{token: t}), do: named?(t)
  def named?(t) when is_binary(t), do: String.starts_with?(t, "named:")
  def named?(_), do: false

  @doc "Has the address on this row bounced (and not been changed since)?"
  def bounced?(%__MODULE__{email_failed_at: %DateTime{}, email: e}) when is_binary(e) and e != "", do: true
  def bounced?(_), do: false

  def changeset(participant, attrs) do
    participant
    |> cast(attrs, [
      :build_id,
      :token,
      :name,
      :email,
      :phone,
      :claim_code,
      :email_opt_out
    ])
    |> update_change(:name, &clean/1)
    |> update_change(:email, &clean_downcase/1)
    |> update_change(:phone, &clean/1)
    |> validate_required([:build_id, :token, :name])
    |> validate_length(:name, min: 1, max: 80)
    # Format only — never verified (owner decision: reachable, not gated).
    # An email that cannot be delivered to is worse than none, because the
    # RSVP gate would count it as reachable.
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, message: "doesn't look like an email")
    |> validate_length(:email, max: 254)
    |> unique_constraint([:build_id, :token])
    |> clear_email_failure()
  end

  # UX-AUDIT-4 M2: the same rule `User.email_changeset/3` keeps – a new
  # address has not failed. Without it a guest who fixed "gmial" stayed marked
  # bounced, and every send kept skipping them.
  defp clear_email_failure(changeset) do
    case get_change(changeset, :email) do
      nil -> changeset
      _ -> changeset |> put_change(:email_failed_at, nil) |> put_change(:email_failed_reason, nil)
    end
  end

  @doc """
  True when the participant left a deliverable-looking email – and it has not
  bounced (UX-AUDIT-4 M2). A bounced address is no way to reach somebody, so
  the RSVP gate asks a guest holding one for an address that works.
  """
  def reachable?(%__MODULE__{email_failed_at: %DateTime{}}), do: false
  def reachable?(%__MODULE__{email: e}) when is_binary(e), do: String.contains?(e, "@")
  def reachable?(_), do: false

  defp clean(nil), do: nil
  defp clean(s) when is_binary(s), do: String.trim(s)
  defp clean(other), do: other

  defp clean_downcase(nil), do: nil
  defp clean_downcase(s) when is_binary(s), do: s |> String.trim() |> String.downcase()
  defp clean_downcase(other), do: other
end
