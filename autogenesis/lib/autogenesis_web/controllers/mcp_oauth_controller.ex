defmodule AutogenesisWeb.MCPOAuthController do
  use AutogenesisWeb, :controller
  alias Autogenesis.{Accounts, MCP.ClientRegistration, MCP.GuestConnection, MCP.OAuth, SpamGuard}
  alias AutogenesisWeb.MCPOAuthHTML

  @sign_in_salt "Mimi agent sign-in return"
  @intent_salt "Mimi MCP consent"
  @external_resource Path.expand("../../../priv/mcp/sign_in.js", __DIR__)
  @script File.read!(@external_resource)
  plug :private_response

  def resource_metadata(conn, _params) do
    json(conn, %{
      resource: OAuth.resource(),
      resource_name: "Mimi",
      authorization_servers: [OAuth.issuer()],
      scopes_supported: OAuth.scopes(),
      bearer_methods_supported: ["header"]
    })
  end

  def authorization_metadata(conn, _params) do
    base = OAuth.issuer()

    metadata = %{
      issuer: base,
      authorization_endpoint: base <> "/oauth/authorize",
      token_endpoint: base <> "/oauth/token",
      revocation_endpoint: base <> "/oauth/revoke",
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      token_endpoint_auth_methods_supported: ["none"],
      revocation_endpoint_auth_methods_supported: ["none"],
      scopes_supported: OAuth.scopes(),
      code_challenge_methods_supported: ["S256"],
      authorization_response_iss_parameter_supported: true
    }

    if ClientRegistration.open?(),
      do: json(conn, Map.put(metadata, :registration_endpoint, base <> "/oauth/register")),
      else: json(conn, metadata)
  end

  def register_client(conn, _params) do
    case ClientRegistration.register(conn.body_params, conn.remote_ip) do
      {:ok, registered} ->
        conn |> put_status(201) |> json(registered)

      {:error, "registration_disabled"} ->
        conn |> put_status(403) |> json(%{error: "access_denied"})

      {:error, "rate_limited"} ->
        conn
        |> put_resp_header("retry-after", "600")
        |> put_status(429)
        |> json(%{error: "temporarily_unavailable"})

      {:error, "temporarily_unavailable"} ->
        conn |> put_status(503) |> json(%{error: "temporarily_unavailable"})

      {:error, reason} ->
        conn |> put_status(400) |> json(%{error: reason})
    end
  end

  def authorize(conn, params) do
    case OAuth.authorize_request(params) do
      {:ok, request} ->
        client = OAuth.client(request["client_id"])
        name = client["name"]

        case web_subject(conn) do
          nil ->
            app_sign_in(conn, Phoenix.Controller.current_path(conn))

          {subject, label, dark} ->
            scopes = OAuth.permitted_scopes(subject, request["scopes"])
            personal = OAuth.personal_scopes(subject, client)
            offer = if personal -- scopes == [], do: [], else: personal
            request = Map.put(request, "personal_scopes", offer)
            ticket = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @intent_salt, {subject, request})

            if scopes == [],
              do:
                invalid_request(
                  conn,
                  "Guests can grant access to read and participate in their event."
                ),
              else:
                page(conn, %{
                  screen: :consent,
                  client: name,
                  callback: callback_origin(request),
                  identity_label: label,
                  dark: dark,
                  permission_labels: Enum.map(scopes, &OAuth.scope_label/1),
                  personal_labels: Enum.map(offer, &OAuth.scope_label/1),
                  guest: !is_integer(subject),
                  ticket: ticket
                })
        end

      {:error, reason} ->
        if OAuth.registered_redirect?(params),
          do: redirect_result(conn, params, %{"error" => reason}),
          else: invalid_request(conn, reason)
    end
  end

  def decide(conn, %{"request" => ticket, "decision" => decision})
      when decision in ["allow", "personal", "deny"] and is_binary(ticket) do
    with {subject, _, _} <- web_subject(conn),
         {:ok, {^subject, request}} <-
           Phoenix.Token.verify(AutogenesisWeb.Endpoint, @intent_salt, ticket, max_age: 600),
         {:ok, reply} <- decision_reply(subject, request, decision) do
      redirect_result(conn, request, reply)
    else
      _ -> invalid_request(conn, "This request expired. Reconnect from your assistant.")
    end
  end

  def decide(conn, _), do: invalid_request(conn, "invalid_request")

  defp callback_origin(request) do
    request["redirect_uri"]
    |> URI.parse()
    |> Map.merge(%{path: nil, query: nil, fragment: nil})
    |> URI.to_string()
  end

  defp redirect_result(conn, request, reply) do
    reply = Map.put(reply, "iss", OAuth.issuer())

    reply =
      case request["state"] do
        state when is_binary(state) and byte_size(state) <= 1024 -> Map.put(reply, "state", state)
        _ -> reply
      end

    uri = URI.parse(request["redirect_uri"]) |> URI.append_query(URI.encode_query(reply))
    redirect(conn, external: URI.to_string(uri))
  end

  defp decision_reply(_, _, "deny"), do: {:ok, %{"error" => "access_denied"}}

  defp decision_reply(subject, request, "personal") do
    with {:ok, code} <- OAuth.approve(subject, request, :personal), do: {:ok, %{"code" => code}}
  end

  defp decision_reply(user_id, request, "allow") do
    with {:ok, code} <- OAuth.approve(user_id, request), do: {:ok, %{"code" => code}}
  end

  def token(conn, params) do
    case OAuth.exchange(params) do
      {:ok, tokens} -> json(conn, tokens)
      {:error, error} -> conn |> put_status(:bad_request) |> json(%{error: error})
    end
  end

  def revoke(conn, params) do
    OAuth.revoke(params["token"], params["client_id"])
    send_resp(conn, 200, "")
  end

  def script(conn, _params),
    do: conn |> put_resp_content_type("application/javascript") |> send_resp(200, @script)

  def switch(conn, %{"return_to" => path}) when is_binary(path) do
    case URI.parse(path) do
      %URI{scheme: nil, host: nil, path: dest}
      when dest in ["/oauth/authorize", "/oauth/connections"] ->
        if token = get_session(conn, :user_token), do: Accounts.delete_user_session_token(token)
        Plug.CSRFProtection.delete_csrf_token()

        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> delete_resp_cookie("mimi_remember")
        |> app_sign_in(path, true)

      _ ->
        invalid_request(conn, "invalid_request")
    end
  end

  def switch(conn, _), do: invalid_request(conn, "invalid_request")

  defp app_sign_in(conn, path, choose_account \\ false) do
    ticket = Phoenix.Token.encrypt(AutogenesisWeb.Endpoint, @sign_in_salt, path)
    frontend = Application.fetch_env!(:autogenesis, :urls) |> Keyword.fetch!(:frontend)
    query = URI.encode_query(%{"request" => ticket, "choose" => to_string(choose_account)})
    redirect(conn, external: String.trim_trailing(frontend, "/") <> "/agent/sign-in?" <> query)
  end

  defp sign_in_return(ticket) when is_binary(ticket) do
    Phoenix.Token.decrypt(AutogenesisWeb.Endpoint, @sign_in_salt, ticket, max_age: 3600)
  end

  defp sign_in_return(_), do: {:error, :invalid}

  # Only the configured first-party app may read this CSRF token cross-origin.
  defp app_origin?(conn) do
    frontend = Application.fetch_env!(:autogenesis, :urls) |> Keyword.fetch!(:frontend)

    origin =
      URI.parse(frontend) |> Map.merge(%{path: nil, query: nil, fragment: nil}) |> URI.to_string()

    get_req_header(conn, "origin") in [[], [origin], [OAuth.issuer()]]
  end

  def app_csrf(conn, _params) do
    if app_origin?(conn),
      do: json(conn, %{csrf: Plug.CSRFProtection.get_csrf_token()}),
      else: send_resp(conn, 403, "")
  end

  def app_session(conn, params) do
    with true <- app_origin?(conn),
         {:ok, path} <- sign_in_return(params["request"]),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, ref} <- Accounts.agent_consent_session_ref(token) do
      Plug.CSRFProtection.delete_csrf_token()

      conn
      |> configure_session(renew: true)
      |> clear_session()
      |> delete_resp_cookie("mimi_remember")
      |> put_session(:mcp_app_session, ref)
      |> put_session(:mcp_app_return, :crypto.hash(:sha256, path))
      |> json(%{return_to: path})
    else
      false -> send_resp(conn, 403, "")
      {:error, _} -> send_resp(conn, 400, "")
      _ -> send_resp(conn, 401, "")
    end
  end

  def guest_login(conn, %{"request" => request}) do
    case sign_in_return(request) do
      {:ok, path} -> page(conn, %{screen: :guest_login, resume: path})
      _ -> invalid_request(conn, "This request expired. Reconnect from your agent.")
    end
  end

  def guest_login(conn, _), do: invalid_request(conn, "invalid_request")

  # Our first-party login returns a DB-backed API session. Convert it once to
  # the normal Phoenix browser session; this endpoint never issues agent grants.
  def session(conn, _params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, user_id} <- Accounts.get_user_id_by_api_session(token),
         %{} = user <- Accounts.get_user(user_id) do
      Accounts.delete_api_session(token)
      Plug.CSRFProtection.delete_csrf_token()

      conn
      |> configure_session(renew: true)
      |> clear_session()
      |> put_session(:user_token, Accounts.generate_user_session_token(user))
      |> send_resp(204, "")
    else
      _ -> send_resp(conn, 401, "")
    end
  end

  def pair_guest(conn, %{"event_id" => event} = params) do
    with ["Bearer " <> signed] <- get_req_header(conn, "authorization"),
         {:ok, result} <- GuestConnection.pair(signed, event, params["share_token"]) do
      json(conn, result)
    else
      _ -> conn |> put_status(403) |> json(%{error: "guest_connection_unavailable"})
    end
  end

  def pair_guest(conn, _), do: conn |> put_status(400) |> json(%{error: "invalid_request"})

  def guest_session(conn, %{"code" => code}) do
    with true <- SpamGuard.allow?({:mcp_guest_code, conn.remote_ip}, [{30, 600}]),
         {:ok, proof} <- GuestConnection.redeem(code) do
      ticket = Phoenix.Token.sign(AutogenesisWeb.Endpoint, "mcp guest consent session", proof)
      Plug.CSRFProtection.delete_csrf_token()

      conn
      |> configure_session(renew: true)
      |> clear_session()
      |> delete_resp_cookie("mimi_remember")
      |> put_session(:mcp_guest, ticket)
      |> send_resp(204, "")
    else
      _ ->
        conn
        |> put_status(400)
        |> json(%{error: "This code is invalid or expired. Get a new code on the event page."})
    end
  end

  def guest_session(conn, _), do: conn |> put_status(400) |> json(%{error: "invalid_request"})

  def manage(conn, _params) do
    case web_subject(conn) do
      nil ->
        app_sign_in(conn, "/oauth/connections")

      {subject, label, dark} ->
        page(conn, %{
          screen: :manage,
          assistants: OAuth.connections(subject),
          identity_label: label,
          dark: dark
        })
    end
  end

  def remove(conn, %{"client_id" => client_id}) when is_binary(client_id) do
    with {subject, _, _} <- web_subject(conn) do
      OAuth.disconnect(subject, client_id)
      redirect(conn, to: "/oauth/connections")
    else
      _ -> send_resp(conn, 401, "")
    end
  end

  def remove(conn, _), do: invalid_request(conn, "invalid_request")

  def connections(conn, params) do
    case first_party_actor(conn, params) do
      {:ok, id} ->
        assistants =
          Enum.map(OAuth.connections(id), fn agent ->
            Map.put(agent, :permission_labels, Enum.map(agent.scopes, &OAuth.scope_label/1))
          end)

        json(conn, %{assistants: assistants})

      :error ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})
    end
  end

  def disconnect(conn, %{"client_id" => client_id} = params) when is_binary(client_id) do
    case first_party_actor(conn, params) do
      {:ok, id} ->
        OAuth.disconnect(id, client_id)
        json(conn, %{ok: true})

      :error ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})
    end
  end

  def disconnect(conn, _), do: conn |> put_status(400) |> json(%{error: "invalid_request"})

  defp first_party_actor(conn, params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization") do
      case Accounts.get_user_id_by_api_session(token) do
        {:ok, id} ->
          {:ok, id}

        :error ->
          with {:ok, p} <- GuestConnection.participant_for(token, params["event_id"]),
               do: {:ok, %{event_id: p.build_id, participant_id: p.id}}
      end
    else
      _ -> :error
    end
  end

  defp web_subject(%{assigns: %{current_scope: %{user: %{} = user}}}),
    do: {user.id, user.email, user.dark_mode}

  defp web_subject(conn) do
    case get_session(conn, :mcp_app_session) do
      ref when is_integer(ref) ->
        # A fresh authorization request must use the account active on the app.
        if conn.method != "GET" or
             get_session(conn, :mcp_app_return) ==
               :crypto.hash(:sha256, Phoenix.Controller.current_path(conn)) do
          if user = Accounts.agent_consent_user(ref), do: {user.id, user.email, user.dark_mode}
        end

      _ ->
        guest_subject(conn)
    end
  end

  defp guest_subject(conn) do
    with ticket when is_binary(ticket) <- get_session(conn, :mcp_guest),
         {:ok, proof} <-
           Phoenix.Token.verify(AutogenesisWeb.Endpoint, "mcp guest consent session", ticket,
             max_age: 600
           ),
         {:ok, guest} <- GuestConnection.resolve(proof) do
      {proof, "#{guest.name} (guest of #{guest.event_title})", false}
    else
      _ -> nil
    end
  end

  defp invalid_request(conn, reason),
    do: page(put_status(conn, 400), %{screen: :error, reason: reason})

  defp page(conn, assigns) do
    content =
      assigns
      |> Map.put_new(:dark, match?(%{current_scope: %{user: %{dark_mode: true}}}, conn.assigns))
      |> Map.put(:return_to, Phoenix.Controller.current_path(conn))
      |> Map.put(:csrf, Plug.CSRFProtection.get_csrf_token())
      |> MCPOAuthHTML.page()
      |> Phoenix.HTML.Safe.to_iodata()

    conn |> put_resp_content_type("text/html") |> send_resp(conn.status || 200, content)
  end

  defp private_response(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("pragma", "no-cache")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; font-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"
    )
    |> put_resp_header("x-frame-options", "DENY")
  end
end
