defmodule AutogenesisWeb.FontController do
  @moduledoc """
  The fonts every event wears, from our own server (`Autogenesis.FontMirror`,
  UX-AUDIT-12 M5 step 2) – so a guest's device never asks Google for them.

    * `GET /fonts/a/:file` – the app's font files, `<sha256>.ttf`;
    * `GET /fonts/g/*path` – a file under Google's `/s/` (the web engine's
      fallback faces, the stylesheet's files);
    * `GET /fonts/css2?family=…` – the stylesheet the public page and its
      website embeds link.

  A font file never changes under its name, so it goes out cached for a year
  and readable from any page (`*`): the host's website embeds draw with them,
  and they carry nothing private. A visitor who makes us fetch too much in a
  minute is told to wait (429) – what we already keep is always served.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.FontMirror

  # Fetches a visitor may cause, per minute. Serving what we keep is free.
  # (Behind the edge every visitor may share one address, so this is set as
  # a ceiling on fetching, not a per-person allowance; the app falls back to
  # Google for a refused file.)
  @fetches_per_minute 300

  def file(conn, %{"file" => file}) do
    hash = String.replace_suffix(file, ".ttf", "")
    serve(conn, FontMirror.file(hash, allow_fetch: allowance(conn)), "font/ttf")
  end

  def gstatic(conn, %{"path" => parts}) when is_list(parts) do
    path = Enum.join(parts, "/")
    serve(conn, FontMirror.gstatic(path, allow_fetch: allowance(conn)), FontMirror.content_type(path))
  end

  def css(conn, _params) do
    case FontMirror.css(conn.query_string, AutogenesisWeb.Endpoint.url(), allow_fetch: allowance(conn)) do
      {:ok, css} ->
        conn
        |> put_resp_header("cache-control", "public, max-age=86400")
        |> put_resp_header("access-control-allow-origin", "*")
        |> put_resp_content_type("text/css")
        |> send_resp(200, css)

      other ->
        refuse(conn, other)
    end
  end

  defp serve(conn, {:ok, bytes}, type) do
    conn
    |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
    |> put_resp_header("access-control-allow-origin", "*")
    |> put_resp_header("content-type", type)
    |> send_resp(200, bytes)
  end

  defp serve(conn, other, _type), do: refuse(conn, other)

  defp refuse(conn, :busy), do: send_resp(conn, 429, "")
  defp refuse(conn, :not_found), do: send_resp(conn, 404, "")
  defp refuse(conn, _), do: send_resp(conn, 502, "")

  defp allowance(conn) do
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()
    fn -> Autogenesis.SpamGuard.allow?({:font_fetch, ip}, [{@fetches_per_minute, 60}]) end
  end
end
