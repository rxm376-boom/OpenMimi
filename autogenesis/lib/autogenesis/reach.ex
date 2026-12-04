defmodule Autogenesis.Reach do
  @moduledoc """
  CAN WE REACH THIS PERSON, AND DID THEY SEE IT.

  The manager can chase somebody for a week down a channel that has been dead
  the whole time, and until now neither it nor the host had any way of
  knowing. Every count it acts on — who has not answered, who still owes an
  ask — silently mixes "they are ignoring you" with "they never heard you",
  and those want opposite things done about them.

  WHAT IS ACTUALLY KNOWABLE, which is less than it looks and was checked
  before any of this was built:

    * PUSH — knowable, by construction. `Push.send_to_token/3` prunes a token
      on FCM's 404 (unregistered), so a person with no live token cannot be
      reached by push, whether the token died or was never registered. Both
      mean the same thing to a message.
    * EMAIL — knowable on a hard failure at send time, recorded on the user.
      A bounce WEBHOOK would be better data and is a separate pass; this is
      the half that needs no configuration and no third party.
    * IN-APP READ — knowable exactly, and it is our own data. Whatever channel
      somebody arrives from, they land in the app and clear it, which makes it
      the one signal that covers every channel at once.

  AND WHAT IS NOT: whether a push was delivered to the device (APNs offers
  aggregated console stats, no per-recipient data and no API; FCM's delivery
  data is Android-only), and whether an email was opened (Apple Mail
  pre-fetches images, so a majority of consumer opens are fabricated). Neither
  is worth building on, and this module deliberately offers neither.

  THE ASYMMETRY THAT GOVERNS EVERY USE OF `seen`: read is trustworthy enough
  to STOP on, never trustworthy enough to CONCLUDE from. Somebody can absorb a
  push on the lock screen and never open the app, and somebody can open the app
  for an unrelated reason and clear the state without registering a word. So a
  read is a reason to stand down (worst case: somebody is left alone), and an
  unread is a reason to ADD a channel or tell the host — never a reason to say
  that a person does not know.
  """

  import Ecto.Query

  alias Autogenesis.Accounts.User
  alias Autogenesis.Notifications.Delivery
  alias Autogenesis.Repo

  @doc """
  Can a push reach this person: is there a live device token. Nothing else is
  required — an unregistered token is pruned at send time, so the absence of
  one is the whole fact.
  """
  def push?(user_id) when is_integer(user_id) do
    Repo.exists?(from(t in "device_tokens", where: t.user_id == ^user_id))
  rescue
    _ -> false
  end

  def push?(_), do: false

  @doc """
  Can an email reach this person: an address that has not hard-failed.
  Accepts a %User{} (free) or an id (one read).
  """
  def email?(%User{} = user) do
    is_binary(user.email) and user.email != "" and is_nil(user.email_failed_at)
  end

  def email?(user_id) when is_integer(user_id) do
    case Repo.get(User, user_id) do
      %User{} = u -> email?(u)
      _ -> false
    end
  rescue
    _ -> false
  end

  def email?(_), do: false

  @doc """
  Every channel, as a map. `in_app` is always true and is deliberately not
  part of `reachable?/1`: a message nobody is pushed or mailed about is one
  they find only if they happen to open the app, which is not being reached.
  """
  def channels(user_or_id) do
    id = id_of(user_or_id)

    %{
      push: push?(id),
      email: email?(user_or_id),
      in_app: true
    }
  end

  @doc "Is there any way to reach this person that does not require them to come looking."
  def reachable?(user_or_id) do
    c = channels(user_or_id)
    c.push or c.email
  end

  @doc """
  Record that this address hard-failed. Platform-write only, and best-effort:
  a failure to write down a failure must never take a delivery down with it.
  """
  def note_email_failure(user_id, reason) when is_integer(user_id) do
    at = DateTime.utc_now() |> DateTime.truncate(:second)
    text = reason |> to_string() |> String.slice(0, 200)

    case Repo.get(User, user_id) do
      %User{} = u ->
        u
        |> Ecto.Changeset.change(email_failed_at: at, email_failed_reason: text)
        |> Repo.update()

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def note_email_failure(_, _), do: :ok

  @doc """
  An address bounced. Resolves it to whoever owns it and records the failure.

  ADDRESS-FIRST, and that is the point: a bounce is a fact about the ADDRESS,
  and `Accounts.user_by_any_email/1` looks across `users.email` AND every
  verified address in `user_emails` (IDENTITY-PLAN §1), so a bounce on
  somebody's second address still marks the person it belongs to.

  Takes one address or a list, because a provider reports the recipients of
  one message together.

  AND THE GUEST RECORDS (UX-AUDIT-4 M2). The platform mails participants who
  have no account – invitations, confirmations, the chase – and until now an
  address nobody owned was simply dropped here, so a mistyped invitation
  looked like somebody ignoring the host for ever. Every guest record holding
  the address is marked too (`Participants.note_bounce/2`), on every event it
  is on; the account path is unchanged. Each newly marked record is counted
  once in `guest_email_bounced` (stage: invited – never opened it | joined –
  their own RSVP address | named – a contact the host added).
  """
  def note_bounce(address_or_addresses, reason \\ "the address bounced")

  def note_bounce(addresses, reason) when is_list(addresses) do
    addresses
    |> Enum.filter(&is_binary/1)
    |> Enum.each(&note_bounce(&1, reason))

    :ok
  end

  def note_bounce(address, reason) when is_binary(address) and address != "" do
    note_guest_bounce(address, reason)

    case Autogenesis.Accounts.user_by_any_email(address) do
      %User{id: id} -> note_email_failure(id, reason)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def note_bounce(_address, _reason), do: :ok

  # Its own head, so a failure here can never cost the account path its
  # write (and the other way round).
  defp note_guest_bounce(address, reason) do
    address
    |> Autogenesis.Participants.note_bounce(reason)
    |> Enum.each(fn p ->
      Autogenesis.Funnel.track("guest_email_bounced", %{
        build_id: p.build_id,
        props: %{"stage" => guest_stage(p)}
      })
    end)
  rescue
    _ -> :ok
  end

  defp guest_stage(%{token: "pending:" <> _}), do: "invited"
  defp guest_stage(%{token: "named:" <> _}), do: "named"
  defp guest_stage(_), do: "joined"

  @doc """
  Of these people, who cannot be reached AT ALL — no live push token and no
  working address. TWO grouped queries rather than two per person: this runs
  on a desk render, and `channels/1` per head is how an N+1 gets shipped.
  """
  def unreachable_of(user_ids) when is_list(user_ids) do
    ids = Enum.filter(user_ids, &is_integer/1)

    pushable =
      from(t in "device_tokens", where: t.user_id in ^ids, select: t.user_id, distinct: true)
      |> Repo.all()
      |> MapSet.new()

    mailable =
      from(u in User,
        where: u.id in ^ids and is_nil(u.email_failed_at) and not is_nil(u.email) and u.email != "",
        select: u.id
      )
      |> Repo.all()
      |> MapSet.new()

    Enum.reject(ids, fn id -> MapSet.member?(pushable, id) or MapSet.member?(mailable, id) end)
  rescue
    _ -> []
  end

  def unreachable_of(_), do: []

  # ── did they see it ────────────────────────────────────────────────────────

  @doc """
  Has this person read anything about this event since `since`? Reads the
  delivery rows the platform already writes, whose `read_at` flips when the
  alert is read in the app.

  Remember the asymmetry in the moduledoc: a true here is a reason to stand
  down, a false is never proof that somebody does not know.
  """
  def seen_since?(build_id, user_id, %DateTime{} = since)
      when is_integer(build_id) and is_integer(user_id) do
    Repo.exists?(
      from(d in Delivery,
        where:
          d.build_id == ^build_id and d.user_id == ^user_id and
            not is_nil(d.read_at) and d.read_at >= ^since
      )
    )
  rescue
    _ -> false
  end

  def seen_since?(_, _, _), do: false

  @doc """
  Of these people, who has NOT read anything about this event since `since`.
  One grouped query rather than one per person — this runs on a desk render.
  """
  def unseen_since(build_id, user_ids, since)

  def unseen_since(build_id, user_ids, %DateTime{} = since)
      when is_integer(build_id) and is_list(user_ids) do
    ids = Enum.filter(user_ids, &is_integer/1)

    seen =
      from(d in Delivery,
        where:
          d.build_id == ^build_id and d.user_id in ^ids and
            not is_nil(d.read_at) and d.read_at >= ^since,
        select: d.user_id,
        distinct: true
      )
      |> Repo.all()
      |> MapSet.new()

    Enum.reject(ids, &MapSet.member?(seen, &1))
  rescue
    _ -> []
  end

  def unseen_since(_, _, _), do: []

  defp id_of(%User{id: id}), do: id
  defp id_of(id) when is_integer(id), do: id
  defp id_of(_), do: nil
end
