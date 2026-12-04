defmodule AutogenesisWeb.BodyCache do
  @moduledoc """
  Plug.Parsers body reader that stashes the RAW request body in
  `conn.assigns.raw_body` for webhook signature verification (Svix/Resend signs
  the exact bytes; the parsed-and-re-encoded JSON would not verify). Applied to
  webhook paths only — everything else reads the body exactly as before.
  """

  def read_body(%Plug.Conn{request_path: "/webhooks/" <> _} = conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        {:ok, body, Plug.Conn.assign(conn, :raw_body, body)}

      {:more, body, conn} ->
        # Oversized webhook body: keep behavior identical to the default reader;
        # signature verification will simply fail (refused), which is correct.
        {:more, body, conn}

      other ->
        other
    end
  end

  def read_body(conn, opts), do: Plug.Conn.read_body(conn, opts)
end
