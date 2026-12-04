defmodule Autogenesis.BounceFix do
  @moduledoc """
  UX-AUDIT-4 M2 — A MISTYPED ADDRESS, FIXED WHERE SOMEBODY WILL SEE IT.

  The bounce webhook marks every guest record holding an address that bounced
  (`Reach.note_bounce/2` → `Participants.note_bounce/2`). From there the fix
  is ten seconds, as long as somebody knows:

    * THE HOST, for anyone on their list – an invitation to "ana@gmial.com"
      nobody could open, or a guest's own RSVP address. The desk says "2
      invitations bounced" (`EventBrief`), the tap opens People, and each
      bounced row has a field: the corrected address re-sends what never
      arrived (the invitation, or the guest's confirmation) and clears the
      bounce.
    * THE GUEST, when it was their own RSVP address: their event says "We
      couldn't reach ana@gmial.com – fix it?" the next time they open it
      (`notice/2`, the Words entry `contact.bounced`), and their fix does the
      same.

  Meanwhile nothing is mailed to the bounced address again: the unopened
  count, Resend, the chase and every notice skip it
  (`Unopened.email_invitees/1`, `Participants.with_contact/2`).
  """

  alias Autogenesis.{GuestConfirm, Invites, Participants, Rsvps, Words}
  alias Autogenesis.Sandbox.Participant

  @doc """
  A host corrects the address on one guest record. `{:ok, participant, sent}`
  (`sent`: "invite" | "confirmation" | "none") or `{:error, code, words}`.
  """
  def by_host(build, user_id, %Participant{} = p, email) do
    stage = stage(p)

    case Participants.change_email(p, to_string(email || "")) do
      {:ok, fixed} ->
        sent = send_again(build, user_id, fixed)
        track(build, user_id, "host", stage, sent)
        {:ok, fixed, sent}

      {:error, reason} ->
        {:error, to_string(reason), words(reason)}
    end
  end

  @doc """
  The guest corrects their own address, from the notice on their event. Only
  while it IS bounced – otherwise this is not the door (their details are
  theirs to change the ordinary way). Same return as `by_host/4`.
  """
  def by_guest(build, %Participant{} = p, email) do
    if Participant.bounced?(p) do
      case Participants.change_email(p, to_string(email || ""), "self") do
        {:ok, fixed} ->
          sent = send_again(build, nil, fixed)
          track(build, nil, "guest", stage(p), sent)
          {:ok, fixed, sent}

        {:error, reason} ->
          {:error, to_string(reason), words(reason)}
      end
    else
      {:error, "not_bounced", "Your email is fine – nothing to fix."}
    end
  end

  def by_guest(_build, _p, _email), do: {:error, "not_found", "Answer first, then you can fix your email."}

  @doc """
  What a guest's own event says when the address THEY gave bounced, or nil:
  `%{"email" => …, "line" => "We couldn't reach … – fix it?"}`. The line is
  the host's words for this event (`Words`, `contact.bounced`). The address
  is shown whole: it is the guest's own, on their own device.
  """
  def notice(build, guest_id) when is_binary(guest_id) do
    case Participants.get(build.id, guest_id) do
      %Participant{} = p ->
        if Participant.bounced?(p) do
          Autogenesis.Funnel.track("bounce_notice_shown", %{build_id: build.id, props: %{"stage" => stage(p)}})
          %{"email" => p.email, "line" => Words.text(build, "contact.bounced", %{"email" => p.email})}
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def notice(_build, _guest_id), do: nil

  @doc "The host-facing refusal for a corrected address that cannot be saved."
  def words(:invalid), do: "That doesn't look like an email address."
  def words(:same), do: "That's the address that bounced – check the spelling."
  def words(:taken), do: "That address is already on the list."
  def words(:removed), do: "That address can't be invited to this event."
  def words(_), do: "Couldn't save that – try again."

  # What never arrived, again, to the corrected address. An invitation nobody
  # opened – or one to somebody the host added by name – goes out as the
  # invitation; a guest who answered gets their confirmation (or, with no
  # answer standing, their link back in).
  defp send_again(build, user_id, %Participant{token: token} = p) when is_integer(user_id) and is_binary(token) do
    if String.starts_with?(token, "pending:") or Participant.named?(token) do
      sent =
        case Invites.send(build.id, user_id, p.email, name: p.name) do
          {:ok, _} -> "invite"
          _ -> "none"
        end

      # The corrected address may be somebody's account: then this row IS
      # that account (`Participants.merge_into_account/1`), never a second
      # copy of the same person on the list.
      Participants.merge_into_account(p)
      sent
    else
      confirm(build, p)
    end
  rescue
    _ -> "none"
  end

  defp send_again(build, _user_id, %Participant{} = p), do: confirm(build, p)

  defp confirm(build, %Participant{token: token}) do
    kind =
      case Rsvps.get(build.id, token) do
        %{status: status, approval: approval} -> GuestConfirm.kind_for(status, approval)
        _ -> nil
      end

    GuestConfirm.send(build, token, kind || "link")
    "confirmation"
  rescue
    _ -> "none"
  end

  defp stage(%Participant{token: "pending:" <> _}), do: "invited"
  defp stage(%Participant{token: "named:" <> _}), do: "named"
  defp stage(_), do: "joined"

  defp track(build, user_id, by, stage, sent) do
    Autogenesis.Funnel.track("bounce_fixed", %{
      user_id: user_id,
      build_id: build.id,
      props: %{"by" => by, "stage" => stage, "sent" => sent}
    })
  end
end
