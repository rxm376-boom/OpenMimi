defmodule AutogenesisWeb.JoinController do
  @moduledoc """
  CALLS-PLAN §2 — `/j/<build id>-<code>`, a guest's own way into the call.

  In the :interstitial pipeline, for the reason the unsubscribe and decision
  links are: mail scanners open every link in an email before a person does.
  The GET is a page that changes nothing and does not contain the call's
  address; only the POST from it records the join (`JoinLinks.tap/3`) and
  redirects to the call.

  NOBODY IS ASKED WHO THEY ARE (owner, Sep 26 2026). The page's script
  submits the POST at once (a scanner runs no script, so it records nothing).
  A long-lived browser-id cookie (`mimi_jb`) lets `JoinLinks.tap/3` count only
  the browser that first claimed this person's link; `me=1` (the app's join
  card, from the person's own event) rides the POST and counts as them.

  A tap that may not pass — removed, banned, turned away, or no link any more —
  lands on the event itself, which says what is going on in its own words.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{JoinLinks, Sandbox}

  def show(conn, %{"code" => segment}) do
    case lookup(segment) do
      {:ok, build, _code} ->
        Autogenesis.Funnel.track("join_page_opened", %{build_id: build.id, props: %{"from_app" => conn.params["me"] == "1"}})
        respond(conn, 200, opening(build, segment, conn.params["me"] == "1"))

      :error ->
        respond(conn, 404, page("Link not found", "Check the link, or open the event in Mimi."))
    end
  end

  def go(conn, %{"code" => segment} = params) do
    case lookup(segment) do
      {:ok, build, code} ->
        conn = fetch_cookies(conn)
        browser = conn.req_cookies["mimi_jb"] || random_id()

        case JoinLinks.tap(build, code, browser: browser, known: params["me"] == "1") do
          {:ok, target, _result} ->
            conn
            |> put_resp_cookie("mimi_jb", browser,
              max_age: 2 * 365 * 86_400,
              same_site: "Lax",
              http_only: true,
              secure: conn.scheme == :https
            )
            |> redirect(external: target)

          {:error, _why} -> redirect(conn, external: event_address(build))
        end

      :error ->
        Autogenesis.Funnel.track("join_refused", %{props: %{"reason" => "unreadable"}})
        respond(conn, 404, page("Link not found", "Check the link, or open the event in Mimi."))
    end
  end

  defp event_address(build) do
    case Autogenesis.Addresses.url_for(build) do
      url when is_binary(url) and url != "" -> url
      _ -> Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
    end
  end

  defp lookup(segment) do
    with {:ok, build_id, code} <- JoinLinks.parse(segment),
         %{} = build <- Sandbox.get_build(build_id) do
      {:ok, build, code}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp opening(build, segment, from_app?) do
    service = JoinLinks.service_name(Map.get(build, :join_url))
    button = if service == "", do: "Join the call", else: "Join on #{service}"
    me = if from_app?, do: ~s(<input type="hidden" name="me" value="1" />), else: ""

    shell(
      esc(Map.get(build, :title) || "Your event"),
      """
      <p style="font-size:15px;color:#52525b;margin:0 0 20px;">Opening the call…</p>
      <form id="go" method="post" action="/j/#{esc(segment)}">
        #{me}
        <button type="submit" style="background:#18181b;color:#fff;border:0;width:100%;padding:12px 16px;border-radius:10px;font-size:15px;font-weight:600;cursor:pointer;">#{esc(button)}</button>
      </form>
      <script>document.getElementById('go').submit();</script>
      """
    )
  end

  defp random_id, do: :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

  defp respond(conn, status, body) do
    conn
    |> put_resp_content_type("text/html")
    # The page is per person; nothing in between may keep it.
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("x-robots-tag", "noindex")
    |> send_resp(status, body)
  end

  defp esc(s), do: s |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp page(heading, message),
    do: shell(esc(heading), ~s(<p style="font-size:15px;color:#52525b;margin:0;">#{esc(message)}</p>))

  defp shell(heading, inner) do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <meta name="robots" content="noindex" />
        <title>#{heading} · Mimi</title>
      </head>
      <body style="margin:0;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;">
        <div style="max-width:420px;margin:60px auto;background:#fff;border-radius:16px;padding:36px;text-align:center;box-shadow:0 1px 4px rgba(0,0,0,0.06);">
          <div style="font-size:30px;font-weight:900;font-style:italic;color:#87CEEB;">Mimi</div>
          <h1 style="font-size:20px;color:#18181b;margin:20px 0 8px;">#{heading}</h1>
          #{inner}
        </div>
      </body>
    </html>
    """
  end
end
