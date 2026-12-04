defmodule Autogenesis.DoorCodes do
  @moduledoc """
  THE DOMAIN DOOR, FOR SOMEBODY WITH NO ACCOUNT (TEAMS-PLAN §1).

  A student opens the link to "anyone at lincoln.edu" in a browser. They give
  their name and their school address; a 6-digit code goes to that inbox; the
  code coming back is the proof – the only proof a typed address can carry –
  and they are a guest of the event (a participant with source `"domain"`),
  with an invitation code of their own the app joins with, exactly as an
  invited guest's link does.

  ## What it is careful about

    * The address and the event's share token are both required: nobody
      without the event's address can make it send mail, and nobody can make
      it mail an address outside the event's domain.
    * The code is kept HASHED in the event's own store, for 30 minutes and five
      tries; a new send replaces it. Callers throttle per address, per event
      and per network.
    * An address that already belongs to an account is sent to sign in – the
      account is the identity, and `Participants.claim_for_user/3` refuses to
      hand a stranger's account an invitation anyway.
    * Somebody already on the list by that address gets THEIR place back
      (`Participants.start_reclaim/2`), never a second row: a guest who named
      themselves while the link was open becomes proven, an invited guest
      stays invited.
  """

  require Logger

  alias Autogenesis.{DomainDoor, Participants, Repo, Sandbox}
  alias Autogenesis.Sandbox.Participant

  @ttl_seconds 30 * 60
  @max_tries 5

  @doc """
  Mail a code to `email` for the domain door of `build`. `{:ok, masked_email}`
  or `{:error, reason}` – `:not_door` (the event is not on the domain rung),
  `:not_at_domain`, `:invalid`, `:has_account`, `:removed`.
  """
  def send_code(%Sandbox.Build{} = build, email, name) do
    domain = DomainDoor.of(build)
    email = normalize(email)
    name = if is_binary(name), do: name |> String.trim() |> String.slice(0, 80), else: ""

    cond do
      is_nil(domain) -> {:error, :not_door}
      is_nil(email) or is_nil(DomainDoor.domain_of(email)) -> {:error, :invalid}
      not DomainDoor.at?(email, domain) -> {:error, :not_at_domain}
      name == "" -> {:error, :no_name}
      Autogenesis.EventBans.banned?(build.id, {:guest, nil, email}) -> {:error, :removed}
      Autogenesis.Accounts.user_by_any_email(email) != nil -> {:error, :has_account}
      true -> do_send(build, email, name)
    end
  end

  defp do_send(build, email, name) do
    code = Integer.to_string(:rand.uniform(900_000) + 99_999)

    Sandbox.Store.put_quiet(build.id, key(email), %{
      "h" => hash(build.id, email, code),
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "tries" => 0,
      "name" => name
    })

    Autogenesis.Accounts.UserNotifier.deliver_door_code(email, code, build.title, DomainDoor.of(build))
    Autogenesis.Funnel.track("door_code_sent", %{build_id: build.id, props: %{"subject" => "guest"}})
    {:ok, mask(email)}
  rescue
    e ->
      Logger.error("DoorCodes.send_code failed for #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc """
  Check `code` for `email`. `{:ok, claim_code}` – the invitation code the app
  joins with – or `{:error, reason}`: `:no_code` (none sent, or expired),
  `:wrong_code`, `:too_many_tries`, `:not_door`, `:has_account`, `:removed`.
  A right code is spent.
  """
  def verify(%Sandbox.Build{} = build, email, code) do
    email = normalize(email)
    code = code |> to_string() |> String.replace(~r/\D/, "")

    with domain when is_binary(domain) <- DomainDoor.of(build) || {:error, :not_door},
         true <- (is_binary(email) and DomainDoor.at?(email, domain)) || {:error, :not_at_domain},
         %{"h" => h, "at" => at} = row <- Sandbox.Store.get_raw(build.id, key(email), nil) || {:error, :no_code},
         true <- fresh?(at) || {:error, :no_code},
         true <- (row["tries"] || 0) < @max_tries || {:error, :too_many_tries} do
      if Plug.Crypto.secure_compare(h, hash(build.id, email, code)) do
        Sandbox.Store.delete(build.id, key(email))
        admit(build, email, row["name"])
      else
        Sandbox.Store.put_quiet(build.id, key(email), Map.put(row, "tries", (row["tries"] || 0) + 1))
        {:error, :wrong_code}
      end
    else
      {:error, _} = e -> e
      _ -> {:error, :no_code}
    end
  end

  # The proven address becomes a place on the list – theirs if they already
  # had one, a new one otherwise – and the answer is its invitation code.
  defp admit(build, email, name) do
    case Participants.by_email(build.id, email) do
      %Participant{absorbed_at: nil} = p ->
        cond do
          not is_nil(Map.get(p, :user_id)) ->
            {:error, :has_account}

          true ->
            # Proven now: a name typed on the link while it was open becomes a
            # door guest; an invited or kept guest keeps their standing.
            p =
              if p.source == "link",
                do: p |> Ecto.Changeset.change(source: "domain") |> Repo.update!(),
                else: p

            # A row already bound to a device hands itself over the way "I'm
            # Ana" does – a fresh code that binds once – so the proof moves the
            # place to THIS device instead of leaving it on another one.
            if String.starts_with?(p.token, "pending:") do
              {:ok, p.claim_code}
            else
              case Participants.start_reclaim(build.id, p.claim_code) do
                {:ok, fresh} -> {:ok, fresh.claim_code}
                _ -> {:ok, p.claim_code}
              end
            end
        end

      %Participant{} ->
        {:error, :has_account}

      nil ->
        if Autogenesis.EventBans.banned?(build.id, {:guest, nil, email}) do
          {:error, :removed}
        else
          %Participant{}
          |> Participant.changeset(%{
            "build_id" => build.id,
            "token" => "pending:" <> Ecto.UUID.generate(),
            "name" => if(is_binary(name) and name != "", do: name, else: email |> String.split("@") |> hd()),
            "email" => email,
            "claim_code" => Participants.new_claim_code()
          })
          |> Ecto.Changeset.put_change(:source, "domain")
          # Their own address, proven by the code they typed back.
          |> Ecto.Changeset.put_change(:email_by, "self")
          |> Repo.insert()
          |> case do
            {:ok, p} -> {:ok, p.claim_code}
            {:error, _} -> {:error, :failed}
          end
        end
    end
  end

  defp fresh?(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt) < @ttl_seconds
      _ -> false
    end
  end

  defp normalize(email) when is_binary(email) do
    case email |> String.trim() |> String.downcase() do
      "" -> nil
      e -> e
    end
  end

  defp normalize(_), do: nil

  # The row is keyed by a digest of the address, never the address itself:
  # the event's store is read in bulk by other things.
  defp key(email), do: "door:" <> (:crypto.hash(:sha256, email) |> Base.url_encode64(padding: false) |> binary_part(0, 22))

  defp hash(build_id, email, code),
    do: :crypto.hash(:sha256, "door v1|#{build_id}|#{email}|#{code}") |> Base.encode16(case: :lower)

  defp mask(email) do
    case String.split(email, "@", parts: 2) do
      [local, domain] when local != "" -> String.first(local) <> "•••@" <> domain
      _ -> email
    end
  end
end
