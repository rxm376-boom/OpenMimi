defmodule Autogenesis.Unopened do
  @moduledoc """
  UX-AUDIT-2 H3 — THE PEOPLE WHO WERE INVITED AND NEVER OPENED IT.

  A restaurant imports 150 customers; a week later 20 have answered and 130
  have not opened the email. The roster the desk counts is members plus
  JOINED guests (`Rsvps.roster_keys/1`), and an invitee who never opened the
  link is neither – so the desk said "Nobody's been invited yet" (an urgent
  row, to a host who had just invited 150 people), "Nudge them" reached
  nobody, and the automatic chase stood down with nobody to chase. For a host
  whose guest list is a customer list, unopened invitations are most of it.

  They are deliberately NOT added to the roster. `roster_keys/1` is also the
  retro attendance record and the source of the guest-visible "hasn't
  answered" names, and a name nobody has claimed must not appear on anybody's
  device. This is a separate fact, with two halves:

    * email invitees – the `pending:` participant rows `invite_by_email/3`
      pre-provisions, still unclaimed and still mailable;
    * account holders invited in the app who have not answered the invitation
      (a pending `Invite` row).

  Who reads it: the desk's count and its Resend row, the phase that decides
  whether anybody has been invited at all, and the chase (`Rsvps.chase_keys/1`),
  which reaches the email half through the participant path.
  """

  import Ecto.Query

  require Logger

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Sandbox.{Invite, Participant}

  # A resend is the same invitation again, so it is held to once in this many
  # hours per event: a second copy a day later is a reminder, a copy an hour
  # later is spam, and the sending domain pays for spam.
  @resend_gap_hours 48
  @store_key "invites_resent"

  @doc """
  Unclaimed email invitees who can still be mailed (the participant rows).

  UX-AUDIT-4 M2: NOT an address that bounced. "Hasn't opened it" and "never
  got it" want opposite things done – a second copy for one, a corrected
  address for the other – and mailing a hard bounce again is what gets the
  sending domain marked as spam. Those rows are People's and the desk's
  "invitations bounced" instead, and this is what the Resend, the count and
  the chase all read, so leaving them out here leaves them out of all three.
  """
  def email_invitees(build_id) when is_integer(build_id) do
    pending = "pending:%"

    from(p in Participant,
      where:
        p.build_id == ^build_id and is_nil(p.absorbed_at) and like(p.token, ^pending) and
          not is_nil(p.email) and p.email != "" and p.email_opt_out == false and
          is_nil(p.email_failed_at)
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  def email_invitees(_), do: []

  @doc "Account holders invited in the app who have not answered the invitation."
  def app_invites(build_id) when is_integer(build_id) do
    from(i in Invite, where: i.build_id == ^build_id and i.status == "pending")
    |> Repo.all()
  rescue
    _ -> []
  end

  def app_invites(_), do: []

  @doc """
  How many, both halves. The participant half counts over
  `Participants.list/1` – the same read the desk's roster already makes
  (and an open `ReadScope` serves once) – so the desk pays one count query
  for the invitations, not a second read of the guest table.
  """
  def count(build_id) when is_integer(build_id) do
    # UX-AUDIT-4 M2: a bounced invitation is not an unopened one – it is the
    # desk's "N invitations bounced" row, counted there and nowhere else.
    # NOTE (audit review, Sep 19 2026): this counts people the RESEND cannot
    # reach – phone-only invitees and opted-out addresses – so "6 haven't
    # opened the invite · Resend" can answer "Everybody invited has opened
    # it." Counting only mailable rows breaks the opposite promise, pinned in
    # `ux_audit_2_test`: a texted contact IS an unopened invitation. The fix
    # belongs in what Resend SAYS about the ones it cannot mail – see
    # AUDIT-REVIEW.md, round 2.
    unclaimed =
      build_id
      |> Autogenesis.Participants.list()
      |> Enum.count(&(is_binary(&1.token) and String.starts_with?(&1.token, "pending:") and is_nil(&1.email_failed_at)))

    apps = from(i in Invite, where: i.build_id == ^build_id and i.status == "pending", select: count(i.id)) |> Repo.one()

    unclaimed + (apps || 0)
  rescue
    _ -> 0
  end

  def count(_), do: 0

  @doc "When the last resend went out for this event, or nil."
  def last_resent_at(build_id) do
    with %{"at" => at} <- Sandbox.Store.get_raw(build_id, @store_key, nil),
         {:ok, dt, _} <- DateTime.from_iso8601(at) do
      dt
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc "May the host resend now? `{:ok, :now}` or `{:wait, hours_left}`."
  def resend_allowed(build_id, now \\ DateTime.utc_now()) do
    case last_resent_at(build_id) do
      %DateTime{} = at ->
        hours = DateTime.diff(now, at, :second) / 3600

        if hours >= @resend_gap_hours,
          do: {:ok, :now},
          else: {:wait, max(ceil(@resend_gap_hours - hours), 1)}

      _ ->
        {:ok, :now}
    end
  end

  @doc """
  THE HOST'S RESEND: the same invitation, in the host's same words, to every
  invitee who has not opened it. Emails go through the invitation queue at the
  sending domain's steady rate (a list of 130 is not 130 mails in one second)
  and under the host's daily ceiling; account holders get their invitation
  pushed again (email when they have no app). Returns `{:ok, n}` with how many
  it is going to, or `{:error, message}`.
  """
  def resend(%Sandbox.Build{} = build, user_id) when is_integer(user_id) do
    emails = email_invitees(build.id)
    apps = app_invites(build.id)

    cond do
      not Autogenesis.Invites.may_invite?(build, user_id) ->
        {:error, "Only the host can resend invitations."}

      # UX-AUDIT-4 M2: what is left may be only addresses that bounced, and
      # "everybody has opened it" would be a false thing to tell the host.
      emails == [] and apps == [] ->
        case Autogenesis.Participants.bounced_count(build.id) do
          0 -> {:error, "Everybody invited has opened it."}
          1 -> {:error, "The one left bounced – fix the address in People and it goes again."}
          n -> {:error, "The #{n} left bounced – fix the addresses in People and they go again."}
        end

      match?({:wait, _}, resend_allowed(build.id)) ->
        {:wait, h} = resend_allowed(build.id)
        {:error, "Sent again recently – you can resend in #{h} #{if h == 1, do: "hour", else: "hours"}."}

      true ->
        Sandbox.Store.put_quiet(build.id, @store_key, %{"at" => DateTime.to_iso8601(DateTime.utc_now())})

        if emails != [] do
          contacts = Enum.map(emails, &%{email: &1.email, name: &1.name})
          Autogenesis.Workers.InviteQueue.schedule(build.id, user_id, contacts, "resend:#{System.os_time(:second)}", 1)
        end

        Enum.each(apps, &Autogenesis.Invites.remind_invitee/1)

        n = length(emails) + length(apps)

        Autogenesis.Funnel.track("invites_resent", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"email" => length(emails), "app" => length(apps)}
        })

        {:ok, n}
    end
  rescue
    e ->
      Logger.warning("Unopened.resend failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "Couldn't resend – try again."}
  end

  def resend(_, _), do: {:error, "Sign in to resend invitations."}
end
