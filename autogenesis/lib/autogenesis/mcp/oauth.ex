defmodule Autogenesis.MCP.OAuth.Grant do
  @moduledoc false
  use Ecto.Schema

  schema "mcp_grants" do
    field :user_id, :integer
    field :event_id, :integer
    field :participant_id, :integer
    field :device_hash, :binary, redact: true
    field :door_hash, :binary, redact: true
    field :client_id, :string
    field :resource, :string
    field :redirect_uri, :string
    field :scopes, {:array, :string}
    field :challenge, :string
    field :code_hash, :binary, redact: true
    field :code_expires_at, :utc_datetime
    field :access_hash, :binary, redact: true
    field :access_expires_at, :utc_datetime
    field :expires_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end
end

defmodule Autogenesis.MCP.OAuth do
  @moduledoc """
  Registered personal clients use PKCE. Grants belong to a signed-in account
  or a verified participant of one event. Domain services authorize each event action.
  """
  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.MCP.{ClientRegistration, GuestConnection, OAuth.Grant}

  @access_ttl 900
  @refresh_ttl 30 * 86_400
  @scope_labels %{
    "account:act" => "Operate the Mimi app as you, with your current permissions on each event",
    "events:read" => "Read events you can access",
    "events:chat" =>
      "Read and post in event rooms, manage your own messages, and report visible content",
    "events:create" => "Create private event drafts",
    "events:write" => "Edit the pages and settings you manage",
    "events:ownership" => "Offer, withdraw or accept event ownership transfers for your account",
    "profile:brand" => "Change your account brand, including colors used on future events",
    "events:hosts" => "Appoint and remove co-hosts on events you own",
    "events:roster" => "See guest names and manage attendance on events you host",
    "events:roster:export" =>
      "Export the guest roster, contact information, RSVP answers, and dietary or access needs",
    "events:moderate" => "Review guest submissions and manage moderation on events you host",
    "events:publish" => "Publish your event changes",
    "events:share" => "Change who can open and discover your events",
    "events:participate" => "Respond to events and take part as you",
    "messages:send" => "Prepare messages for your event audiences",
    "notifications:read" => "Read your Mimi notification inbox",
    "notifications:write" => "Mark one or all of your Mimi notifications as read"
  }
  def scopes, do: Map.keys(@scope_labels) |> Enum.sort()
  def scope_label(scope), do: Map.fetch!(@scope_labels, scope)

  def issuer,
    do:
      Application.fetch_env!(:autogenesis, :urls)
      |> Keyword.fetch!(:backend)
      |> String.trim_trailing("/")

  def resource, do: issuer() <> "/mcp"
  def metadata_url, do: issuer() <> "/.well-known/oauth-protected-resource/mcp"

  # Pre-registration avoids fetching arbitrary metadata URLs on the server.
  defp clients do
    case Application.fetch_env(:autogenesis, :mcp_oauth_clients) do
      {:ok, clients} when is_map(clients) ->
        clients

      :error ->
        case Jason.decode(System.get_env("MCP_OAUTH_CLIENTS") || "{}") do
          {:ok, map} when is_map(map) -> map
          _ -> %{}
        end

      _ ->
        %{}
    end
  end

  def client(id) when is_binary(id) and byte_size(id) in 1..255 do
    case Map.get(clients(), id) do
      %{"name" => name, "redirect_uris" => uris} = client
      when is_binary(name) and is_list(uris) ->
        client

      _ ->
        ClientRegistration.lookup(id)
    end
  end

  def client(_), do: nil

  defp redirect_allowed?(client, uri),
    do: uri in client["redirect_uris"] and ClientRegistration.safe_redirect?(uri)

  def registered_redirect?(params) do
    with %{} = configured <- client(params["client_id"]) do
      redirect_allowed?(configured, params["redirect_uri"])
    else
      _ -> false
    end
  end

  # MCP clients may send the configured connector URL verbatim as the resource.
  # The full-catalog URL identifies this same protected resource and grant.
  defp canonical_resource(%{"resource" => uri} = params) do
    if uri == resource() <> "?catalog=full", do: Map.put(params, "resource", resource()), else: params
  end

  defp canonical_resource(params), do: params

  def authorize_request(params) do
    params = canonical_resource(params)

    with %{} = client <- client(params["client_id"]),
         true <- redirect_allowed?(client, params["redirect_uri"]),
         true <- params["response_type"] == "code" and params["code_challenge_method"] == "S256",
         true <- challenge?(params["code_challenge"]),
         true <- params["resource"] == resource(),
         true <-
           is_nil(params["state"]) or
             (is_binary(params["state"]) and byte_size(params["state"]) <= 1024),
         allowed = Map.get(client, "scopes", scopes()),
         {:ok, scopes} <- parse_scope(Map.get(params, "scope", Enum.join(allowed, " "))),
         true <-
           Enum.all?(scopes, &(&1 in allowed)) ||
             {:error, "invalid_scope"} do
      request = Map.take(params, ~w(client_id redirect_uri code_challenge resource state))
      {:ok, Map.put(request, "scopes", scopes)}
    else
      {:error, _} = err -> err
      _ -> {:error, "invalid_request"}
    end
  end

  def parse_scope(raw) when is_binary(raw) and byte_size(raw) <= 512 do
    values = raw |> String.split(" ", trim: true) |> Enum.uniq()

    if values != [] and Enum.all?(values, &Map.has_key?(@scope_labels, &1)),
      do: {:ok, values},
      else: {:error, "invalid_scope"}
  end

  def parse_scope(_), do: {:error, "invalid_scope"}
  defp challenge?(value) when is_binary(value), do: Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, value)
  defp challenge?(_), do: false

  def permitted_scopes(user_id, scopes) when is_integer(user_id), do: scopes

  def permitted_scopes(%{participant_id: _}, scopes),
    do: Enum.filter(scopes, &(&1 in ["events:read", "events:participate", "events:chat"]))

  # A public connector's self-declared defaults can be narrower than the
  # delegation the person chooses on Mimi. Configured clients have an operator ceiling.
  def personal_scopes(subject, %{registration: :self_registered}),
    do: permitted_scopes(subject, scopes())

  def personal_scopes(subject, client),
    do: permitted_scopes(subject, Map.get(client, "scopes", scopes()))

  def approve(subject, request, choice \\ :requested) do
    code = secret()
    now = DateTime.utc_now(:second)
    # Recheck registration when consent was left open during a config change.
    with %{} = client <- client(request["client_id"]),
         true <- redirect_allowed?(client, request["redirect_uri"]),
         true <- request["resource"] == resource(),
         [_ | _] = scopes <- consent_scopes(subject, client, request, choice),
         {:ok, fields} <- grant_fields(subject) do
      grant = %Grant{
        client_id: request["client_id"],
        resource: request["resource"],
        redirect_uri: request["redirect_uri"],
        scopes: scopes,
        challenge: request["code_challenge"],
        code_hash: hash(code),
        code_expires_at: DateTime.add(now, 300),
        expires_at: DateTime.add(now, @refresh_ttl)
      }

      Repo.delete_all(
        from g in Grant,
          where: g.expires_at <= ^now or (is_nil(g.access_hash) and g.code_expires_at <= ^now)
      )

      Repo.insert!(struct!(grant, fields))
      ClientRegistration.retain(request["client_id"])
      {:ok, code}
    else
      _ -> {:error, "invalid_request"}
    end
  end

  defp consent_scopes(subject, client, request, :requested) do
    allowed = Map.get(client, "scopes", scopes())
    requested = request["scopes"]
    if Enum.all?(requested, &(&1 in allowed)), do: permitted_scopes(subject, requested)
  end

  defp consent_scopes(subject, client, %{"personal_scopes" => offered}, :personal) do
    if offered == personal_scopes(subject, client), do: offered
  end

  defp consent_scopes(_, _, _, :personal), do: nil

  defp grant_fields(user_id) when is_integer(user_id), do: {:ok, %{user_id: user_id}}

  defp grant_fields(proof) do
    with {:ok, _} <- GuestConnection.resolve(proof), do: {:ok, GuestConnection.fields(proof)}
  end

  def exchange(%{"grant_type" => type, "client_id" => id} = params) do
    params = canonical_resource(params)

    cond do
      is_nil(client(id)) -> {:error, "invalid_client"}
      type not in ~w(authorization_code refresh_token) -> {:error, "unsupported_grant_type"}
      params["resource"] != resource() -> {:error, "invalid_target"}
      type == "authorization_code" -> exchange_code(params)
      true -> refresh(params)
    end
  end

  def exchange(_), do: {:error, "invalid_request"}

  defp exchange_code(%{"code" => code, "code_verifier" => verifier} = p)
       when is_binary(code) and byte_size(code) == 43 and is_binary(verifier) and
              byte_size(verifier) in 43..128 do
    {:ok, answer} =
      Repo.transaction(fn ->
        grant = Repo.one(from g in Grant, where: g.code_hash == ^hash(code), lock: "FOR UPDATE")

        if grant && grant.client_id == p["client_id"] && grant.resource == p["resource"] &&
             grant.redirect_uri == p["redirect_uri"] && live?(grant.code_expires_at) &&
             Regex.match?(~r/\A[A-Za-z0-9._~-]+\z/, verifier) &&
             Plug.Crypto.secure_compare(grant.challenge, b64(hash(verifier))) &&
             match?({:ok, _}, actor_identity(grant)) do
          if is_nil(grant.access_hash) do
            issue_tokens(grant)
          else
            Repo.delete!(grant)
            {:error, "invalid_grant"}
          end
        else
          {:error, "invalid_grant"}
        end
      end)

    answer
  end

  defp exchange_code(_), do: {:error, "invalid_grant"}

  defp refresh(%{"refresh_token" => token} = p)
       when is_binary(token) and byte_size(token) == 43 do
    token_hash = hash(token)

    {:ok, answer} =
      Repo.transaction(fn ->
        # Lock the family first, including when rotating two different generations.
        lookup =
          from r in "mcp_refresh_tokens",
            where: r.token_hash == type(^token_hash, :binary),
            select: r.grant_id

        grant = Repo.one(from g in Grant, where: g.id in subquery(lookup), lock: "FOR UPDATE")

        cond do
          is_nil(grant) or grant.client_id != p["client_id"] or grant.resource != p["resource"] or
              not live?(grant.expires_at) ->
            {:error, "invalid_grant"}

          actor_identity(grant) == :error ->
            Repo.delete!(grant)
            {:error, "invalid_grant"}

          Repo.exists?(
            from r in "mcp_refresh_tokens",
              where: r.token_hash == type(^token_hash, :binary) and r.spent
          ) ->
            # Reuse of a spent refresh token terminates its family.
            Repo.delete!(grant)
            {:error, "invalid_grant"}

          p["scope"] && p["scope"] != Enum.join(grant.scopes, " ") ->
            {:error, "invalid_scope"}

          true ->
            Repo.update_all(
              from(r in "mcp_refresh_tokens", where: r.token_hash == type(^token_hash, :binary)),
              set: [spent: true]
            )

            issue_tokens(grant)
        end
      end)

    answer
  end

  defp refresh(_), do: {:error, "invalid_grant"}

  defp issue_tokens(grant) do
    access = secret()
    refresh = secret()
    expires = DateTime.add(DateTime.utc_now(:second), @access_ttl)

    grant
    |> Ecto.Changeset.change(
      access_hash: hash(access),
      access_expires_at: expires
    )
    |> Repo.update!()

    Repo.insert_all("mcp_refresh_tokens", [
      %{grant_id: grant.id, token_hash: hash(refresh), spent: false}
    ])

    {:ok,
     %{
       access_token: access,
       refresh_token: refresh,
       token_type: "Bearer",
       expires_in: @access_ttl,
       scope: Enum.join(grant.scopes, " ")
     }}
  end

  def authenticate(token, audience) when is_binary(token) and byte_size(token) == 43 do
    now = DateTime.utc_now(:second)

    grant =
      Repo.one(
        from g in Grant,
          where:
            g.access_hash == ^hash(token) and g.resource == ^audience and
              g.access_expires_at > ^now and g.expires_at > ^now
      )

    actor(grant)
  end

  def authenticate(_, _), do: :error

  @doc "Recheck the delegated actor when committing an operation previewed by this client."
  def active_actor(grant_id) when is_integer(grant_id) do
    now = DateTime.utc_now(:second)

    Repo.one(
      from g in Grant,
        where: g.id == ^grant_id and not is_nil(g.access_hash) and g.expires_at > ^now
    )
    |> actor()
  end

  def active_actor(_), do: :error

  defp actor(%Grant{} = grant) do
    with true <- grant.resource == resource() and not is_nil(client(grant.client_id)),
         {:ok, subject} <- actor_identity(grant) do
      {:ok,
       Map.merge(subject, %{client_id: grant.client_id, grant_id: grant.id, scopes: grant.scopes})}
    else
      _ -> :error
    end
  end

  defp actor(_), do: :error

  defp actor_identity(%{user_id: id}) when is_integer(id),
    do: {:ok, %{user_id: id, guest_id: nil, event_id: nil}}

  defp actor_identity(grant) do
    with {:ok, guest} <- GuestConnection.resolve(grant),
         do: {:ok, Map.take(guest, [:user_id, :guest_id, :participant_id, :event_id])}
  end

  defp for_subject(user_id) when is_integer(user_id),
    do: from(g in Grant, where: g.user_id == ^user_id)

  defp for_subject(%{participant_id: pid, event_id: eid})
       when is_integer(pid) and is_integer(eid),
       do: from(g in Grant, where: g.participant_id == ^pid and g.event_id == ^eid)

  def connections(subject) do
    now = DateTime.utc_now(:second)

    Repo.all(
      from g in for_subject(subject),
        where: not is_nil(g.access_hash) and g.expires_at > ^now,
        order_by: [desc: g.inserted_at]
    )
    |> Enum.group_by(& &1.client_id)
    |> Enum.map(fn {id, [newest | _] = grants} ->
      %{
        client_id: id,
        name: (client(id) || %{})["name"] || id,
        connected_at: newest.inserted_at,
        scopes: Enum.flat_map(grants, & &1.scopes) |> Enum.uniq() |> Enum.sort()
      }
    end)
    |> Enum.sort_by(& &1.name)
  end

  def disconnect(subject, client_id) when is_binary(client_id) do
    Repo.delete_all(from g in for_subject(subject), where: g.client_id == ^client_id)
    :ok
  end

  def revoke(token, client_id)
      when is_binary(token) and byte_size(token) == 43 and is_binary(client_id) do
    digest = hash(token)

    refresh =
      from r in "mcp_refresh_tokens",
        where: r.token_hash == type(^digest, :binary),
        select: r.grant_id

    Repo.delete_all(
      from g in Grant,
        where:
          g.client_id == ^client_id and
            (g.access_hash == ^digest or g.id in subquery(refresh))
    )

    :ok
  end

  def revoke(_, _), do: :ok

  defp live?(dt), do: DateTime.compare(dt, DateTime.utc_now(:second)) == :gt
  defp secret, do: :crypto.strong_rand_bytes(32) |> b64()
  defp hash(value), do: :crypto.hash(:sha256, value)
  defp b64(value), do: Base.url_encode64(value, padding: false)
end
