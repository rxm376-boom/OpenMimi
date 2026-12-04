defmodule AutogenesisWeb.MCPTransportTest do
  use ExUnit.Case
  import Phoenix.ConnTest
  import Plug.Conn
  alias Autogenesis.{Accounts, MCP.OAuth, MCP.Server, Repo}
  @endpoint AutogenesisWeb.Endpoint
  @redirect_uri "https://example.org/mimi/callback"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    old = Application.fetch_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      "test-agent" => %{"name" => "Test agent", "redirect_uris" => [@redirect_uri]}
    })

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:autogenesis, :mcp_oauth_clients, value)
        :error -> Application.delete_env(:autogenesis, :mcp_oauth_clients)
      end
    end)

    {:ok, user} =
      Accounts.register_user(%{email: "mcp-#{System.unique_integer([:positive])}@example.org"})

    %{user: user}
  end

  test "requests authenticate before parsing and untrusted browser origins cannot use a grant",
       c do
    challenge = get(build_conn(), "/mcp")
    assert challenge.status == 401
    assert hd(get_resp_header(challenge, "www-authenticate")) =~ ~s(scope="#{Enum.join(OAuth.scopes(), " ")}")

    rejection =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", "https://unknown.example")
      |> post("/mcp", "")

    assert rejection.status == 403
    limited = grant(c.user.id, "events:read")
    assert get(bearer(limited), "/mcp").status == 405

    assert (bearer(limited)
            |> put_req_header("content-type", "application/json")
            |> post("/mcp", "{")).status == 400

    assert (bearer(limited)
            |> put_req_header("content-type", "application/json")
            |> put_req_header("mcp-protocol-version", "unknown")
            |> post("/mcp", "{}")).status == 400

    denied = rpc(limited, "tools/call", %{"name" => "publish_draft", "arguments" => %{}})
    assert denied.status == 403
    assert hd(get_resp_header(denied, "www-authenticate")) =~ "events:publish"
  end

  test "protocol negotiation, discoverable tools, references and notification acknowledgement",
       c do
    token = grant(c.user.id, "events:read events:write", OAuth.resource() <> "?catalog=full")

    init =
      rpc(token, "initialize", %{
        "protocolVersion" => "2025-11-25",
        "capabilities" => %{},
        "clientInfo" => %{"name" => "fixture", "version" => "1"}
      })

    assert %{
             "result" => %{"protocolVersion" => "2025-11-25", "capabilities" => %{"tools" => %{}}}
           } = json_response(init, 200)

    assert rpc(token, "notifications/initialized", %{}, :notification).status == 202

    assert %{"result" => %{"tools" => catalog}} =
             rpc(token, "tools/list", %{}) |> json_response(200)

    names = Enum.map(catalog, & &1["name"])
    expected = for {name, scope} <- Server.scopes(), scope in [:public_reference, "events:read", "events:write"], do: name
    assert Enum.sort(names) == Enum.sort(Enum.filter(expected, &Autogenesis.MCP.TaskTools.core?/1))
    assert %{"result" => %{"tools" => full}} =
      rpc(token, "tools/list", %{"_meta" => %{"mimi/catalog" => "full"}}) |> json_response(200)
    assert Enum.sort(Enum.map(full, & &1["name"])) == Enum.sort(expected)
    assert %{"result" => %{"tools" => ^full}} =
             rpc(token, "tools/list", %{}, 2, "/mcp?catalog=full") |> json_response(200)
    %{ "tools" => hosting } = call(token, "discover_tools", %{"task" => "hosting"})
    assert Enum.any?(hosting, &(&1["name"] == "get_event_settings"))
    refute Enum.any?(hosting, &(&1["name"] == "review_submission"))
    assert call(token, "use_tool", %{"name" => "get_reference", "arguments" => %{"id" => "edit:patch_node"}}) ==
      call(token, "get_reference", %{"id" => "edit:patch_node"})
    denied = rpc(token, "tools/call", %{"name" => "use_tool", "arguments" => %{"name" => "review_submission", "arguments" => %{}}})
    assert denied.status == 403
    assert hd(get_resp_header(denied, "www-authenticate")) =~ "events:moderate"
    refute "review_submission" in names
    edit = Enum.find(catalog, &(&1["name"] == "edit_draft"))
    operation = get_in(edit, ~w(inputSchema properties operations items))
    assert "replace_surface" in operation["properties"]["op"]["enum"]

    assert %{"result" => %{"contents" => [%{"text" => literal}]}} =
             rpc(token, "resources/read", %{"uri" => "mimi://reference/v1/tool/edit_draft"})
             |> json_response(200)

    assert literal =~ "oneOf"
    assert literal =~ "anchor_nid"

    assert %{"result" => %{"contents" => [%{"text" => doc}]}} =
             rpc(token, "resources/read", %{"uri" => "mimi://reference/v1/guide/orientation"})
             |> json_response(200)

    assert {:ok, _} = Jason.decode(doc)
  end

  test "draft revision is the same in MCP and the signed-in Flutter review", c do
    token = grant(c.user.id, "events:read events:create events:write events:publish")

    draft =
      call(token, "create_draft", %{
        "title" => "Neighborhood supper",
        "idempotency_key" => "supper"
      })

    args = %{
      "draft_id" => draft["draft_id"],
      "base_revision" => draft["revision"],
      "operations" => [%{"op" => "set_title", "title" => "Saturday supper"}],
      "idempotency_key" => "title"
    }

    changed = call(token, "edit_draft", args)
    assert call(token, "edit_draft", args) == changed

    url = "/api/v1/agent/drafts/#{draft["draft_id"]}/preview?revision="
    host_session = Accounts.create_api_session(c.user)
    assert get(bearer(host_session), url <> to_string(draft["revision"])).status == 409

    assert %{"title" => "Saturday supper", "read_only" => true} =
             get(bearer(host_session), url <> to_string(changed["revision"]))
             |> json_response(200)

    event =
      call(token, "publish_draft", %{
        "draft_id" => draft["draft_id"],
        "base_revision" => changed["revision"],
        "idempotency_key" => "publish"
      })

    assert event["visibility"] == "private"
    assert event["event_id"] > 0

    assert get_in(call(token, "get_event", %{"event_id" => event["event_id"]}), ["facts", "title"]) ==
             "Saturday supper"
  end

  test "a host can approve an agent-prepared draft from their own app session after disconnect", c do
    grant = grant(c.user.id, "events:read events:create events:write")
    draft = call(grant, "create_draft", %{"title" => "Saturday plans", "idempotency_key" => "prepare"})
    assert OAuth.revoke(grant, "test-agent") == :ok

    payload = %{"arguments" => %{
      "draft_id" => draft["draft_id"], "base_revision" => draft["revision"],
      "idempotency_key" => "native-approval", "confirmed_impacts" => []
    }}
    path = "/api/v1/page-documents/publish_draft"
    assert post(build_conn(), path, payload).status == 401
    {:ok, stranger} = Accounts.register_user(%{email: "other-#{Ecto.UUID.generate()}@example.org"})
    assert post(bearer(Accounts.create_api_session(stranger)), path, payload).status == 404

    host = Accounts.create_api_session(c.user)
    assert %{"visibility" => "private", "event_id" => id} = post(bearer(host), path, payload) |> json_response(200)
    assert %{"event_id" => ^id} = post(bearer(host), path, payload) |> json_response(200)
  end

  test "an inbox OAuth grant reads and acknowledges the account's native delivery over HTTP", %{user: user} do
    delivery =
      %Autogenesis.Notifications.Delivery{}
      |> Autogenesis.Notifications.Delivery.insert_changeset(%{
        user_id: user.id,
        message: "The auction has ended.",
        inserted_at: DateTime.utc_now()
      })
      |> Repo.insert!()

    read_token = grant(user.id, "notifications:read")
    inbox = rpc(read_token, "tools/call", %{"name" => "list_notifications"}) |> json_response(200)
    assert [%{"notification_id" => id, "message" => "The auction has ended.", "read_at" => nil}] =
             inbox["result"]["structuredContent"]["notifications"]

    assert id == delivery.id

    mark = %{
      "name" => "mark_notifications_read",
      "arguments" => %{"notification_id" => id, "idempotency_key" => "ack-http"}
    }

    assert rpc(read_token, "tools/call", mark).status == 403

    linked = grant(user.id, "notifications:read notifications:write")
    acknowledged = rpc(linked, "tools/call", mark) |> json_response(200)
    assert %{
             "isError" => false,
             "structuredContent" => %{"unread_count" => 0, "receipt_id" => receipt}
           } = acknowledged["result"]

    assert is_integer(receipt)
    assert {:ok, %{read_at: %DateTime{}}} = Autogenesis.Notifications.get_delivery(id, user.id)
  end

  defp grant(user_id, scope, resource \\ OAuth.resource()) do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

    args = %{
      "client_id" => "test-agent",
      "redirect_uri" => @redirect_uri,
      "resource" => resource,
      "scope" => scope,
      "response_type" => "code",
      "code_challenge_method" => "S256",
      "code_challenge" => challenge,
      "state" => "state"
    }

    {:ok, req} = OAuth.authorize_request(args)
    {:ok, code} = OAuth.approve(user_id, req)

    %{"access_token" => token} =
      post(build_conn(), "/oauth/token", %{
        "client_id" => "test-agent",
        "redirect_uri" => @redirect_uri,
        "grant_type" => "authorization_code",
        "code" => code,
        "code_verifier" => verifier,
        "resource" => resource
      })
      |> json_response(200)

    token
  end

  defp bearer(token), do: build_conn() |> put_req_header("authorization", "Bearer " <> token)

  defp rpc(token, method, params, id \\ 1, endpoint \\ "/mcp") do
    request = %{"jsonrpc" => "2.0", "method" => method, "params" => params}
    request = if id == :notification, do: request, else: Map.put(request, "id", id)

    bearer(token)
    |> put_req_header("content-type", "application/json")
    |> post(endpoint, Jason.encode!(request))
  end

  defp call(token, name, args) do
    reply = rpc(token, "tools/call", %{"name" => name, "arguments" => args}) |> json_response(200)
    assert %{"result" => %{"isError" => false, "structuredContent" => value}} = reply
    value
  end
end
