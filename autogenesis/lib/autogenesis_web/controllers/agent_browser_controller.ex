defmodule AutogenesisWeb.AgentBrowserController do
  use AutogenesisWeb, :controller
  alias Autogenesis.AgentBrowser

  def redeem(conn, _) do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    with true <- AgentBrowser.browser_origin?(get_req_header(conn, "origin")),
         %{"token" => handle} <- conn.body_params,
         {:ok, session} <- AgentBrowser.redeem(handle) do
      json(conn, session)
    else
      _ ->
        conn
        |> put_status(401)
        |> json(%{error: "The app handoff has expired or was already used."})
    end
  end

  def status(conn, _) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, ctx} <- AgentBrowser.authenticate(token) do
      json(conn, %{expires_at: ctx.expires_at})
    else
      _ -> conn |> put_status(401) |> json(%{error: "This delegated session has ended."})
    end
  end

  def close(conn, _) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         do: AgentBrowser.end_session(token)

    conn |> put_resp_header("cache-control", "no-store") |> send_resp(204, "")
  end
end
