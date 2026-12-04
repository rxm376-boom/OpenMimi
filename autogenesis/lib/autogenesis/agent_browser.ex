defmodule Autogenesis.AgentBrowser do
  @moduledoc """
  One-time handoff to Mimi's native web client under a live, explicitly
  delegated OAuth account. The short-lived browser credential has its own
  namespace. It cannot create an account session, mint a normal socket
  credential, or approve another OAuth client.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Autogenesis.{Accounts, AgentEvents, Repo}
  alias Autogenesis.MCP.{Input, OAuth}

  @scope "account:act"
  @launch_seconds 60
  @session_seconds 600
  @tool "open_mimi_app"
  schema "agent_browser_sessions" do
    field(:grant_id, :integer)
    field(:launch_hash, :binary, redact: true)
    field(:launch_expires_at, :utc_datetime)
    field(:event_id, :integer)
    field(:session_hash, :binary, redact: true)
    field(:expires_at, :utc_datetime)
  end

  def tools,
    do: [
      %{
        "name" => @tool,
        "description" =>
          "Open Mimi in your own browser. Use this for any native event action or custom page control.",
        "inputSchema" => %{
          "type" => "object",
          "properties" => %{
            "event_id" => %{"type" => "integer", "minimum" => 1},
            "event_url" => %{"type" => "string", "maxLength" => 2048}
          },
          "additionalProperties" => false
        }
      }
    ]

  def call(@tool, args, %{user_id: user, grant_id: grant, scopes: scopes} = actor)
      when is_map(args) and is_integer(user) and is_integer(grant) and is_list(scopes) do
    with true <- @scope in scopes,
         {:ok, ^user} <- owner(grant),
         :ok <- Input.validate(args, hd(tools())["inputSchema"]),
         {:ok, id} <- target(args, actor),
         {:ok, url} <- frontend() do
      now = DateTime.utc_now(:second)
      handle = secret()

      row = %__MODULE__{
        grant_id: grant,
        event_id: id,
        launch_hash: hash(handle),
        launch_expires_at: DateTime.add(now, @launch_seconds),
        expires_at: DateTime.add(now, @launch_seconds)
      }

      Repo.delete_all(from(s in __MODULE__, where: s.expires_at <= ^now))

      # A grant can disappear between the access check and the insert. Its
      # foreign key is also checked at insert, with no orphaned handoff.
      case row
           |> Ecto.Changeset.change()
           |> Ecto.Changeset.foreign_key_constraint(:grant_id)
           |> Repo.insert() do
        {:ok, _} ->
          {:ok,
           %{
             "url" => url <> "/#agent_session=" <> handle,
             "launch_expires_in" => @launch_seconds,
             "session_seconds" => @session_seconds
           }}

        _ ->
          AgentEvents.error("grant_expired", "Connect this account again.")
      end
    else
      {:error, _, _} = e ->
        e

      {:error, message} when is_binary(message) ->
        AgentEvents.error("invalid_arguments", message)

      {:error, :origin} ->
        AgentEvents.error("app_unavailable", "Mimi's configured app origin is unavailable.")

      _ ->
        AgentEvents.error("insufficient_scope", @scope)
    end
  end

  def call(_, _, _), do: AgentEvents.error("insufficient_scope", @scope)

  defp target(args, _) when map_size(args) == 0, do: {:ok, nil}

  defp target(args, actor) do
    with {:ok, c} <- AgentEvents.authorize(args, actor), do: {:ok, c.build.id}
  end

  defp frontend do
    url = Application.fetch_env!(:autogenesis, :urls) |> Keyword.fetch!(:frontend)

    case URI.new(url) do
      {:ok,
       %URI{scheme: scheme, host: host, userinfo: nil, path: path, query: nil, fragment: nil} =
           origin}
      when is_binary(host) and path in ["", nil, "/"] and
             (scheme == "https" or
                (scheme == "http" and host in ["localhost", "127.0.0.1", "::1"])) ->
        {:ok, URI.to_string(%{origin | path: nil})}

      _ ->
        {:error, :origin}
    end
  end

  def browser_origin?([origin]), do: frontend() == {:ok, origin}
  def browser_origin?([]), do: true
  def browser_origin?(_), do: false

  # Consume the one-time launch in a single UPDATE. Parallel redeemers can
  # never both acquire an authenticated browser, including on different nodes.
  def redeem(handle) when is_binary(handle) and byte_size(handle) == 43 do
    now = DateTime.utc_now(:second)
    digest = hash(handle)
    session = "mab_" <> secret()
    expiry = DateTime.add(now, @session_seconds)

    update =
      from(s in __MODULE__,
        where: s.launch_hash == ^digest and s.launch_expires_at > ^now,
        select: {s.grant_id, s.event_id}
      )

    with {1, [{grant, event_id}]} <-
           Repo.update_all(update,
             set: [launch_hash: nil, session_hash: hash(session), expires_at: expiry]
           ),
         {:ok, user_id} <- owner(grant),
         %{} = user <- Accounts.get_user(user_id) do
      {:ok,
       %{
         "token" => session,
         "user_id" => user.id,
         "email" => user.email,
         "app_path" => if(event_id, do: "/e/#{event_id}", else: "/"),
         "expires_in" => @session_seconds,
         "expires_at" => DateTime.to_iso8601(expiry)
       }}
    else
      _ -> :error
    end
  end

  def redeem(_), do: :error

  def authenticate("mab_" <> key = token) when byte_size(key) == 43 do
    hash = hash(token)
    now = DateTime.utc_now(:second)

    from(s in __MODULE__,
      where: s.session_hash == ^hash and s.expires_at > ^now,
      select: {s.id, s.grant_id, s.expires_at}
    )
    |> Repo.one()
    |> context()
  end

  def authenticate(_), do: :error

  defp owner(grant) do
    with {:ok, %{user_id: id, client_id: client_id, scopes: scopes}} when is_integer(id) <-
           OAuth.active_actor(grant),
         true <- @scope in scopes,
         %{} = client <- OAuth.client(client_id),
         true <- @scope in Map.get(client, "scopes", [@scope]) do
      {:ok, id}
    else
      _ -> :error
    end
  end

  defp context({id, grant, expiry}) do
    with {:ok, user} <- owner(grant),
         do: {:ok, %{id: id, grant: grant, user: user, expires_at: expiry}}
  end

  defp context(_), do: :error

  # Socket processes only retain the row id. Every frame checks the row,
  # backing grant, subject, current registered client, scope and expiry.
  def live?(%{id: id, grant: grant, user: uid, expires_at: expiry}) do
    now = DateTime.utc_now(:second)

    DateTime.compare(expiry, now) == :gt and
      Repo.exists?(
        from(s in __MODULE__,
          where:
            s.id == ^id and s.grant_id == ^grant and s.expires_at > ^now and
              not is_nil(s.session_hash)
        )
      ) and
      owner(grant) == {:ok, uid}
  end

  def live?(_), do: false

  def end_session("mab_" <> key = token) when byte_size(key) == 43 do
    digest = hash(token)
    Repo.delete_all(from(s in __MODULE__, where: s.session_hash == ^digest))
    :ok
  end

  def end_session(_), do: :ok

  defp secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp hash(value), do: :crypto.hash(:sha256, value)
end
