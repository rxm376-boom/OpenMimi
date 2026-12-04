defmodule Autogenesis.Participants do
  @moduledoc """
  The lightweight-identity layer that lets a build have real, notifiable, role-
  assignable MEMBERS without accounts — the onboarding path for the long tail
  (an HOA, a team, a club) where asking 300 non-technical people to sign up is
  the adoption killer.

  A participant is a guest who named themselves. Because it's keyed by the same
  caller `token` a guest already carries, everything downstream — role_name,
  member_roles, $context.caller_id, server-side scoping, the roster, and
  notification fan-out — treats a participant exactly like an account holder.

  Trust note: a token identifies a DEVICE, not a verified human, so participants
  are meant to hold LOW-privilege roles (the default-role-must-be-least-privileged
  rule makes that safe). Elevation to a privileged role stays an owner action.
  """
  import Ecto.Query, warn: false
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.Participant

  # UX-AUDIT-6 M1: records that ride somebody else's answer (a plus-one) or
  # the door (a walk-in) – never on the roster (`list_joined/1`).
  @companion_sources ~w(plus_one walk_in)
  # TEAMS-PLAN §1: came by a door rather than by the host's hand.
  @door_sources ~w(link domain)

  @doc """
  Create or update the participant bound to `token` on `build_id`. This is the
  onboarding write ("What's your name?" + optional contact). Idempotent on
  (build_id, token): re-opening updates rather than duplicating. A fresh record
  gets a claim_code so the identity can move to another device.
  """
  def upsert(build_id, token, attrs) when is_binary(token) do
    {anyway?, attrs} = Map.pop(attrs, "anyway")
    attrs = normalize(attrs)

    # NOT ALLOWED BACK (Autogenesis.EventBans): naming yourself is how a guest
    # becomes a member, so the device and the address given are both checked
    # at the write. `{:error, :removed}`.
    if Autogenesis.EventBans.banned?(build_id, {:guest, token, attrs["email"]}) do
      {:error, :removed}
    else
      case anyway? != true && same_address_here(build_id, token, attrs) do
        %{} = other -> {:error, {:claimable, other}}
        _ -> do_upsert(build_id, token, attrs)
      end
    end
  end

  # UX-AUDIT-7 M2 — THE SAME PERSON ON A SECOND DEVICE.
  #
  # Guest identity is a device-local token, so a laptop, or the same device
  # after a browser cleared its storage (iOS Safari does that to script-written
  # storage after seven days of not visiting), arrives as somebody who has
  # never been here. They answer again, and there are two Anas on the guest
  # list, two seats against the cap, and both addresses get everything. Three
  # weeks between an RSVP and an event is the normal case, and a browser
  # forgetting inside that window is the normal case too.
  #
  # THE ADDRESS IS NOT PROOF, which is why this does not simply bind the new
  # device to the old row. Anybody with the event's link can type anybody's
  # address, and silently handing them that person's identity would hand them
  # their answers, their claims, their private thread with the host and their
  # check-in code. So the address raises a QUESTION, and the one answer that
  # settles it is an email to the address on record – the proof a typed address
  # cannot carry, and the machinery `start_reclaim/2` already is.
  #
  # `{:error, {:claimable, %{name:, email:, invited:}}}` – the caller masks the
  # address and offers "that's me, send my link" and "not me, carry on", and
  # carrying on (`anyway: true`) writes the second row exactly as before.
  # Nobody is ever blocked.
  defp same_address_here(build_id, token, attrs) do
    with email when is_binary(email) and email != "" <- attrs["email"],
         %Participant{absorbed_at: nil} = p <- by_email(build_id, email),
         true <- p.token != token,
         # A row already bound to an ACCOUNT is not a guest identity to hand
         # back; that person signs in. `by_email/2` can still return one.
         true <- is_nil(Map.get(p, :user_id)) do
      %{name: p.name, email: p.email, invited: pending?(p)}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp do_upsert(build_id, token, attrs) do
    case get(build_id, token) do
      nil ->
        # A guest naming themselves arrived by the event's LINK (an invited
        # guest already has a row – their claim re-points it rather than
        # landing here), so the row records that. Platform-written.
        %Participant{}
        |> Participant.changeset(
          Map.merge(attrs, %{
            "build_id" => build_id,
            "token" => token,
            "claim_code" => gen_claim_code()
          })
        )
        |> Ecto.Changeset.put_change(:source, "link")
        |> given_by_self(attrs)
        |> Repo.insert()
        |> tap(fn
          {:ok, _} ->
            Autogenesis.Funnel.track("member_joined", %{
              build_id: build_id,
              props: %{"source" => "link", "subject" => "guest"}
            })

            Autogenesis.HostNews.joined_by_link(build_id, token)

          _ ->
            :ok
        end)

      %Participant{} = existing ->
        existing
        # Never null out fields the caller omitted (partial onboarding updates).
        |> Participant.changeset(drop_blank(attrs))
        |> given_by_self(attrs)
        |> Repo.update()
    end
  end

  @doc """
  The participant bound to `token` on this build, or nil.

  An ABSORBED row is not one: its identity has been folded into an account
  (Autogenesis.Identity), so the token is retired and resolves to nobody. The
  row itself stays — it still carries the name, the contact and the needs this
  person gave — but a device still holding the old token is an ordinary guest
  again rather than a way back into somebody's merged history.
  """
  def get(build_id, token) when is_binary(token) do
    from(p in Participant,
      where: p.build_id == ^build_id and p.token == ^token and is_nil(p.absorbed_at)
    )
    |> Repo.one()
  end

  def get(_build_id, _token), do: nil

  @doc "True if `token` names a participant on this build (i.e. a real member)."
  def exists?(build_id, token) when is_binary(token) do
    from(p in Participant,
      where: p.build_id == ^build_id and p.token == ^token and is_nil(p.absorbed_at)
    )
    |> Repo.exists?()
  end

  def exists?(_build_id, _token), do: false

  @doc """
  True if `token` names a participant who is on this build's list as a MEMBER
  – invited, or kept by the host – rather than somebody who named themselves
  on the link. The account-side twin is `Sandbox.full_member?/2`.
  """
  def full?(build_id, token) when is_binary(token) do
    from(p in Participant,
      where:
        p.build_id == ^build_id and p.token == ^token and is_nil(p.absorbed_at) and
          p.source not in ^@door_sources
    )
    |> Repo.exists?()
  end

  def full?(_build_id, _token), do: false

  @doc """
  TEAMS-PLAN §1: does the door still admit the guest this device holds? A
  participant who came by a door, while that door opens for them
  (`Visibility.door_admits_participant?/2`) – on the domain rung, one who
  proved an address at the domain.
  """
  def door_admits?(%{id: build_id} = build, token) when is_binary(token) do
    case get(build_id, token) do
      %Participant{source: s} = p when s in @door_sources -> Autogenesis.Visibility.door_admits_participant?(build, p)
      _ -> false
    end
  end

  def door_admits?(_build, _token), do: false

  @doc """
  The sources that mean "came by a door, not by the host's hand": a name
  typed on the link, and an address proven at the domain door.
  """
  def door_sources, do: @door_sources

  @doc "Joined participants who came by a door (the host's keep-them question)."
  def list_link(build_id) do
    build_id
    |> list_joined()
    |> Enum.filter(&(&1.source in @door_sources))
  end

  @doc "Record that the host kept these link participants (source → \"approved\")."
  def approve_link(build_id, tokens) when is_list(tokens) do
    {n, _} =
      from(p in Participant,
        where:
          p.build_id == ^build_id and p.token in ^tokens and p.source in ^@door_sources and
            is_nil(p.absorbed_at)
      )
      |> Repo.update_all(set: [source: "approved"])

    n
  end

  @doc """
  May this claim code open the build? An invitation's code opens any rung; the
  rejoin code a LINK guest was mailed opens only while the link does, so going
  invite-only is not undone by a code the host never sent.

  UX-AUDIT-6 M1: a PLUS-ONE's code is the same – a guest typed that address,
  not the host, so it must never be an invitation to an invite-only event.
  """
  def code_admits?(%{visibility: visibility} = build, %Participant{} = p) do
    cond do
      Autogenesis.Visibility.token_admits?(visibility) -> true
      # TEAMS-PLAN §1: a code the domain door mailed opens while that door
      # admits its address, like a link guest's while the link is open.
      p.source == "domain" -> Autogenesis.Visibility.door_admits_participant?(build, p)
      true -> p.source not in ["link", "plus_one"]
    end
  end

  def code_admits?(_build, _p), do: false

  @doc "All participants for a build (the account-less half of the roster)."
  def list(build_id) do
    # Read-through an open Autogenesis.ReadScope (the desk lists the roster
    # three times over). Off, and unchanged, everywhere else.
    Autogenesis.ReadScope.fetch({:participants, build_id}, fn ->
      from(p in Participant,
        where: p.build_id == ^build_id and is_nil(p.absorbed_at),
        order_by: [asc: p.inserted_at]
      )
      |> Repo.all()
    end)
  end

  @doc """
  Participants who have actually JOINED — excludes the "pending:" placeholder
  rows pre-provisioned by invite_by_email that nobody has claimed yet. The
  roster ("Members") must use this: an invitee who never opened the link is
  not a member.
  """
  def list_joined(build_id) do
    build_id
    |> list()
    |> Enum.reject(&pending?/1)
    # UX-AUDIT-6 M1: a plus-one or a walk-in with their own record is not on
    # the guest list – they hold no seat and answer nothing, so nobody chases
    # them or counts them as outstanding. `Companions` reaches them.
    |> Enum.reject(&(&1.source in @companion_sources))
  end

  @doc "The sources of a guest record that rides somebody else's answer, or the door."
  def companion_sources, do: @companion_sources

  @doc """
  Batch count of JOINED participants for a list of build ids — ONE grouped
  query, the same anti-flood shape as `Sandbox.collaborator_counts/1`. Ids
  with none are absent (callers default to 0).

  THE FILTER IS THE CONTRACT, and it is `list_joined/1`'s, expressed in SQL:
  an absorbed token is not a second person (their account holds the identity
  now) and a `pending:` placeholder is an invitee nobody has claimed. Counting
  either would inflate the roster the home rail subtracts answers from, and
  the card would say people are outstanding who do not exist.
  """
  def joined_counts([]), do: %{}

  def joined_counts(build_ids) when is_list(build_ids) do
    pending = "pending:%"

    companions = @companion_sources

    from(p in Participant,
      where:
        p.build_id in ^build_ids and is_nil(p.absorbed_at) and
          not like(p.token, ^pending) and p.source not in ^companions,
      group_by: p.build_id,
      select: {p.build_id, count(p.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc "Pre-provisioned email invitees who have NOT claimed their identity yet."
  def list_pending_invited(build_id) do
    build_id
    |> list()
    |> Enum.filter(&pending?/1)
  end

  defp pending?(%Participant{token: t}), do: is_binary(t) and String.starts_with?(t, "pending:")

  @doc """
  Remove the participant bound to `token` from this build (roster removal by
  a manager). Their device token stops being a member; if they open the app
  again they're an ordinary guest, subject to the build's visibility.
  """
  def remove(build_id, token) when is_binary(token) do
    case get(build_id, token) do
      nil -> {:error, :not_found}
      %Participant{} = p -> Repo.delete(p)
    end
  end

  def remove(_build_id, _token), do: {:error, :not_found}

  @doc """
  Participants reachable by email for fan-out: they left an email AND have NOT
  opted out (CAN-SPAM/CASL — a suppressed address is never mailed).
  """
  def with_contact(build_id, opts \\ []) do
    # UX-AUDIT-4 M2: an address that BOUNCED is never mailed again, however
    # critical the news – it cannot arrive, and every hard bounce sent again
    # counts against the sending domain for every host on Mimi. The host is
    # told on their desk and in People instead, where the fix is one field.
    base =
      from(p in Participant,
        where:
          p.build_id == ^build_id and not is_nil(p.email) and p.email != "" and
            is_nil(p.absorbed_at) and is_nil(p.email_failed_at)
      )

    # AN OPT-OUT IS FROM CHATTER, NOT FROM THE EVENT ITSELF.
    #
    # `email_opt_out` was built for blasts, reminders and roundups, and it is
    # right for all of them. Applied to a CHANGE OF PLAN it does something
    # nobody chose: a guest who muted the chatter turns up to a cancelled
    # event, or on the wrong day, having been told nothing. Unsubscribing from
    # "bring a dish" is not consent to be left standing outside.
    #
    # So the announce / cancel / restore path — and ONLY that path — passes
    # `critical: true`. Everything else keeps the filter. The mail itself says
    # why it arrived (see UserNotifier's `note:`), and the unsubscribe link
    # still rides along, because the next ordinary blast will honour it.
    query =
      if Keyword.get(opts, :critical, false),
        do: base,
        else: from(p in base, where: p.email_opt_out == false)

    Repo.all(query)
  end

  @salt "participant unsubscribe"

  @doc "A signed, tamper-proof unsubscribe token for a participant."
  def unsubscribe_token(%Participant{id: id}) do
    Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, id)
  end

  @doc """
  Honor an unsubscribe link: verify the signed token and suppress that
  participant's email. Returns {:ok, participant} or :error. No max_age — an
  unsubscribe link must work indefinitely.
  """
  def unsubscribe(token) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: :infinity) do
      {:ok, id} ->
        case Repo.get(Participant, id) do
          nil ->
            :error

          %Participant{} = p ->
            p |> Participant.changeset(%{"email_opt_out" => true}) |> Repo.update()
        end

      _ ->
        :error
    end
  end

  def unsubscribe(_), do: :error

  @doc """
  UX-AUDIT M9: who an unsubscribe link belongs to, WITHOUT acting on it — the
  page asks what should stop before anything does (and a mail scanner that
  opens every link no longer unsubscribes anybody). `{:ok, participant}` or
  `:error`.
  """
  def read_unsubscribe(token) when is_binary(token) do
    with {:ok, id} <- Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: :infinity),
         %Participant{} = p <- Repo.get(Participant, id) do
      {:ok, p}
    else
      _ -> :error
    end
  end

  def read_unsubscribe(_), do: :error

  @doc """
  Pre-provision an INVITED participant by email (no account required). Creates a
  claimable placeholder — a pending token + a claim_code — that the invitee turns
  into their real device identity when they open the link (see claim/3 and the
  invite-join path). Idempotent per (build, email): re-inviting returns the
  existing pending record so the claim code stays stable.
  """
  def invite_by_email(build_id, email, name \\ nil, sender_id \\ nil) when is_binary(email) do
    e = email |> String.trim() |> String.downcase()

    # NOT ALLOWED BACK (Autogenesis.EventBans): no invitation to a banned
    # address, whoever sends it.
    if Autogenesis.EventBans.banned?(build_id, {:email, e}) do
      {:error, :removed}
    else
      with {:ok, p} <- provision_invitee(build_id, e, name), do: note_inviter(p, sender_id)
    end
  end

  # D6: who sent it. A HOST's invitation is recorded over anyone's (it is the
  # one that means "I chose them"); a guest's only fills an empty slot, so a
  # later guest invitation never takes a host's choice away.
  defp note_inviter(%Participant{} = p, sender_id) when is_integer(sender_id) do
    host? =
      case Autogenesis.Sandbox.get_build(p.build_id) do
        %{} = b -> b.owner_id == sender_id or Autogenesis.Sandbox.cohost?(b.id, sender_id)
        _ -> false
      end

    if host? or is_nil(p.invited_by_id),
      do: p |> Ecto.Changeset.change(invited_by_id: sender_id) |> Repo.update(),
      else: {:ok, p}
  rescue
    _ -> {:ok, p}
  end

  defp note_inviter(p, _sender_id), do: {:ok, p}

  defp provision_invitee(build_id, e, name) do
    case by_email(build_id, e) do
      # Somebody who came by the link and is now invited by name IS invited:
      # the invitation is the host's decision, so their standing follows it.
      %Participant{source: s} = existing when s in @door_sources ->
        existing |> Ecto.Changeset.change(source: "invite") |> Repo.update()

      %Participant{} = existing ->
        {:ok, existing}

      nil ->
        %Participant{}
        |> Participant.changeset(%{
          "build_id" => build_id,
          "token" => "pending:" <> Ecto.UUID.generate(),
          "name" => invitee_name(name),
          "email" => e,
          "claim_code" => gen_claim_code()
        })
        |> Ecto.Changeset.put_change(:source, "invite")
        # A host typed it (EmailConsent).
        |> Ecto.Changeset.put_change(:email_by, "host")
        |> Repo.insert()
    end
  end

  @doc """
  UX-AUDIT-2 M6 — pre-provision an invitee who has only a PHONE NUMBER.

  The same claimable placeholder an email invitation makes (a `pending:`
  token and a claim code), keyed on the number instead of the address. Nothing
  is sent from here: the host texts the invitation from their own device, and
  the link in it carries this person's code, so their answer lands on THEIR
  row rather than as an anonymous link guest. Idempotent per (build, number).
  """
  def invite_by_phone(build_id, phone, name \\ nil, sender_id \\ nil) when is_binary(phone) do
    case normalize_phone(phone) do
      nil ->
        {:error, :bad_phone}

      p ->
        made =
          case Repo.get_by(Participant, build_id: build_id, phone: p) do
            %Participant{} = existing ->
              {:ok, existing}

            nil ->
              %Participant{}
              |> Participant.changeset(%{
                "build_id" => build_id,
                "token" => "pending:" <> Ecto.UUID.generate(),
                "name" => invitee_name(name),
                "phone" => p,
                "claim_code" => gen_claim_code()
              })
              |> Ecto.Changeset.put_change(:source, "invite")
              |> Repo.insert()
          end

        with {:ok, row} <- made, do: note_inviter(row, sender_id)
    end
  end

  @doc false
  # Digits, with the leading + kept: "(555) 010-2030" and "555-010-2030" are
  # one person. Too short to be a number is no number.
  def normalize_phone(phone) when is_binary(phone) do
    trimmed = String.trim(phone)
    digits = String.replace(trimmed, ~r/\D/, "")
    plus = if String.starts_with?(trimmed, "+"), do: "+", else: ""

    if String.length(digits) >= 6 and String.length(digits) <= 15, do: plus <> digits, else: nil
  end

  def normalize_phone(_), do: nil

  @doc "Lookup by claim code (to migrate a role assignment before re-pointing)."
  def get_by_claim_code(build_id, code) when is_binary(code), do: by_code(build_id, code)

  def get_by_claim_code(_build_id, _code), do: nil

  @doc "Lookup by email (invite pre-provisioning / cross-device claim by email)."
  def by_email(build_id, email) when is_binary(email) do
    e = email |> String.trim() |> String.downcase()
    Repo.get_by(Participant, build_id: build_id, email: e)
  end

  def by_email(_build_id, _email), do: nil

  @doc """
  Re-attach an existing participant identity to a NEW device token (cross-device
  continuity). The person presents the claim_code they were given/emailed; on a
  match we repoint the record's token to their new device's token so their name,
  role, and data follow them. Returns {:ok, participant} or {:error, :not_found}.
  """
  def claim(build_id, claim_code, new_token)
      when is_binary(claim_code) and is_binary(new_token) do
    case by_code(build_id, claim_code) do
      nil ->
        {:error, :not_found}

      # NOT ALLOWED BACK (Autogenesis.EventBans): the identity being claimed,
      # its address, or the device claiming it.
      %Participant{} = p ->
        if Autogenesis.EventBans.banned?(build_id, {:guest, p.token, p.email}) or
             Autogenesis.EventBans.banned?(build_id, new_token) do
          {:error, :removed}
        else
          p
          |> Participant.changeset(%{"token" => new_token})
          |> Repo.update()
        end
    end
  end

  @doc """
  Redeem a claim code AS A SIGNED-IN USER.

  A CODE IS A KEY, NEVER PROOF OF AN INBOX (UX-AUDIT-3 H1, Sep 19 2026). It
  rides the button of every guest email, and emails get forwarded; the old rule
  – redeeming proves the inbox, so the address joins the account's verified set
  and every build the guest touched folds in – meant a forwarded invitation
  handed a stranger's address, and every invitation later sent to it, to
  whoever tapped the button signed in. Email IS the identity that unifies an
  account (owner, Sep 19 2026), and an address becomes an account's only by
  signing up with it or confirming it. So this redeems only an invitation sent
  to an address the account ALREADY holds; anyone else keeps their own identity
  and the invitation stays with its invitee (`{:error, :not_yours}`).

  Two shapes reach this. A PENDING row (`pending:` token, invited by email and
  never opened) has no history: it is bound to the account and retired. A real
  guest token DOES have history — RSVPs, claims, votes, photos, messages — and
  is absorbed, so all of it becomes the account's.

  Returns `{:ok, map}` describing what happened, `{:error, :not_found}`,
  `{:error, :not_yours}`, or `{:error, :removed}` when the account or the
  invitation is banned from the event (`Autogenesis.EventBans`).
  """
  def claim_for_user(build_id, claim_code, user_id)
      when is_binary(claim_code) and is_integer(user_id) do
    case by_code(build_id, claim_code) do
      nil ->
        {:error, :not_found}

      %Participant{absorbed_at: %DateTime{}} ->
        {:ok, %{already: true}}

      # NOT ALLOWED BACK (Autogenesis.EventBans): the account, or the guest
      # identity / address the code belongs to.
      %Participant{} = p when is_integer(build_id) ->
        cond do
          Autogenesis.EventBans.banned?(build_id, user_id) or
              Autogenesis.EventBans.banned?(build_id, {:guest, p.token, p.email}) ->
            {:error, :removed}

          not addressed_to?(p, user_id) ->
            {:error, :not_yours}

          true ->
            redeem_for_user(p, build_id, user_id)
        end

      %Participant{} = p ->
        if addressed_to?(p, user_id), do: redeem_for_user(p, build_id, user_id), else: {:error, :not_yours}
    end
  end

  def claim_for_user(_build_id, _code, _user_id), do: {:error, :not_found}

  @doc false
  # Was this invitation sent to an address this account already holds? The
  # account's own sign-up address or one it confirmed – `user_by_any_email/1`
  # reads exactly that set. An invitation with no address (a texted one) is
  # nobody's by this test.
  def addressed_to?(%Participant{email: email}, user_id) when is_binary(email) and email != "" do
    case Autogenesis.Accounts.user_by_any_email(email) do
      %{id: ^user_id} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  def addressed_to?(_p, _user_id), do: false

  defp redeem_for_user(%Participant{} = p, build_id, user_id) do
    result =
      case p.token do
        "guest:" <> _ ->
          # THIS EVENT'S ROWS ONLY. The code was mailed about this event, and a
          # token is a device that may carry other people's events (audit
          # review, Sep 19 2026 – `Identity.absorb_one/3`).
          case Autogenesis.Identity.absorb_one(user_id, p.token, build_id) do
            {:ok, tally} -> {:ok, Map.put(tally, :absorbed, true)}
            {:error, reason} -> {:error, reason}
          end

        _ ->
          retire_pending(p, build_id, user_id)
      end

    with {:ok, _} <- result do
      adopt_name(user_id, p)
      elevate_if_asked(build_id, p.email, user_id)
    end

    result
  end

  # The name they gave the event comes with them into an account that has
  # none – a co-host's sign-in makes the account on the spot, and without
  # this the event's lists switched them to "Mimi user" (walk, Journey 34).
  # An account that already has a name keeps its own.
  #
  # ONLY A NAME THEY GAVE THEMSELVES (`source` "link": they named themselves
  # on the event's link). An invitation's name is the HOST's word for them –
  # "Ana – bar staff", "Uncle Bob" – and an account name follows a person to
  # every event they are ever on; the host shows their own word on their own
  # lists already.
  defp adopt_name(user_id, %Participant{source: "link", name: name}) when is_binary(name),
    do: adopt_name(user_id, name)

  defp adopt_name(_user_id, %Participant{}), do: :ok

  defp adopt_name(user_id, name) when is_binary(name) do
    name = String.trim(name)

    with true <- name != "" and name != invitee_fallback_name(),
         %Autogenesis.Accounts.User{signature_name: blank} = user when blank in [nil, ""] <-
           Autogenesis.Accounts.get_user(user_id) do
      Autogenesis.Accounts.update_profile(user, %{"signature_name" => name})
    end

    :ok
  rescue
    _ -> :ok
  end

  defp adopt_name(_user_id, _name), do: :ok

  @doc """
  WALK 2026-10-09 F04: the same-device merge brings the name too. A guest
  who answered as "Priya" on the link, then made an account to sign the
  guestbook, became "Mimi user" on the guestbook and the guest list – the
  claim-code door already carried the name (`adopt_name/2`), the device's
  own door did not. The newest name this token gave itself on these events,
  into an account that has none; the same "link"-only rule, for the same
  reason.
  """
  def adopt_self_name(user_id, token, build_ids)
      when is_integer(user_id) and is_binary(token) and is_list(build_ids) do
    from(p in Participant,
      where: p.token == ^token and p.build_id in ^build_ids and p.source == "link",
      order_by: [desc: p.updated_at],
      limit: 1
    )
    |> Repo.one()
    |> case do
      %Participant{} = p -> adopt_name(user_id, p)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def adopt_self_name(_user_id, _token, _build_ids), do: :ok

  # ---- a co-host invitation to somebody without an account -----------------
  #
  # UX-AUDIT-3 M3: the owner ticks "Invite as co-host" for their manager, who
  # has no account yet. Only an account can be a co-host (a participant token
  # is a device, not a verified person), so the elevation used to be DROPPED
  # on this path while the host was told "Co-host invite sent". Now the intent
  # is kept against the address and lands the moment an account holding that
  # address arrives – the invitation's own link after signing in
  # (`claim_for_user/3`), or signing up with the address (`Identity`).

  @cohost_key "cohost_invites"

  @doc "Remember that the invitation to `email` asked them to co-host."
  def mark_cohost_intent(build_id, email) when is_integer(build_id) and is_binary(email) do
    e = email |> String.trim() |> String.downcase()
    emails = MapSet.put(cohost_emails(build_id), e)
    Autogenesis.Sandbox.Store.put_quiet(build_id, @cohost_key, %{"emails" => emails |> MapSet.to_list() |> Enum.sort()})
    :ok
  end

  def mark_cohost_intent(_, _), do: :ok

  @doc "Was the invitation to this address a co-host invitation still waiting?"
  def cohost_intent?(build_id, email) when is_integer(build_id) and is_binary(email),
    do: MapSet.member?(cohost_emails(build_id), email |> String.trim() |> String.downcase())

  def cohost_intent?(_, _), do: false

  defp cohost_emails(build_id) do
    case Autogenesis.Sandbox.Store.get_raw(build_id, @cohost_key, nil) do
      %{"emails" => l} when is_list(l) -> MapSet.new(l)
      _ -> MapSet.new()
    end
  rescue
    _ -> MapSet.new()
  end

  @doc """
  An account holding `email` is now on the event: if the invitation to that
  address asked them to co-host, they are one, and the hosts hear it.
  """
  def elevate_if_asked(build_id, email, user_id) when is_integer(build_id) and is_integer(user_id) do
    if cohost_intent?(build_id, email) do
      case Autogenesis.Sandbox.set_cohost(build_id, user_id, true) do
        {:ok, _} ->
          e = email |> String.trim() |> String.downcase()
          left = cohost_emails(build_id) |> MapSet.delete(e) |> MapSet.to_list() |> Enum.sort()
          Autogenesis.Sandbox.Store.put_quiet(build_id, @cohost_key, %{"emails" => left})

          with %{} = build <- Autogenesis.Sandbox.get_build(build_id),
               %{} = user <- Autogenesis.Accounts.get_user(user_id) do
            Autogenesis.HostNotify.user(
              build.owner_id,
              build,
              "#{cohost_name(build_id, e, user)} signed in and is a co-host now",
              %{"kind" => "cohost_joined", "open" => "event"}
            )
          end

          :ok

        _ ->
          :ok
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  def elevate_if_asked(_, _, _), do: :ok

  # Who the HOST is told signed in: the account's own name, else the name the
  # invitation carried – the host's own word for them, shown back to the
  # host – never "Mimi user" (walk, Journey 33: "Mimi user signed in and is a
  # co-host now").
  # Last of all the address the host typed on the invitation – this notice is
  # the host's alone, about an address they wrote (walk, Journey 35: invited
  # by address alone, it still read "Mimi user signed in and is a co-host").
  defp cohost_name(build_id, email, user) do
    case user do
      %{signature_name: n} when is_binary(n) and n != "" ->
        n

      _ ->
        case by_email(build_id, email) do
          %Participant{name: n} when is_binary(n) and n != "" ->
            if n == invitee_fallback_name(), do: account_or_address(user, email), else: n

          _ ->
            account_or_address(user, email)
        end
    end
  rescue
    _ -> account_or_address(user, email)
  end

  defp account_or_address(user, email) do
    case Autogenesis.Accounts.User.signature_name(user) do
      n when n in [nil, ""] -> email
      n -> if n == Autogenesis.Accounts.User.fallback_name(), do: email, else: n
    end
  end

  # ---- "I'm Ana": a fresh code to the invitee's own inbox --------------------
  #
  # The link someone else is holding opens the event as THEM. The invitee proves
  # who they are the one way a forwarded link cannot: a new code, mailed to the
  # address the invitation went to, which replaces the old one – so every
  # forwarded copy of the old button stops working at the same moment. The
  # new email's own button binds once, within the hour (`reclaim_ready?/2`);
  # typing the code works through `claim/3` as it always has.

  @reclaim_seconds 3600

  @doc """
  Issue a fresh code for the invitation `code` names and mark it ready to be
  reclaimed. `{:ok, participant}` (with the NEW code) | `{:error, :no_email}` |
  `{:error, :not_found}`.
  """
  def start_reclaim(build_id, code) when is_integer(build_id) and is_binary(code) do
    case get_by_claim_code(build_id, code |> String.trim() |> String.upcase()) do
      %Participant{absorbed_at: nil, email: email} = p when is_binary(email) and email != "" ->
        with {:ok, fresh} <- p |> Ecto.Changeset.change(claim_code: gen_claim_code()) |> Repo.update() do
          Autogenesis.Sandbox.Store.put_quiet(build_id, reclaim_key(fresh.claim_code), %{
            "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
          })

          {:ok, fresh}
        end

      %Participant{absorbed_at: nil} ->
        {:error, :no_email}

      _ ->
        {:error, :not_found}
    end
  end

  def start_reclaim(_build_id, _code), do: {:error, :not_found}

  @doc """
  The same act, reached by ADDRESS instead of by code (UX-AUDIT-7 M2).

  A guest arriving on a second device – or the same one after the browser
  forgot – has no code to present: the rejoin link that carries it is in an
  email they may not have to hand, and the thing they naturally reach for is
  the link that was shared with everyone. So they type the address they
  answered with, and a fresh code goes to THAT address and nowhere else.

  The proof is the inbox, exactly as in `start_reclaim/2`. Typing somebody
  else's address gets you nothing but an email they will read, which is why
  this can be offered to anybody on a public link without handing out an
  identity. Callers must still throttle per address.
  """
  def start_reclaim_by_email(build_id, email) when is_integer(build_id) and is_binary(email) do
    case by_email(build_id, email) do
      %Participant{absorbed_at: nil, email: e} = p when is_binary(e) and e != "" ->
        if is_nil(Map.get(p, :user_id)) do
          start_reclaim(build_id, p.claim_code)
        else
          {:error, :has_account}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def start_reclaim_by_email(_, _), do: {:error, :not_found}

  @doc "Was this code mailed by `start_reclaim/2` within the hour, and not used yet?"
  def reclaim_ready?(build_id, code) when is_integer(build_id) and is_binary(code) do
    with %{"at" => at} <- Autogenesis.Sandbox.Store.get_raw(build_id, reclaim_key(code), nil),
         {:ok, dt, _} <- DateTime.from_iso8601(at) do
      DateTime.diff(DateTime.utc_now(), dt) < @reclaim_seconds
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  def reclaim_ready?(_, _), do: false

  @doc "Spend a reclaim: its link binds once."
  def clear_reclaim(build_id, code) when is_integer(build_id) and is_binary(code) do
    if reclaim_ready?(build_id, code), do: Autogenesis.Sandbox.Store.put_quiet(build_id, reclaim_key(code), %{})
    :ok
  rescue
    _ -> :ok
  end

  def clear_reclaim(_, _), do: :ok

  defp reclaim_key(code), do: "reclaim:" <> code

  @doc """
  "NOT ANA?" – the device that just opened an invitation hands it back. Only an
  INVITED participant this device holds, so a guest who named themselves
  (`source: "link"`) cannot be released into a pending row nobody sent. The
  row goes back to `pending:` with its code unchanged, so the invitee's own
  email still works, and the caller's RSVP moves back with it – an answer
  given under somebody else's name was that name's, not this device's.

  `{:ok, pending_token}` | `{:error, :not_found}`.
  """
  def release_invite(build_id, guest_id) when is_integer(build_id) and is_binary(guest_id) do
    # UX-AUDIT-4 M4: somebody the host added by name (`source: "host"`) was
    # invited too, once a contact went on their row – and handed back, the row
    # goes back to being the host's `named:` entry, still on the list with the
    # host's answer, rather than becoming an invitation nobody opened.
    row =
      from(p in Participant,
        where: p.build_id == ^build_id and p.token == ^guest_id and p.source in ["invite", "host"]
      )
      |> Repo.one()

    case row do
      %Participant{absorbed_at: nil} = p ->
        pending = if(p.source == "host", do: Participant.named_prefix(), else: "pending:") <> Ecto.UUID.generate()

        with {:ok, _} <- p |> Ecto.Changeset.change(token: pending) |> Repo.update() do
          Autogenesis.Rsvps.migrate_key(build_id, guest_id, pending)
          {:ok, pending}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def release_invite(_, _), do: {:error, :not_found}

  @doc """
  ONE PERSON, ONE RECORD (owner, Sep 19 2026: "obviously"). A guest record the
  host just gave an email – somebody added by name, or an invitation whose
  address was corrected – whose address belongs to an ACCOUNT is that account:
  the row is retired into it, the host's answer moves onto it, and the account
  joins the event (`retire_pending/3`, the same fold an invitation opened by an
  account makes). Without it the one person was counted twice until they
  opened the guest link.

  Only a row nobody has acted as yet (named by the host, or a pending
  invitation): a guest who answered on their own device has their own history,
  and folds in when they sign up (email is the identity that unifies an
  account). `{:merged, user_id}` or `:none`.
  """
  def merge_into_account(%Participant{absorbed_at: nil, email: email, build_id: build_id, token: token} = p)
      when is_binary(email) and email != "" and is_binary(token) do
    with true <- Participant.named?(p) or String.starts_with?(token, "pending:"),
         %Autogenesis.Accounts.User{id: uid} <- Autogenesis.Accounts.user_by_any_email(email) do
      retire_pending(p, build_id, uid)
      {:merged, uid}
    else
      _ -> :none
    end
  rescue
    _ -> :none
  end

  def merge_into_account(_), do: :none

  # A pre-provisioned invitee has nothing to move: no token has ever acted as
  # them. Bind the row to the account, retire it so it stops being listed as a
  # pending invitee, and join them to the event.
  defp retire_pending(%Participant{} = p, build_id, user_id) do
    p
    |> Ecto.Changeset.change(%{
      user_id: user_id,
      absorbed_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Repo.update()

    # UX-AUDIT-4 M4: a guest the HOST put on the list by name carries the
    # answer the host took for them ("the Jones party of 4, going"). Once they
    # open their invitation as an account, that answer is the account's – left
    # on the retired token it would still hold four seats while the account
    # showed as somebody who had not answered. (A pending row has no answer,
    # so this moves nothing there.)
    if Participant.named?(p) and is_integer(build_id),
      do: Autogenesis.Rsvps.migrate_key(build_id, p.token, to_string(user_id))

    try do
      build = Autogenesis.Sandbox.get_build!(build_id)
      # A redeemed invitation is a real membership, whatever the rung.
      Autogenesis.Sandbox.add_member(build, user_id, "claim")
    rescue
      _ -> :ok
    end

    {:ok, %{builds: 1, rows: 0, absorbed: false}}
  end

  # ---- UX-AUDIT-4 M2: an address that bounced ------------------------------
  #
  # The bounce webhook recorded a failure on an ACCOUNT only, so a guest's
  # mistyped address ("ana@gmial.com") bounced into nothing: the host saw Ana
  # as invited for ever, the desk counted her as somebody who had not opened
  # it, and Resend and the chase mailed the dead address again. A bounce is a
  # fact about the ADDRESS, so it lands on every guest record holding it.

  @doc """
  Mark every guest record holding `address` as bounced. Returns the rows that
  were NOT already marked, so the caller counts each bounce once however often
  the provider reports it. Best-effort: `[]` on anything unexpected.
  """
  def note_bounce(address, reason) when is_binary(address) do
    e = address |> String.trim() |> String.downcase()
    at = DateTime.utc_now() |> DateTime.truncate(:second)
    text = reason |> to_string() |> String.slice(0, 200)

    if e == "" do
      []
    else
      fresh = from(p in Participant, where: p.email == ^e and is_nil(p.email_failed_at)) |> Repo.all()

      from(p in Participant, where: p.email == ^e)
      |> Repo.update_all(set: [email_failed_at: at, email_failed_reason: text])

      fresh
    end
  rescue
    _ -> []
  end

  def note_bounce(_address, _reason), do: []

  @doc """
  The guest records on this event whose address bounced, oldest first – what
  People shows the host with a field to fix each one. Reads `list/1`, so the
  desk's open `ReadScope` serves it without a second read of the table.
  """
  def bounced(build_id) do
    build_id
    |> list()
    |> Enum.filter(&Participant.bounced?/1)
  rescue
    _ -> []
  end

  @doc "How many guest records on this event hold a bounced address."
  def bounced_count(build_id), do: length(bounced(build_id))

  @doc "One guest record on this event by its id (not absorbed), or nil."
  def get_by_id(build_id, id) when is_integer(build_id) and is_integer(id) do
    from(p in Participant, where: p.build_id == ^build_id and p.id == ^id and is_nil(p.absorbed_at))
    |> Repo.one()
  end

  def get_by_id(build_id, id) when is_integer(build_id) and is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> get_by_id(build_id, n)
      _ -> nil
    end
  end

  def get_by_id(_, _), do: nil

  @doc """
  A corrected address on one guest record. Clears the bounce (the changeset
  does – a new address has not failed). `{:ok, participant}` or
  `{:error, :invalid | :same | :taken | :removed}`:

    * `:same` – that IS the address that bounced; sending to it again would
      bounce again.
    * `:taken` – another record on this event already has it.
    * `:removed` – the address is not allowed back (`EventBans`).
  """
  # `by`: who typed the corrected address – "host" or "self" (EmailConsent).
  def change_email(p, email, by \\ "host")

  def change_email(%Participant{} = p, email, by) when is_binary(email) do
    e = email |> String.trim() |> String.downcase()

    cond do
      not email?(e) ->
        {:error, :invalid}

      e == p.email ->
        {:error, :same}

      match?(%Participant{}, by_email(p.build_id, e)) ->
        {:error, :taken}

      Autogenesis.EventBans.banned?(p.build_id, {:email, e}) ->
        {:error, :removed}

      true ->
        with {:ok, updated} <-
               p
               |> Participant.changeset(%{"email" => e})
               |> Ecto.Changeset.put_change(:email_by, if(by == "self", do: "self", else: "host"))
               |> Repo.update() do
          clear_bounce_elsewhere(p, e)
          {:ok, updated}
        end
    end
  end


  def change_email(_p, _email, _by), do: {:error, :invalid}

  # A BOUNCE IS RECORDED EVERYWHERE, SO THE FIX LANDS EVERYWHERE (audit review,
  # Sep 19 2026). `note_bounce/2` marks every row holding the dead address, on
  # all of this person's events – right, because a dead address is dead
  # wherever it is written, and a domain that keeps mailing one gets filed as
  # spam. But the correction only ever touched the row the host was looking
  # at, so their other events went on skipping that guest for good, including
  # for notices marked critical, and nobody was told. The asymmetry was the
  # defect; the clear now follows the mark.
  defp clear_bounce_elsewhere(%Participant{email: old, id: id}, new_email)
       when is_binary(old) and old != "" do
    from(p in Participant,
      where: p.email == ^old and p.id != ^id and not is_nil(p.email_failed_at)
    )
    |> Repo.update_all(set: [email: new_email, email_failed_at: nil, email_failed_reason: nil])

    :ok
  rescue
    _ -> :ok
  end

  defp clear_bounce_elsewhere(_p, _new), do: :ok

  # ---- UX-AUDIT-4 M4: somebody the host put on the list by name ------------
  #
  # "Jones, party of four, for the wine dinner" arrives by phone; a parent says
  # yes at pickup. The list is what capacity, the headcount, the download and
  # the door all read, and nothing could go on it without an address or a
  # number. A NAMED row is a guest record with a `named:` token no device can
  # hold, its name, and optionally a contact. It is JOINED from the moment it
  # exists (on the roster, answerable, countable), and it receives nothing:
  # every message Mimi sends a guest needs an address, a number or a device.

  @doc """
  Put `name` on the list with no contact, or with the one the host gave
  (`{:email, e}` | `{:phone, p}` | nil – see `contact/1`). The answer is
  written by the caller through the one RSVP write path. `{:ok, participant}`
  or `{:error, :invalid | :taken | :removed | changeset}`.
  """
  def add_named(build_id, name, contact \\ nil) when is_integer(build_id) do
    clean = name |> to_string() |> String.trim() |> String.slice(0, 80)

    extra =
      case contact do
        {:email, e} -> %{"email" => e}
        {:phone, ph} -> %{"phone" => ph}
        _ -> %{}
      end

    cond do
      clean == "" ->
        {:error, :invalid}

      match?({:email, _}, contact) and match?(%Participant{}, by_email(build_id, elem(contact, 1))) ->
        {:error, :taken}

      match?({:email, _}, contact) and Autogenesis.EventBans.banned?(build_id, {:email, elem(contact, 1)}) ->
        {:error, :removed}

      true ->
        %Participant{}
        |> Participant.changeset(
          Map.merge(extra, %{
            "build_id" => build_id,
            "token" => Participant.named_prefix() <> Ecto.UUID.generate(),
            "name" => clean,
            "claim_code" => gen_claim_code()
          })
        )
        # Platform-written: the host put them here, and typed any address.
        |> Ecto.Changeset.put_change(:source, "host")
        |> Ecto.Changeset.put_change(:email_by, if(extra["email"], do: "host"))
        |> Repo.insert()
    end
  end

  @doc """
  A contact for somebody already on the list – a named row that had none, or
  a new number. `{:ok, participant}` or the `add_named/3` errors.
  """
  def add_contact(%Participant{} = p, {:email, e}) do
    cond do
      e == p.email -> {:ok, p}
      match?(%Participant{}, by_email(p.build_id, e)) -> {:error, :taken}
      Autogenesis.EventBans.banned?(p.build_id, {:email, e}) -> {:error, :removed}
      # The host typed it (EmailConsent).
      true -> p |> Participant.changeset(%{"email" => e}) |> Ecto.Changeset.put_change(:email_by, "host") |> Repo.update()
    end
  end

  def add_contact(%Participant{} = p, {:phone, ph}),
    do: p |> Participant.changeset(%{"phone" => ph}) |> Repo.update()

  def add_contact(_p, _contact), do: {:error, :invalid}

  @doc """
  What the host typed in "Email or number", read: `{:email, e}`,
  `{:phone, p}`, `nil` for nothing, or `:invalid`. Pure.
  """
  def contact(raw) when is_binary(raw) do
    t = String.trim(raw)

    cond do
      t == "" -> nil
      String.contains?(t, "@") -> if email?(String.downcase(t)), do: {:email, String.downcase(t)}, else: :invalid
      p = normalize_phone(t) -> {:phone, p}
      true -> :invalid
    end
  end

  def contact(_), do: nil

  # The participant changeset's own shape, so what passes here saves there.
  defp email?(e) when is_binary(e),
    do: Regex.match?(~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, e) and String.length(e) <= 254

  defp email?(_), do: false

  # ---- helpers ----

  defp normalize(attrs) when is_map(attrs) do
    Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
  end

  # The guest's OWN device wrote an address (their RSVP, naming themselves on
  # the link): it is theirs to be emailed at (EmailConsent). An invited guest
  # confirming the address a host typed makes it theirs too.
  defp given_by_self(changeset, attrs) do
    case attrs["email"] || attrs[:email] do
      e when is_binary(e) and e != "" -> Ecto.Changeset.put_change(changeset, :email_by, "self")
      _ -> changeset
    end
  end

  defp drop_blank(attrs) do
    attrs
    |> Enum.reject(fn {_k, v} -> is_nil(v) or (is_binary(v) and String.trim(v) == "") end)
    |> Map.new()
  end

  # 10 random bytes -> 16 Base32 chars = 80 bits. The old 4-byte/6-char code was
  # ~30 bits — brute-forceable if claim attempts aren't throttled. The code rides
  # in an invite URL (not hand-typed), so length is free; uppercase Base32 keeps
  # the join-time `String.upcase` normalization idempotent, and exact-match
  # lookups mean old short codes keep working alongside new ones.
  @doc "A fresh claim code (UX-AUDIT-6 M1: `Companions` mints records too)."
  def gen_code, do: gen_claim_code()

  @doc "A fresh invitation code – for the doors that make a place outside this module (`DoorCodes`)."
  def new_claim_code, do: gen_claim_code()

  # A CODE A PERSON CAN READ OUT (walk, Journey 14). The code is shown on the
  # "one thing to keep" step and typed back on another device, and Base32's
  # alphabet holds I, L and O: a guest read "I7ZL…" as "17ZL…" and was told it
  # didn't match. New codes are Crockford's alphabet – no I, L, O or U – so a
  # typed 1 or 0 can only mean one thing, and `by_code/2` reads I and L as 1
  # and O as 0. Still 16 symbols, 80 bits. Codes minted before keep working:
  # the exact match is tried first.
  @crockford ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"

  defp gen_claim_code do
    <<n::80>> = :crypto.strong_rand_bytes(10)
    for i <- 15..0//-1, into: "", do: <<Enum.at(@crockford, Bitwise.band(Bitwise.bsr(n, i * 5), 31))>>
  end

  # Exact first (every code ever minted), then as a person would have meant
  # it: case, spaces and dashes don't matter, and I/L/O are 1/1/0.
  defp by_code(build_id, code) do
    cleaned = code |> String.trim() |> String.upcase() |> String.replace(~r/[\s-]/u, "")
    meant = cleaned |> String.replace(["I", "L"], "1") |> String.replace("O", "0")

    [code, cleaned, meant]
    |> Enum.uniq()
    |> Enum.find_value(fn c -> c != "" && Repo.get_by(Participant, build_id: build_id, claim_code: c) end)
  end

  @invitee_fallback "Guest"

  @doc "What an invitee the host named nothing is called until they choose."
  def invitee_fallback_name, do: @invitee_fallback

  # NEVER THE ADDRESS (Sep 2026). An invitee with no name used to be named
  # from the email's local part ("jordan.lee@x" -> "Jordan Lee"), and
  # that name is what the guest list, the name chips, the chat and the page
  # show every other guest — half of an address the host typed in private,
  # handed out as a name. The same leak `User.display_handle/1` closed for
  # accounts. The name the host typed, trimmed, else a neutral "Guest"; the
  # invitee names themselves when they open the link.
  defp invitee_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> @invitee_fallback
      n -> n
    end
  end

  defp invitee_name(_), do: @invitee_fallback
end
