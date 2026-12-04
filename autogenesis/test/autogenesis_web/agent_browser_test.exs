defmodule AutogenesisWeb.AgentBrowserTest do
  use ExUnit.Case
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  alias Autogenesis.{Accounts, AgentBrowser, Auth, Repo, Sandbox}
  alias Autogenesis.MCP.{OAuth, Server}
  alias AutogenesisWeb.{AgentBrowserSocket, UserSocket}
  @endpoint AutogenesisWeb.Endpoint
  @path "/api/v1/auth/agent-session"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    previous = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      "companion" => %{
        "name" => "Trusted personal agent",
        "redirect_uris" => ["https://agent.example.org/return"]
      }
    })

    on_exit(fn ->
      if previous,
        do: Application.put_env(:autogenesis, :mcp_oauth_clients, previous),
        else: Application.delete_env(:autogenesis, :mcp_oauth_clients)
    end)

    {:ok, user} = Accounts.register_user(%{email: "#{Ecto.UUID.generate()}@example.org"})
    {:ok, other} = Accounts.register_user(%{email: "#{Ecto.UUID.generate()}@example.org"})

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: user.id,
        title: "Workshop",
        prompt: "Workshop",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{"project_supply":"Paper"}})
      })

    %{owner: user, other: other, build: build, actor: grant(user.id, ["account:act"])}
  end

  defp grant(user, scopes) do
    now = DateTime.utc_now(:second)

    g =
      Repo.insert!(%OAuth.Grant{
        client_id: "companion",
        user_id: user,
        scopes: scopes,
        resource: OAuth.resource(),
        redirect_uri: "https://agent.example.org/return",
        challenge: "test",
        code_expires_at: now,
        access_hash: :crypto.strong_rand_bytes(32),
        access_expires_at: DateTime.add(now, 600),
        expires_at: DateTime.add(now, 3600)
      })

    {:ok, actor} = OAuth.active_actor(g.id)
    actor
  end

  defp launch(actor, args \\ %{}) do
    assert {:ok, %{"url" => url}} = AgentBrowser.call("open_mimi_app", args, actor)
    uri = URI.parse(url)
    assert is_nil(uri.query)
    %{"agent_session" => handle} = URI.decode_query(uri.fragment)
    handle
  end

  defp credential(actor) do
    assert {:ok, %{"token" => token}} = actor |> launch() |> AgentBrowser.redeem()
    token
  end

  defp bearer(token), do: put_req_header(build_conn(), "authorization", "Bearer " <> token)

  defp connect(token) do
    AgentBrowserSocket.connect(%{
      params: %{"vsn" => "2.0.0"},
      endpoint: @endpoint,
      transport: :websocket,
      options: [serializer: [{Phoenix.Socket.V2.JSONSerializer, "~> 2.0.0"}]],
      connect_info: %{auth_token: token}
    })
  end

  defp push_frame(state, topic, event, args, ref) do
    AgentBrowserSocket.handle_in(
      {Jason.encode!(["1", ref, topic, event, args]), [opcode: :text]},
      state
    )
  end

  test "launch is opt-in, verified against the real grant; guest and narrow actors cannot widen it",
       c do
    read = grant(c.owner.id, ["events:read"])

    request = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => "open_mimi_app", "arguments" => %{}}
    }

    assert {:forbidden, "account:act"} = Server.handle(request, read)

    assert {:reply, %{result: %{isError: false, structuredContent: %{"url" => _}}}} =
             Server.handle(request, c.actor)

    assert {:error, "insufficient_scope", _} =
             AgentBrowser.call("open_mimi_app", %{}, %{read | scopes: ["account:act"]})

    assert {:error, "insufficient_scope", _} =
             AgentBrowser.call("open_mimi_app", %{}, %{c.actor | user_id: c.other.id})

    assert {:error, "insufficient_scope", _} =
             AgentBrowser.call("open_mimi_app", %{}, %{c.actor | user_id: nil})

    assert {:error, "invalid_arguments", _} =
             AgentBrowser.call(
               "open_mimi_app",
               %{"return_to" => "https://other.example"},
               c.actor
             )
  end

  test "event targets preserve admission and launch credentials expire without creating a session",
       c do
    {:ok, _} = Sandbox.set_visibility(c.build.id, "private", c.owner.id)
    outsider = grant(c.other.id, ["account:act"])

    assert {:error, "event_unavailable", _} =
             AgentBrowser.call("open_mimi_app", %{"event_id" => c.build.id}, outsider)

    handle = launch(c.actor, %{"event_id" => c.build.id})
    past = DateTime.add(DateTime.utc_now(:second), -1)

    Repo.update_all(from(s in AgentBrowser, where: s.grant_id == ^c.actor.grant_id),
      set: [launch_expires_at: past]
    )

    assert :error = AgentBrowser.redeem(handle)

    refute Repo.exists?(
             from(s in AgentBrowser,
               where: s.grant_id == ^c.actor.grant_id and not is_nil(s.session_hash)
             )
           )
  end

  test "removing the full account scope from the registered client closes its existing delegated session",
       c do
    token = credential(c.actor)
    {:ok, ctx} = AgentBrowser.authenticate(token)
    clients = Application.fetch_env!(:autogenesis, :mcp_oauth_clients)

    Application.put_env(
      :autogenesis,
      :mcp_oauth_clients,
      put_in(clients, ["companion", "scopes"], ["events:read"])
    )

    refute AgentBrowser.live?(ctx)
    assert :error = AgentBrowser.authenticate(token)
  end

  test "fragment handoff is short-lived, POST-body-only, same app origin, single-use and targets an authorized event",
       c do
    handle = launch(c.actor, %{"event_id" => c.build.id})
    assert json_response(post(build_conn(), @path <> "?token=" <> handle, %{}), 401)

    assert json_response(
             put_req_header(build_conn(), "origin", "https://other.example")
             |> post(@path, %{"token" => handle}),
             401
           )

    conn = post(build_conn(), @path, %{"token" => handle})
    assert ["no-store"] == get_resp_header(conn, "cache-control")

    assert %{"token" => "mab_" <> _ = token, "user_id" => uid, "app_path" => path} =
             json_response(conn, 200)

    assert uid == c.owner.id and path == "/e/#{c.build.id}"
    assert :error = AgentBrowser.redeem(handle)
    assert json_response(bearer(token) |> get(@path), 200)["expires_at"]
    assert {:ok, ^uid} = Auth.verify_app_bearer(token)
    assert :error = Auth.verify_token(token)
    assert :error = Accounts.get_user_id_by_api_session(token)
    assert json_response(bearer(token) |> post("/api/v1/auth/socket-token", %{}), 401)
    assert json_response(bearer(token) |> get("/api/v1/connected-assistants"), 401)
    assert :error = UserSocket.connect(%{"token" => token}, %Phoenix.Socket{}, %{})
    assert :error = AgentBrowserSocket.connect(%{"token" => token}, %Phoenix.Socket{}, %{})

    assert :error =
             AgentBrowserSocket.connect(%{}, %Phoenix.Socket{}, %{
               auth_token: Accounts.create_api_session(c.owner)
             })

    assert response(bearer(token) |> delete(@path), 204) == ""
    assert :error = Auth.verify_app_bearer(token)
  end

  test "revocation blocks later handoffs, HTTP, live input, output and idle sockets", c do
    handle = launch(c.actor)
    token = credential(c.actor)
    assert {:ok, raw} = connect(token)
    assert {:ok, state} = AgentBrowserSocket.init(raw)
    assert {:ok, _} = AgentBrowserSocket.handle_info(:check_agent_browser, state)
    :ok = OAuth.disconnect(c.owner.id, c.actor.client_id)
    assert :error = AgentBrowser.redeem(handle)
    assert json_response(bearer(token) |> get(@path), 401)
    assert :error = connect(token)
    assert {:stop, _, _} = AgentBrowserSocket.handle_info(:check_agent_browser, state)
    assert {:stop, _, _} = AgentBrowserSocket.handle_info({:socket_push, :text, "private"}, state)
    assert {:stop, _, _} = push_frame(state, "phoenix", "heartbeat", %{}, "1")
  end

  test "in-flight browser credentials follow grant scope changes and their own hard expiration",
       c do
    token = credential(c.actor)
    {:ok, ctx} = AgentBrowser.authenticate(token)

    Repo.update_all(from(s in AgentBrowser, where: s.id == ^ctx.id),
      set: [expires_at: DateTime.add(DateTime.utc_now(:second), -1)]
    )

    assert :error = AgentBrowser.authenticate(token)
    refute AgentBrowser.live?(ctx)
    token = credential(c.actor)
    {:ok, ctx} = AgentBrowser.authenticate(token)

    Repo.update_all(from(g in OAuth.Grant, where: g.id == ^c.actor.grant_id),
      set: [scopes: ["events:read"]]
    )

    assert :error = AgentBrowser.authenticate(token)
    refute AgentBrowser.live?(ctx)
  end

  test "a delegated transport performs a custom host field edit on the actual event channel; credential changes still require direct sign-in",
       c do
    token = credential(c.actor)
    {:ok, raw} = connect(token)
    {:ok, state} = AgentBrowserSocket.init(raw)
    topic = "build:#{c.build.id}"
    assert {:reply, :ok, _, joined} = push_frame(state, topic, "phx_join", %{}, "1")

    assert {:ok, _} =
             push_frame(
               joined,
               topic,
               "update_owner_field",
               %{"key" => "project_supply", "value" => "Recycled paper"},
               "2"
             )

    reply = await_reply("2")
    assert reply["status"] == "ok"
    assert reply["response"]["state"]["project_supply"] == "Recycled paper"

    assert AutogenesisWeb.BuildChannel.Writes.read_app_state(c.build.id, "internal")[
             "project_supply"
           ] == "Recycled paper"

    user_topic = "user:#{c.owner.id}"
    assert {:reply, :ok, _, user_joined} = push_frame(joined, user_topic, "phx_join", %{}, "3")

    assert {:ok, _} =
             push_frame(
               user_joined,
               user_topic,
               "change_password",
               %{"new_password" => "not-permitted"},
               "4"
             )

    reply = await_reply("4")
    assert reply["status"] == "error"
    assert reply["response"]["code"] == "account_verification_required"
    assert is_nil(Accounts.get_user(c.owner.id).hashed_password)
  end

  defp await_reply(id) do
    receive do
      {:socket_push, :text, event} ->
        case Jason.decode!(IO.iodata_to_binary(event)) do
          [_, ^id, _, "phx_reply", payload] -> payload
          _ -> await_reply(id)
        end
    after
      3000 -> flunk("Native channel did not reply")
    end
  end
end
