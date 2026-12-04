defmodule AutogenesisWeb.MCPTransport do
  @moduledoc """
  Streamable HTTP with JSON responses and no persistent transport session.
  Called before the ordinary Phoenix body parser so malformed or oversized
  JSON gets a bounded protocol response and authentication precedes parsing.
  """
  @behaviour Plug
  import Plug.Conn
  alias Autogenesis.MCP.{OAuth, Server}
  alias AutogenesisWeb.MCPBearer

  @max_bytes 2_000_000
  def init(opts), do: opts

  def call(%{request_path: "/mcp"} = conn, _) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case get_req_header(conn, "origin") do
      [] ->
        dispatch_http(conn)

      [origin] ->
        if origin in allowed_origins() do
          conn
          |> put_resp_header("access-control-allow-origin", origin)
          |> put_resp_header("vary", "Origin")
          |> put_resp_header(
            "access-control-expose-headers",
            "WWW-Authenticate, MCP-Protocol-Version"
          )
          |> dispatch_http()
        else
          reject(conn, 403, "Untrusted origin")
        end

      _ ->
        reject(conn, 403, "Invalid origin")
    end
  end

  def call(conn, _), do: conn

  defp allowed_origins do
    configured = System.get_env("MCP_ALLOWED_ORIGINS", "") |> String.split(",", trim: true)
    app = URI.parse(OAuth.resource()) |> Map.merge(%{path: nil, query: nil, fragment: nil})
    [URI.to_string(app) | Enum.map(configured, &String.trim/1)]
  end

  defp dispatch_http(%{method: "OPTIONS"} = conn) do
    conn
    |> put_resp_header("access-control-allow-methods", "POST, OPTIONS")
    |> put_resp_header(
      "access-control-allow-headers",
      "Authorization, Content-Type, Accept, MCP-Protocol-Version"
    )
    |> send_resp(204, "")
    |> halt()
  end

  defp dispatch_http(conn) do
    conn = MCPBearer.call(conn, [])

    cond do
      conn.halted ->
        conn

      conn.method != "POST" ->
        conn |> put_resp_header("allow", "POST, OPTIONS") |> reject(405, "Use POST")

      get_req_header(conn, "mcp-protocol-version") -- Server.supported_versions() != [] ->
        reject(conn, 400, "Unsupported MCP protocol version")

      not json_body?(conn) ->
        reject(conn, 415, "Expected application/json")

      true ->
        receive_message(conn)
    end
  end

  defp json_body?(conn) do
    case get_req_header(conn, "content-type") do
      [header] ->
        header |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase() ==
          "application/json"

      _ ->
        false
    end
  end

  defp receive_message(conn) do
    case read_body(conn, length: @max_bytes, read_length: 64_000, read_timeout: 10_000) do
      {:ok, bytes, conn} when byte_size(bytes) <= @max_bytes ->
        case Jason.decode(bytes) do
          {:ok, message} ->
            conn = fetch_query_params(conn)
            actor = Map.put(conn.assigns.mcp_actor, :full_catalog, conn.query_params["catalog"] == "full")
            respond(conn, Server.handle(message, actor))
          {:error, _} -> rpc_error(conn, 400, -32700, "Malformed JSON")
        end

      {:ok, _, conn} ->
        reject(conn, 413, "MCP request is too large")

      {:more, _, conn} ->
        reject(conn, 413, "MCP request is too large")

      {:error, _} ->
        reject(conn, 400, "Could not read request")
    end
  end

  defp respond(conn, :accepted), do: conn |> send_resp(202, "") |> halt()
  defp respond(conn, {:reply, body}), do: json(conn, 200, body)
  defp respond(conn, {:forbidden, :unavailable}), do: reject(conn, 403, "Tool unavailable")

  defp respond(conn, {:forbidden, scope}) do
    conn
    |> put_resp_header(
      "www-authenticate",
      ~s(Bearer error="insufficient_scope", scope="#{scope}", resource_metadata="#{OAuth.metadata_url()}")
    )
    |> reject(403, "Additional permission required")
  end

  defp reject(conn, status, message), do: json(conn, status, %{error: message})

  defp rpc_error(conn, status, code, message),
    do: json(conn, status, %{jsonrpc: "2.0", id: nil, error: %{code: code, message: message}})

  defp json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
    |> halt()
  end
end
