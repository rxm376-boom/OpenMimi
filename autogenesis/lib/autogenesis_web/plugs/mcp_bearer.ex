defmodule AutogenesisWeb.MCPBearer do
  @moduledoc "Resolves delegated MCP credentials. First-party sessions use separate token stores."
  import Plug.Conn
  alias Autogenesis.MCP.OAuth

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, actor} <- OAuth.authenticate(token, OAuth.resource()) do
      assign(conn, :mcp_actor, actor)
    else
      _ ->
        conn
        |> put_resp_header(
          "www-authenticate",
          ~s(Bearer resource_metadata="#{OAuth.metadata_url()}", scope="#{Enum.join(OAuth.scopes(), " ")}")
        )
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{error: "unauthorized"}))
        |> halt()
    end
  end
end
