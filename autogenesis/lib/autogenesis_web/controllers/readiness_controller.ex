defmodule AutogenesisWeb.ReadinessController do
  use AutogenesisWeb, :controller

  def show(conn, _params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case Autogenesis.Repo.query("SELECT 1", [], timeout: 2_000) do
      {:ok, _} -> send_resp(conn, 200, "ready")
      {:error, _} -> send_resp(conn, 503, "unavailable")
    end
  end
end
