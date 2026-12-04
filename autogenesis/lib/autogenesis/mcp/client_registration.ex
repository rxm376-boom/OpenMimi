defmodule Autogenesis.MCP.ClientRegistration do
  @moduledoc "Self-registration for public PKCE clients. Client identifiers are public labels, never credentials."
  use Ecto.Schema
  import Ecto.Query
  alias Autogenesis.{MCP.OAuth, Repo, SpamGuard}
  @primary_key {:client_id, :string, autogenerate: false}
  schema "mcp_public_clients" do
    field :name, :string
    field :redirect_uris, {:array, :string}
    field :scopes, {:array, :string}
    field :expires_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @unused_ttl 7 * 86_400
  @approved_ttl 90 * 86_400
  @capacity 10_000

  def open? do
    case Application.fetch_env(:autogenesis, :mcp_oauth_registration) do
      {:ok, mode} -> mode in [:open, "open"]
      :error -> System.get_env("MCP_OAUTH_REGISTRATION", "open") == "open"
    end
  end

  def lookup("mimi_client_" <> _ = id) do
    now = DateTime.utc_now(:second)

    if open?() do
      case Repo.one(from c in __MODULE__, where: c.client_id == ^id and c.expires_at > ^now) do
        nil ->
          nil

        c ->
          %{
            "name" => c.name,
            "redirect_uris" => c.redirect_uris,
            "scopes" => c.scopes,
            registration: :self_registered
          }
      end
    end
  end

  def lookup(_), do: nil

  def retain("mimi_client_" <> _ = id) do
    until = DateTime.add(DateTime.utc_now(:second), @approved_ttl)
    Repo.update_all(from(c in __MODULE__, where: c.client_id == ^id), set: [expires_at: until])
  end

  def retain(_), do: :ok

  def safe_redirect?(value) when is_binary(value) and byte_size(value) in 1..2048 do
    with false <- Regex.match?(~r/[\x00-\x20\x7F\\]/, value),
         {:ok, %URI{host: host, userinfo: nil, fragment: nil, scheme: scheme, port: port}} <-
           URI.new(value),
         true <-
           is_integer(port) and port in 1..65_535 and is_binary(host) and
             byte_size(host) in 1..253 do
      cond do
        host in ["127.0.0.1", "::1", "localhost"] -> scheme in ["http", "https"]
        scheme == "https" -> Regex.match?(~r/\A[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?\z/, host)
        true -> false
      end
    else
      _ -> false
    end
  end

  def safe_redirect?(_), do: false

  def register(params, ip) do
    with true <- open?() || {:error, "registration_disabled"},
         true <-
           SpamGuard.allow?({:mcp_client_registration, ip}, [{20, 600}, {100, 86_400}]) ||
             {:error, "rate_limited"},
         {:ok, attrs} <- validate(params) do
      now = DateTime.utc_now(:second)

      {:ok, result} =
        Repo.transaction(fn ->
          # Serialize the global cap across Phoenix instances.
          Repo.query!("SELECT pg_advisory_xact_lock(716200707)")
          Repo.delete_all(from c in __MODULE__, where: c.expires_at <= ^now)

          if Repo.aggregate(__MODULE__, :count) >= @capacity do
            {:error, "temporarily_unavailable"}
          else
            id =
              "mimi_client_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

            row =
              struct!(
                __MODULE__,
                Map.merge(attrs, %{client_id: id, expires_at: DateTime.add(now, @unused_ttl)})
              )

            Repo.insert!(row)

            {:ok,
             %{
               client_id: id,
               client_name: row.name,
               client_id_issued_at: DateTime.to_unix(now),
               redirect_uris: row.redirect_uris,
               grant_types: ["authorization_code", "refresh_token"],
               response_types: ["code"],
               token_endpoint_auth_method: "none",
               scope: Enum.join(row.scopes, " ")
             }}
          end
        end)

      result
    end
  end

  defp validate(p) do
    name = Map.get(p, "client_name", "Personal assistant")
    uris = p["redirect_uris"]

    with true <-
           (is_list(uris) and length(uris) in 1..8 and Enum.all?(uris, &safe_redirect?/1)) ||
             {:error, "invalid_redirect_uri"},
         true <- is_binary(name) and byte_size(name) in 1..100 and String.trim(name) != "",
         false <- Regex.match?(~r/[\p{C}]/u, name),
         true <- Map.get(p, "token_endpoint_auth_method", "none") == "none",
         true <- Map.get(p, "response_types", ["code"]) == ["code"],
         grants when is_list(grants) <-
           Map.get(p, "grant_types", ["authorization_code", "refresh_token"]),
         true <-
           "authorization_code" in grants and
             Enum.all?(grants, &(&1 in ~w(authorization_code refresh_token))),
         {:ok, scopes} <- OAuth.parse_scope(Map.get(p, "scope", Enum.join(OAuth.scopes(), " "))) do
      {:ok, %{name: String.trim(name), redirect_uris: Enum.uniq(uris), scopes: scopes}}
    else
      {:error, "invalid_redirect_uri"} = error -> error
      _ -> {:error, "invalid_client_metadata"}
    end
  end
end
