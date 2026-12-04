defmodule Autogenesis.AddByName do
  @moduledoc """
  UX-AUDIT-4 M4 — A PHONED-IN OR WALK-UP "YES" GOES ON THE LIST.

  A restaurant takes "Jones, party of four, for the wine dinner" by phone; a
  parent says yes at pickup. The list is what capacity, the waitlist, the
  desk's headcount, the download for the kitchen and the door list all read,
  and until this nothing could go on it without an email address or a number
  – so the event said "6 spots left" when there were 2, and the host kept a
  second list on paper.

  "Add someone by name": a name, a party size, an answer (Going unless the
  host says otherwise) and, only if the host has one, an email or a number.
  It makes a guest record with no device behind it (`Participants.add_named/3`)
  and writes the host's answer through the ONE RSVP write path
  (`BuildChannel.write_rsvp/6`, as a host), so the capacity, the headcount, the
  mirror and the broadcasts are exactly an ordinary answer's. It RECEIVES
  NOTHING: every message Mimi sends a guest needs an address, a number or a
  device. Add a contact – then or later – and the ordinary invitation goes
  out (an email), or the host gets the text to send from their own device (a
  number), and from there they are an ordinary invitee whose link claims the
  row and the answer with it.

  TWO DOORS, ONE WRITE (owner rule): People's form and Ask Mimi's card ("add
  the Jones party of 4 to the wine dinner" → `[[add_guest: …]]`) are read by
  `check/2` and written by `add/5`, and the card's tap is the same channel
  event as the form's.
  """

  alias Autogenesis.{Invites, Participants, Repo, Rsvps}
  alias Autogenesis.Sandbox.{Participant, Rsvp}

  @answer_words %{"going" => "Going", "maybe" => "Maybe", "no" => "Can't make it"}

  @doc "The words for an answer, as People shows it."
  def answer_word(a), do: Map.get(@answer_words, a, "Going")

  @doc """
  Read what either door sent: `name`, `party` (heads, the guest included –
  "a party of 4"), `answer` and `contact`. `{:ok, %{name, party, answer,
  contact}}` or `{:error, code, words}` – words the host reads as they are.
  """
  def check(build, params) when is_map(params) do
    name = params |> get("name") |> to_string() |> String.trim() |> String.slice(0, 80)
    party = party(get(params, "party"))
    answer = answer(get(params, "answer"))
    contact = Participants.contact(to_string(get(params, "contact") || ""))
    cap = plus_cap(build)

    cond do
      name == "" ->
        {:error, "invalid", "Add their name."}

      is_nil(party) ->
        {:error, "party", "A party is 1 to #{Rsvp.plus_ones_hard_cap() + 1} people."}

      is_nil(answer) ->
        {:error, "invalid", "Answer Going, Maybe or Can't make it."}

      contact == :invalid ->
        {:error, "contact", "That doesn't look like an email address or a number."}

      party - 1 > cap ->
        {:error, "party", party_words(cap)}

      answer == "going" and Rsvps.full?(build, Rsvps.counts(build.id), party, 0) ->
        {:error, "full", full_words(build, party)}

      true ->
        {:ok, %{name: name, party: party, answer: answer, contact: contact}}
    end
  end

  def check(_build, _params), do: {:error, "invalid", "Add their name."}

  @doc """
  Put them on the list: the guest record, then the host's answer through the
  one write path, then – only with a contact – their invitation.
  `{:ok, participant, sent}` where `sent` is `%{"kind" => "invite" | "text" |
  "none", "text" => …}`, or `{:error, code, words}`. A refused answer takes
  the record back off, so a failure leaves nothing half-added.
  """
  def add(ctx, build, user_id, %{name: name, party: party, answer: answer, contact: contact}, door) do
    case Participants.add_named(build.id, name, contact) do
      {:ok, p} ->
        params = %{"status" => answer, "plus_ones" => party - 1}

        case AutogenesisWeb.BuildChannel.write_rsvp(ctx, build, p.token, params, to_string(user_id), true) do
          {:ok, _} ->
            sent = invite(build, user_id, p, contact)
            merged = merged?(p)

            Autogenesis.Funnel.track("guest_added_by_name", %{
              user_id: user_id,
              build_id: build.id,
              props: %{
                "door" => door,
                "answer" => answer,
                "party" => party,
                "contact" => contact_kind(contact),
                "merged" => merged
              }
            })

            {:ok, p, sent}

          {:error, e} ->
            Repo.delete(p)
            {:error, to_string(e[:code] || "failed"), e[:message] || "Couldn't add them – try again."}
        end

      {:error, :taken} ->
        {:error, "taken", "That address is already on the list."}

      {:error, :removed} ->
        {:error, "removed", "That address can't be invited to this event."}

      _ ->
        {:error, "failed", "Couldn't add them – try again."}
    end
  end

  @doc """
  A contact for somebody the host put on the list by name. They become an
  ordinary invitee: the invitation goes out now. `{:ok, participant, sent}` or
  `{:error, code, words}`.
  """
  def add_contact(build, user_id, %Participant{} = p, raw) do
    case {Participant.named?(p), Participants.contact(to_string(raw || ""))} do
      {false, _} ->
        {:error, "not_found", "That person gave their own details – they can change them on the event."}

      {_, nil} ->
        {:error, "contact", "Add an email address or a number."}

      {_, :invalid} ->
        {:error, "contact", "That doesn't look like an email address or a number."}

      {true, contact} ->
        case Participants.add_contact(p, contact) do
          {:ok, updated} ->
            sent = invite(build, user_id, updated, contact)
            merged = merged?(updated)

            Autogenesis.Funnel.track("guest_contact_added", %{
              user_id: user_id,
              build_id: build.id,
              props: %{"kind" => contact_kind(contact), "sent" => sent["kind"], "merged" => merged}
            })

            {:ok, updated, sent}

          {:error, :taken} ->
            {:error, "taken", "That address is already on the list."}

          {:error, :removed} ->
            {:error, "removed", "That address can't be invited to this event."}

          _ ->
            {:error, "failed", "Couldn't save that – try again."}
        end
    end
  end

  @doc """
  The Ask Mimi card's words for a checked add – what the tap will do, before
  it does it. Every line is product copy: en dashes, "device".
  """
  def confirm(%{name: name, party: party, answer: answer, contact: contact}) do
    who = if party == 1, do: "1 person", else: "#{party} people"

    reach =
      case contact do
        {:email, e} -> "Their invitation goes to #{e}."
        {:phone, _} -> "You get a text to send them from your device, with their own link."
        _ -> "They get nothing from Mimi – you already have their answer."
      end

    %{
      "title" => "Add #{name} to the list?",
      "body" => "#{who}, #{String.downcase(answer_word(answer))}. #{reach}",
      "ok" => "Add to the list",
      "lines" => [
        %{"key" => "answer", "label" => name, "from" => "Not on the list", "to" => party_answer(answer, party)}
      ]
    }
  end

  defp party_answer("going", party) when party > 1, do: "Going · party of #{party}"
  defp party_answer(answer, _party), do: answer_word(answer)

  # ── the invitation, when there is somebody to send it to ─────────────────

  defp invite(build, user_id, %Participant{} = p, {:email, e}) do
    case Invites.send(build.id, user_id, e, name: p.name) do
      {:ok, _} -> %{"kind" => "invite"}
      _ -> %{"kind" => "none"}
    end
  rescue
    _ -> %{"kind" => "none"}
  end

  defp invite(build, user_id, %Participant{} = p, {:phone, ph}) do
    case Invites.invite_by_text(build, user_id, [%{name: p.name, phone: ph}]) do
      {:ok, [text | _]} -> %{"kind" => "text", "text" => text}
      _ -> %{"kind" => "none"}
    end
  rescue
    _ -> %{"kind" => "none"}
  end

  defp invite(_build, _user_id, _p, _contact), do: %{"kind" => "none"}

  # ONE PERSON, ONE RECORD (owner, Sep 19 2026): an email that is already an
  # account's folds this row into that account – the host's answer and all –
  # AFTER the invitation, so the account hears it the way an account does.
  defp merged?(%Participant{} = p), do: match?({:merged, _}, Participants.merge_into_account(p))

  # ── reading ───────────────────────────────────────────────────────────────

  defp get(params, key), do: Map.get(params, key) || Map.get(params, String.to_atom(key))

  # Heads, the guest included. Nothing said is one person.
  defp party(nil), do: 1
  defp party(""), do: 1
  defp party(n) when is_integer(n), do: if(n >= 1 and n <= Rsvp.plus_ones_hard_cap() + 1, do: n)

  defp party(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> party(n)
      :error -> nil
    end
  end

  defp party(_), do: nil

  # The marker is written by a model, so it may say "yes" or "can't".
  defp answer(nil), do: "going"

  defp answer(a) when is_binary(a) do
    case a |> String.trim() |> String.downcase() do
      x when x in ["", "going", "yes", "coming", "in"] -> "going"
      "maybe" -> "maybe"
      x when x in ["no", "not", "not going", "can't", "cant", "can't make it", "declined"] -> "no"
      _ -> nil
    end
  end

  defp answer(_), do: nil

  # The same ceiling `write_rsvp/6` applies – the host's own plus-ones limit
  # under the platform's – checked here so the host is told rather than the
  # party quietly shrinking to fit.
  defp plus_cap(build) do
    case Map.get(build, :plus_ones_max) do
      n when is_integer(n) and n >= 0 -> min(n, Rsvp.plus_ones_hard_cap())
      _ -> Rsvp.plus_ones_hard_cap()
    end
  end

  defp party_words(0),
    do: "This event doesn't take plus-ones – change that in the event's details, or add each person by name."

  defp party_words(cap),
    do: "This event takes up to #{cap} extra per person – change Plus-ones in the event's details, or add the rest by name."

  defp full_words(build, party) do
    left = max((Map.get(build, :capacity) || 0) - Map.get(Rsvps.counts(build.id), :headcount, 0), 0)

    case left do
      0 -> "It's full – raise the limit in the event's details, or add them as Maybe."
      1 -> "Only 1 spot left for a party of #{party} – raise the limit in the event's details, or add them as Maybe."
      n -> "Only #{n} spots left for a party of #{party} – raise the limit in the event's details, or add them as Maybe."
    end
  end

  defp contact_kind({:email, _}), do: "email"
  defp contact_kind({:phone, _}), do: "phone"
  defp contact_kind(_), do: "none"
end
