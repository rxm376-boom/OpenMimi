defmodule Autogenesis.MCP.GuestConnection do
  @moduledoc """
  One-use pairing from Mimi's existing signed guest device to a browser consent
  session. The proof binds one joined participant, event, device and door.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Autogenesis.{Auth, Participants, Repo, Sandbox, SpamGuard, Visibility}
  alias Autogenesis.Sandbox.Participant
  alias AutogenesisWeb.BuildChannel.Access

  @ttl 600
  @primary_key {:code_hash, :binary, autogenerate: false}
  schema "mcp_guest_pairings" do
    field :participant_id, :integer
    field :event_id, :integer
    field :device_hash, :binary
    field :door_hash, :binary
    field :expires_at, :utc_datetime
  end

  @fields [:participant_id, :event_id, :device_hash, :door_hash]
  def fields(proof), do: Map.take(proof, @fields)

  def participant_for(signed_token, event_id) do
    with {:ok, id} <- cast_id(event_id),
         {:ok, guest} <- Auth.verify_guest(signed_token),
         %Participant{name: name, user_id: nil} = p when is_binary(name) and name != "" <-
           Participants.get(id, "guest:" <> guest) do
      {:ok, p}
    else
      _ -> :error
    end
  end

  def pair(signed_token, event_id, share_token) do
    with {:ok, p} <- participant_for(signed_token, event_id),
         build when not is_nil(build) <- Sandbox.get_build(p.build_id),
         true <- build.visibility != "hidden",
         {:ok, _, _} <- Access.authorize_join(p.build_id, nil, p.token, nil, share_token),
         true <- SpamGuard.allow?({:mcp_guest_pair, p.id}, [{6, 600}]) do
      raw = :crypto.strong_rand_bytes(10) |> Base.encode32(padding: false)
      now = DateTime.utc_now(:second)
      Repo.delete_all(from pairing in __MODULE__, where: pairing.expires_at <= ^now)

      proof = %__MODULE__{
        code_hash: hash(raw),
        participant_id: p.id,
        event_id: p.build_id,
        device_hash: hash(p.token),
        door_hash: if(Visibility.token_matches?(build, share_token), do: hash(share_token)),
        expires_at: DateTime.add(now, @ttl)
      }

      Repo.insert!(proof)

      {:ok,
       %{code: Regex.scan(~r/.{4}/, raw) |> List.flatten() |> Enum.join("-"), expires_in: @ttl}}
    else
      _ -> :error
    end
  end

  def redeem(code) when is_binary(code) and byte_size(code) in 16..24 do
    raw = String.upcase(String.replace(code, "-", ""))
    now = DateTime.utc_now(:second)

    with true <- Regex.match?(~r/\A[A-Z2-7]{16}\z/, raw),
         {1, [row]} <-
           Repo.delete_all(
             from p in __MODULE__,
               where: p.code_hash == ^hash(raw) and p.expires_at > ^now,
               select: p
           ),
         {:ok, _} <- resolve(row) do
      {:ok, fields(row)}
    else
      _ -> :error
    end
  end

  def redeem(_), do: :error

  def resolve(%{event_id: event, participant_id: pid, device_hash: fingerprint, door_hash: door})
      when is_integer(pid) and is_integer(event) do
    with %Participant{
           build_id: ^event,
           token: "guest:" <> _ = token,
           name: name,
           absorbed_at: nil,
           user_id: nil
         }
         when is_binary(name) and name != "" <- Repo.get(Participant, pid),
         true <- hash(token) == fingerprint,
         build when not is_nil(build) <- Sandbox.get_build(event),
         true <- build.visibility != "hidden",
         presented =
           if(is_binary(build.share_token) and hash(build.share_token) == door,
             do: build.share_token
           ),
         {:ok, _, _} <- Access.authorize_join(event, nil, token, nil, presented) do
      {:ok,
       %{
         user_id: nil,
         guest_id: token,
         event_id: event,
         participant_id: pid,
         name: name,
         event_title: build.title
       }}
    else
      _ -> :error
    end
  end

  def resolve(_), do: :error

  defp cast_id(id) do
    case Ecto.Type.cast(:integer, id) do
      {:ok, n} when is_integer(n) and n > 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp hash(value), do: :crypto.hash(:sha256, value)
end
