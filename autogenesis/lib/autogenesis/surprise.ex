defmodule Autogenesis.Surprise do
  @moduledoc """
  WALKS-37-40-PLAN §5 — "IT'S A SURPRISE FOR…"

  Elena's sixtieth (WALK-LOG Journey 37) was a surprise, and nothing on the
  platform knew. Nothing warned a guest against forwarding her the link,
  nothing stopped her address being invited or imported, and Mimi's emails
  could have given it away.

  A platform fact, set by a host in Make it yours → Who: the name of the
  person it is a surprise for and, optionally, their email. Stored in a
  `Sandbox.Store` row (no migration), written at once like Who can get in –
  it is a guard, not something guests see change on Save. With it set:

    * the event shows guests a quiet line: "Shh – it's a surprise. Don't
      share this link with Elena." (the serializer's `surprise`);
    * that address is KEPT OFF the event at every door: an invitation, an
      import or a +1 naming it is refused (`EventBans.banned?/2` reads this,
      so every door that checks a ban checks this too, and the invite says
      why at the tap: "That's Elena's address – the surprise is for Elena.");
    * signing in, or naming yourself, with that address meets a closed door
      that says only "This event is private." – never the event, never the
      word surprise;
    * Mimi never emails that address (`EmailConsent.mailable?/2`, and the
      fan-out's own filter), whatever kind of message it is.

  Off by default, so no other event changes. The doctrine says a page cannot
  hide data from one person; this fact does not need to, because it keeps
  the person off the event instead. The Birthday Party's own surprise note
  stays the host's words.

  The name is the host's words for the person and is shown to the event's
  guests; the email is never sent to anyone but the hosts.
  """

  alias Autogenesis.Sandbox
  alias Autogenesis.Sandbox.EventBan

  @key "surprise"
  @name_max 40

  @doc "The surprise on this event, `%{\"name\", \"email\"}`, or nil."
  def get(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @key, nil) do
      %{"name" => name} = row when is_binary(name) and name != "" -> Map.take(row, ["name", "email"])
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def get(%{id: id}), do: get(id)
  def get(_), do: nil

  @doc "Who it is a surprise for, by name, or nil."
  def name(build), do: build |> get() |> then(&(&1 && &1["name"]))

  @doc """
  Set it: a name (required) and an email (optional). `{:ok, row}` or
  `{:error, message}`. A host's own address is refused – the person a
  surprise is for cannot be running it.
  """
  def put(%{id: id} = build, name, email) when is_integer(id) do
    name = name |> to_string() |> String.trim() |> String.slice(0, @name_max)
    email = EventBan.normalize_email(email)

    cond do
      name == "" ->
        {:error, "Say who it's a surprise for."}

      is_binary(email) and not String.match?(email, ~r/^[^@\s]+@[^@\s]+\.[^@\s]+$/) ->
        {:error, "That email doesn't look right."}

      is_binary(email) and host_address?(build, email) ->
        {:error, "That's a host's address – the person it's a surprise for can't be running it."}

      true ->
        row = %{"name" => name, "email" => email, "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}
        Sandbox.Store.put(id, @key, row)
        {:ok, Map.take(row, ["name", "email"])}
    end
  end

  @doc "Take it off."
  def clear(%{id: id}) when is_integer(id), do: Sandbox.Store.delete(id, @key)
  def clear(id) when is_integer(id), do: Sandbox.Store.delete(id, @key)

  @doc "Is this address the one the event is a surprise for?"
  def address?(build_id, email) do
    case {get(build_id), EventBan.normalize_email(email)} do
      {%{"email" => kept}, given} when is_binary(kept) and is_binary(given) -> kept == given
      _ -> false
    end
  end

  @doc """
  Is this subject the person the event is a surprise for? The same subjects
  `EventBans.banned?/2` takes: an account id (any address it has proven), a
  guest token (the address on its record), `{:guest, token, email}` or
  `{:email, email}`. Only ever true when the surprise has an email – a name
  alone is never matched to a person.
  """
  def kept_off?(build_id, subject) when is_integer(build_id) do
    case get(build_id) do
      # A host is never kept off their own event, whatever address they hold.
      %{"email" => kept} when is_binary(kept) and kept != "" -> matches?(build_id, kept, subject) and not host?(build_id, subject)
      _ -> false
    end
  rescue
    _ -> false
  end

  def kept_off?(_, _), do: false

  defp matches?(_build_id, kept, user_id) when is_integer(user_id) do
    case Autogenesis.Accounts.user_by_any_email(kept) do
      %{id: ^user_id} -> true
      _ -> false
    end
  end

  defp matches?(build_id, kept, token) when is_binary(token) do
    case Autogenesis.Participants.get(build_id, token) do
      %{email: e} -> EventBan.normalize_email(e) == kept
      _ -> false
    end
  end

  defp matches?(build_id, kept, {:guest, token, email}),
    do: EventBan.normalize_email(email) == kept or (is_binary(token) and token != "" and matches?(build_id, kept, token))

  defp matches?(_build_id, kept, {:email, email}), do: EventBan.normalize_email(email) == kept
  defp matches?(_, _, _), do: false

  defp host?(build_id, user_id) when is_integer(user_id),
    do: to_string(user_id) in Autogenesis.Rsvps.host_keys(build_id)

  defp host?(_build_id, _subject), do: false

  defp host_address?(build, email) do
    build
    |> Autogenesis.Rsvps.host_keys()
    |> Enum.any?(fn key ->
      case Integer.parse(key) do
        {uid, ""} -> match?(%{id: ^uid}, Autogenesis.Accounts.user_by_any_email(email))
        _ -> false
      end
    end)
  rescue
    _ -> false
  end

  @doc """
  Is the address already ON the event – a guest record or an account on the
  guest list? Said to the host when they set it, so they can take that person
  off; nothing is removed for them.
  """
  def already_on?(%{id: id}, email) when is_integer(id) and is_binary(email) do
    e = EventBan.normalize_email(email)

    Enum.any?(Autogenesis.Participants.list(id), &(EventBan.normalize_email(&1.email) == e)) or
      case Autogenesis.Accounts.user_by_any_email(e) do
        %{id: uid} -> to_string(uid) in Autogenesis.Rsvps.roster_keys(id)
        _ -> false
      end
  rescue
    _ -> false
  end

  def already_on?(_, _), do: false

  @doc "The words at the tap, when an invitation names that address."
  def invite_refusal(build) do
    case name(build) do
      n when is_binary(n) -> "That's #{n}'s address – the surprise is for #{n}."
      _ -> "That address belongs to the person the surprise is for."
    end
  end

  @doc "The closed door the person it is for meets – never the word surprise."
  def door_line, do: "This event is private."
end
