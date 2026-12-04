defmodule AutogenesisWeb.MCPOAuthTest do
  use ExUnit.Case
  import Phoenix.ConnTest
  import Plug.Conn
  import Ecto.Query
  alias Autogenesis.{Accounts, Auth, MCP.OAuth, Participants, Repo, Sandbox}
  alias AutogenesisWeb.MCPBearer
  @endpoint AutogenesisWeb.Endpoint
  @client_redirect "https://example.org/assistant/return?view=compact"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    old = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      "personal" => %{"name" => "Personal agent", "redirect_uris" => [@client_redirect]},
      "other" => %{
        "name" => "Another agent",
        "redirect_uris" => ["https://other.example/callback"]
      }
    })

    on_exit(fn ->
      if old,
        do: Application.put_env(:autogenesis, :mcp_oauth_clients, old),
        else: Application.delete_env(:autogenesis, :mcp_oauth_clients)
    end)

    password = :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)

    {:ok, user} =
      Accounts.register_user_with_password(%{
        "email" => "oauth-#{System.unique_integer([:positive])}@example.org",
        "password" => password
      })

    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    request = %{
      "client_id" => "personal",
      "response_type" => "code",
      "redirect_uri" => @client_redirect,
      "code_challenge_method" => "S256",
      "code_challenge" => :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false),
      "state" => "return",
      "scope" => "events:read events:participate",
      "resource" => OAuth.resource()
    }

    %{user: user, request: request, verifier: verifier, password: password}
  end

  test "discovery, first-party sign-in, consent and revocation over HTTP", %{
    user: user,
    password: password,
    request: request,
    verifier: verifier
  } do
    metadata = json_response(get(build_conn(), "/.well-known/oauth-protected-resource/mcp"), 200)
    assert metadata["resource"] == request["resource"]

    [authority] = metadata["authorization_servers"]

    auth_metadata =
      get(build_conn(), URI.parse(authority <> "/.well-known/oauth-authorization-server").path)
      |> json_response(200)

    assert auth_metadata["code_challenge_methods_supported"] == ["S256"]

    registered =
      post(build_conn(), URI.parse(auth_metadata["registration_endpoint"]).path, %{
        "redirect_uris" => [@client_redirect],
        "client_name" => "Personal agent",
        "token_endpoint_auth_method" => "none",
        "scope" => request["scope"]
      })
      |> json_response(201)

    client_id = registered["client_id"]
    request = %{request | "client_id" => client_id}

    assert {:error, "invalid_scope"} =
             OAuth.authorize_request(%{request | "scope" => "events:publish"})

    path =
      URI.parse(auth_metadata["authorization_endpoint"]).path <> "?" <> URI.encode_query(request)

    login = get(build_conn(), path)
    request_ticket = app_request(login)
    csrf_conn = get(build_conn(), "/oauth/app-session")
    csrf = json_response(csrf_conn, 200)["csrf"]
    Repo.update_all(from(u in Accounts.User, where: u.id == ^user.id), set: [dark_mode: true])

    %{"token" => token} =
      post(build_conn(), "/api/v1/auth/login", %{"email" => user.email, "password" => password})
      |> json_response(200)

    auth =
      csrf_conn
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/oauth/app-session", %{"request" => request_ticket})

    assert json_response(auth, 200)["return_to"] == path
    assert {:ok, user_id} = Accounts.get_user_id_by_api_session(token)
    assert user_id == user.id
    consent = auth |> recycle() |> get(path)
    assert html_response(consent, 200) =~ user.email
    assert consent.resp_body =~ "https://example.org"
    assert field(consent, "html", "data-look") == "dark"
    assert [_] = consent.resp_body |> Floki.parse_document!() |> Floki.find("button.primary")

    fields = %{
      "request" => field(consent, "input[name=request]", "value"),
      "_csrf_token" => field(consent, "input[name=_csrf_token]", "value")
    }

    denied = consent |> recycle() |> post("/oauth/authorize", Map.put(fields, "decision", "deny"))
    assert URI.decode_query(URI.parse(redirected_to(denied)).query)["error"] == "access_denied"
    refute Repo.exists?(from g in OAuth.Grant, where: g.user_id == ^user.id)

    allowed =
      consent |> recycle() |> post("/oauth/authorize", Map.put(fields, "decision", "allow"))

    reply = URI.parse(redirected_to(allowed)) |> Map.fetch!(:query) |> URI.decode_query()
    assert %{"iss" => issuer, "state" => "return", "view" => "compact", "code" => code} = reply
    assert issuer == OAuth.issuer()

    tokens =
      json_response(
        post(
          build_conn(),
          URI.parse(auth_metadata["token_endpoint"]).path,
          code_params(request, code, verifier)
        ),
        200
      )

    assert tokens["scope"] == "events:read events:participate"

    assert {:ok, %{user_id: id, client_id: ^client_id}} =
             OAuth.authenticate(tokens["access_token"], OAuth.resource())

    assert id == user.id
    assert :error == OAuth.authenticate(tokens["access_token"], "https://wrong.example/mcp")
    api = Accounts.create_api_session(user)

    get_list = fn credential ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> credential)
      |> get("/api/v1/connected-assistants")
    end

    assert [%{"name" => "Personal agent", "permission_labels" => labels}] =
             json_response(get_list.(api), 200)["assistants"]

    assert OAuth.scope_label("events:read") in labels
    assert get_list.(tokens["access_token"]).status == 401

    assert (build_conn()
            |> put_req_header("authorization", "Bearer " <> api)
            |> MCPBearer.call([])).status == 401

    assert %{"ok" => true} =
             build_conn()
             |> put_req_header("authorization", "Bearer " <> api)
             |> post("/api/v1/connected-assistants/disconnect", %{"client_id" => client_id})
             |> json_response(200)

    assert :error == OAuth.authenticate(tokens["access_token"], OAuth.resource())
  end

  test "self-registration accepts exact HTTPS and loopback callbacks, enforces limits, and can be restricted" do
    alias Autogenesis.MCP.ClientRegistration
    ip = {127, 3, 2, :rand.uniform(254)}

    for uri <- [
          "http://outside.example/callback",
          "/callback",
          "https://name@example.org/cb",
          "https://example.org/#secret",
          "javascript:alert"
        ] do
      assert {:error, "invalid_redirect_uri"} =
               ClientRegistration.register(%{"redirect_uris" => [uri]}, ip)
    end

    params = %{"redirect_uris" => ["http://127.0.0.1:3000/callback"]}
    assert {:ok, metadata} = ClientRegistration.register(params, ip)
    assert %{} = OAuth.client(metadata.client_id)

    Repo.update_all(ClientRegistration,
      set: [expires_at: DateTime.add(DateTime.utc_now(:second), -1)]
    )

    refute OAuth.client(metadata.client_id)
    assert {:ok, _} = ClientRegistration.register(params, ip)
    refute Repo.get(ClientRegistration, metadata.client_id)
    for _ <- 1..13, do: assert({:ok, _} = ClientRegistration.register(params, ip))
    assert {:error, "rate_limited"} = ClientRegistration.register(params, ip)
    previous = Application.get_env(:autogenesis, :mcp_oauth_registration)
    Application.put_env(:autogenesis, :mcp_oauth_registration, :restricted)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:autogenesis, :mcp_oauth_registration, previous),
        else: Application.delete_env(:autogenesis, :mcp_oauth_registration)
    end)

    assert {:error, "registration_disabled"} = ClientRegistration.register(params, ip)

    refute get(build_conn(), "/.well-known/oauth-authorization-server")
           |> json_response(200)
           |> Map.has_key?("registration_endpoint")

    assert OAuth.client("personal")
  end

  test "ordinary consent offers the person's roles and respects explicitly restricted clients",
       c do
    params = Map.delete(c.request, "scope")
    assert {:ok, %{"scopes" => offered}} = OAuth.authorize_request(params)
    assert Enum.sort(offered) == OAuth.scopes()
    assert Enum.all?(~w(events:write events:participate events:moderate), &(&1 in offered))

    clients = Application.fetch_env!(:autogenesis, :mcp_oauth_clients)

    Application.put_env(
      :autogenesis,
      :mcp_oauth_clients,
      put_in(clients, ["personal", "scopes"], ["events:read"])
    )

    assert {:ok, %{"scopes" => ["events:read"]}} = OAuth.authorize_request(params)

    assert {:error, "invalid_scope"} =
             OAuth.authorize_request(Map.put(params, "scope", "events:write"))

    assert OAuth.personal_scopes(c.user.id, OAuth.client("personal")) == ["events:read"]
  end

  test "a connector registered for reading can be explicitly delegated a host's role on the first consent screen",
       c do
    {:ok, client} =
      Autogenesis.MCP.ClientRegistration.register(
        %{
          "client_name" => "Personal connector",
          "scope" => "events:read",
          "redirect_uris" => [@client_redirect]
        },
        {127, 0, 0, 1}
      )

    request = Map.merge(c.request, %{"client_id" => client.client_id, "scope" => "events:read"})

    consent =
      build_conn()
      |> init_test_session(%{user_token: Accounts.generate_user_session_token(c.user)})
      |> get("/oauth/authorize?" <> URI.encode_query(request))

    assert html_response(consent, 200) =~ "Connect with my Mimi permissions"

    allowed =
      consent
      |> recycle()
      |> post("/oauth/authorize", %{
        "request" => field(consent, "input[name=request]", "value"),
        "_csrf_token" => field(consent, "input[name=_csrf_token]", "value"),
        "decision" => "personal"
      })

    code = URI.decode_query(URI.parse(redirected_to(allowed)).query)["code"]
    {:ok, tokens} = OAuth.exchange(code_params(request, code, c.verifier))
    assert String.split(tokens.scope) == OAuth.scopes()
    assert {:ok, actor} = OAuth.authenticate(tokens.access_token, OAuth.resource())
    assert actor.user_id == c.user.id
    assert "events:publish" in actor.scopes
    {:ok, narrow} = OAuth.authorize_request(request)
    assert {:error, "invalid_request"} = OAuth.approve(c.user.id, narrow, :personal)
  end

  test "validates client registration, callback, audience, code lifetime and proof of possession",
       c do
    for {k, bad} <- [
          {"client_id", "stranger"},
          {"redirect_uri", @client_redirect <> "/else"},
          {"resource", "else"},
          {"code_challenge_method", "plain"},
          {"code_challenge", "a"},
          {"scope", "event:admin"}
        ] do
      assert {:error, _} = OAuth.authorize_request(Map.put(c.request, k, bad))
    end

    code = code_for(c)
    p = code_params(c.request, code, c.verifier)

    for {k, bad} <- [
          {"code_verifier", String.duplicate("z", 43)},
          {"redirect_uri", "https://else.example/"},
          {"client_id", "other"},
          {"resource", "else"}
        ] do
      assert {:error, _} = OAuth.exchange(Map.put(p, k, bad))
    end

    assert {:ok, _} = OAuth.exchange(p)
    assert {:error, "invalid_grant"} = OAuth.exchange(p)
    expired = code_for(c)

    Repo.update_all(from(g in OAuth.Grant, where: g.code_hash == ^:crypto.hash(:sha256, expired)),
      set: [code_expires_at: DateTime.add(DateTime.utc_now(:second), -1)]
    )

    assert {:error, "invalid_grant"} = OAuth.exchange(code_params(c.request, expired, c.verifier))
  end

  test "refresh rotates credentials atomically; reuse revokes the family", c do
    {:ok, tokens} = OAuth.exchange(code_params(c.request, code_for(c), c.verifier))

    p = %{
      "grant_type" => "refresh_token",
      "refresh_token" => tokens.refresh_token,
      "resource" => OAuth.resource(),
      "client_id" => "personal"
    }

    assert {:error, "invalid_grant"} = OAuth.exchange(Map.put(p, "client_id", "other"))
    assert {:ok, fresh} = OAuth.exchange(p)
    assert :error == OAuth.authenticate(tokens.access_token, OAuth.resource())
    assert {:ok, _} = OAuth.authenticate(fresh.access_token, OAuth.resource())
    assert {:error, "invalid_grant"} = OAuth.exchange(p)
    assert :error == OAuth.authenticate(fresh.access_token, OAuth.resource())

    assert {:error, "invalid_grant"} =
             OAuth.exchange(%{p | "refresh_token" => fresh.refresh_token})
  end

  test "a named guest connects one event with a one-use code; re-closing the door ends access",
       c do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "potluck",
        raw_code: "{}",
        owner_id: c.user.id,
        title: "Potluck",
        visibility: "link"
      })

    uuid = Ecto.UUID.generate()
    guest_id = "guest:" <> uuid
    signed = Auth.sign_guest(uuid)
    {:ok, p} = Participants.upsert(build.id, guest_id, %{"name" => "Ana"})

    pair = fn cred, token ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> cred)
      |> post("/api/v1/guest-assistants/pair", %{"event_id" => build.id, "share_token" => token})
    end

    assert pair.(guest_id, build.share_token).status == 403
    assert pair.(signed, "incorrect").status == 403
    assert %{"code" => code} = json_response(pair.(signed, build.share_token), 200)
    request = Map.put(c.request, "scope", "events:read events:participate events:publish")
    page_path = "/oauth/authorize?" <> URI.encode_query(request)
    ticket = get(build_conn(), page_path) |> app_request()
    login = get(build_conn(), "/oauth/guest-sign-in?" <> URI.encode_query(%{"request" => ticket}))
    assert html_response(login, 200) =~ "Guest connection code"
    assert field(login, "#mimi-guest", "data-return-to") == page_path

    connect = fn ->
      login
      |> recycle()
      |> put_req_header("x-csrf-token", field(login, "meta[name=csrf-token]", "content"))
      |> post("/oauth/guest-session", %{"code" => code})
    end

    consent = connect.() |> recycle() |> get(page_path)
    assert connect.().status == 400
    assert consent.resp_body =~ "Ana (guest of Potluck)"
    refute consent.resp_body =~ OAuth.scope_label("events:publish")

    allow =
      consent
      |> recycle()
      |> post("/oauth/authorize", %{
        "decision" => "allow",
        "request" => field(consent, "input[name=request]", "value"),
        "_csrf_token" => field(consent, "input[name=_csrf_token]", "value")
      })

    granted_code =
      redirected_to(allow)
      |> URI.parse()
      |> Map.fetch!(:query)
      |> URI.decode_query()
      |> Map.fetch!("code")

    {:ok, tokens} = OAuth.exchange(code_params(request, granted_code, c.verifier))
    assert {:ok, actor} = OAuth.authenticate(tokens.access_token, OAuth.resource())

    assert %{guest_id: ^guest_id, user_id: nil, scopes: ["events:read", "events:participate"]} =
             actor

    assert {actor.event_id, actor.participant_id} == {build.id, p.id}
    assert {:ok, ^actor} = OAuth.active_actor(actor.grant_id)

    assert [%{"client_id" => "personal"}] =
             build_conn()
             |> put_req_header("authorization", "Bearer " <> signed)
             |> get("/api/v1/connected-assistants?event_id=#{build.id}")
             |> json_response(200)
             |> Map.fetch!("assistants")

    Repo.update!(Ecto.Changeset.change(build, visibility: "private"))
    assert :error == OAuth.authenticate(tokens.access_token, OAuth.resource())
    assert :error == OAuth.active_actor(actor.grant_id)

    assert {:error, "invalid_grant"} =
             OAuth.exchange(%{
               "grant_type" => "refresh_token",
               "client_id" => "personal",
               "refresh_token" => tokens.refresh_token,
               "resource" => OAuth.resource()
             })
  end

  defp code_for(c) do
    {:ok, request} = OAuth.authorize_request(c.request)
    {:ok, code} = OAuth.approve(c.user.id, request)
    code
  end

  defp code_params(request, code, verifier),
    do: %{
      "grant_type" => "authorization_code",
      "client_id" => request["client_id"],
      "resource" => request["resource"],
      "redirect_uri" => request["redirect_uri"],
      "code" => code,
      "code_verifier" => verifier
    }

  defp app_request(conn) do
    uri = redirected_to(conn) |> URI.parse()
    assert uri.path == "/agent/sign-in"
    URI.decode_query(uri.query)["request"]
  end

  test "app sign-in is scoped to a live Mimi login and a validated agent return", %{user: user} do
    path = "/oauth/connections"
    request = get(build_conn(), path) |> app_request()
    csrf_conn = get(build_conn(), "/oauth/app-session")
    csrf = json_response(csrf_conn, 200)["csrf"]
    normal = Auth.issue_api_session(user)

    finish = fn ticket, token ->
      csrf_conn
      |> recycle()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-csrf-token", csrf)
      |> post("/oauth/app-session", %{"request" => ticket})
    end

    assert finish.("invalid", normal).status == 400
    assert finish.(request, "invalid").status == 401

    assert get(
             put_req_header(build_conn(), "origin", "https://elsewhere.example"),
             "/oauth/app-session"
           ).status == 403

    auth = finish.(request, normal)
    manage = auth |> recycle() |> get(path)
    assert html_response(manage, 200) =~ user.email

    switched =
      manage
      |> recycle()
      |> post("/oauth/switch", %{
        "return_to" => path,
        "_csrf_token" => field(manage, "input[name=_csrf_token]", "value")
      })

    assert redirected_to(switched) =~ "choose=true"
    assert {:ok, _} = Accounts.get_user_id_by_api_session(normal)
    Accounts.delete_api_session(normal)
    assert auth |> recycle() |> get(path) |> app_request()
  end

  test "the emailed code signs in to the same agent permission review", c do
    path = "/oauth/authorize?" <> URI.encode_query(c.request)
    ticket = get(build_conn(), path) |> app_request()

    %{"attempt_id" => attempt} =
      post(build_conn(), "/api/v1/auth/magic-link", %{"email" => c.user.email})
      |> json_response(200)

    assert_receive {:email, %{text_body: body}}
    [code] = Regex.run(~r/\b[0-9]{6}\b/, body)

    %{"token" => token} =
      post(build_conn(), "/api/v1/auth/verify-code", %{"attempt_id" => attempt, "code" => code})
      |> json_response(200)

    handshake = get(build_conn(), "/oauth/app-session")

    session =
      handshake
      |> recycle()
      |> put_req_header("x-csrf-token", json_response(handshake, 200)["csrf"])
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/oauth/app-session", %{"request" => ticket})

    assert json_response(session, 200)["return_to"] == path
    assert session |> recycle() |> get(path) |> html_response(200) =~ c.user.email

    next_path =
      "/oauth/authorize?" <> URI.encode_query(%{c.request | "state" => "another-request"})

    assert session |> recycle() |> get(next_path) |> app_request()
  end

  defp field(conn, selector, attr),
    do: conn.resp_body |> Floki.parse_document!() |> Floki.attribute(selector, attr) |> hd()
end
