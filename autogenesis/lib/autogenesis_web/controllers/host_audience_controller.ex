defmodule AutogenesisWeb.HostAudienceController do
  @moduledoc """
  UX-AUDIT-6 H1 – the three web doors of `Autogenesis.HostAudience`:

    * `POST /p/:handle/follow` – the public page's "Hear about <host>'s new
      events". Sends a confirmation and says "check your inbox" WHATEVER
      happened, so the form never tells a stranger whether an address was
      already on a host's list. Rate-limited per address of the visitor and
      per host.
    * `GET|POST /hf/:token` – confirm that sign-up. GET asks, POST acts
      (mail scanners open every link – the unsubscribe pages' rule).
    * `GET|POST /h/:token` – "Stop hearing from <host>", from any invitation or
      follower email. Same GET-asks / POST-acts rule, and a mail client's
      one-click unsubscribe (RFC 8058) is a POST that lands here too.

  In the `:interstitial` pipeline for the unsubscribe pages' reason: the
  signed token IS the credential, and a one-click POST cannot carry CSRF.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{HostAudience, PublicPage}

  # ── the public page's form ─────────────────────────────────────────────────

  def follow_submit(conn, %{"handle" => handle} = params) do
    email = params["email"] |> to_string() |> String.trim()
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    with {:ok, user, _} <- PublicPage.host(handle),
         true <- Autogenesis.CsvIngest.email?(email),
         true <- Autogenesis.SpamGuard.allow?({:follow_ip, ip}, [{10, 3_600}]),
         true <- Autogenesis.SpamGuard.allow?({:follow_host, user.id}, [{300, 86_400}]) do
      HostAudience.request_follow(user.id, email)

      Autogenesis.Funnel.track("host_followed", %{
        user_id: user.id,
        platform: "web",
        props: %{"door" => "public_page", "confirmed" => false}
      })
    end

    respond(conn, page("Check your inbox", "If that address is yours, there's an email waiting – tap it and you'll hear when there's something new."))
  rescue
    _ -> respond(conn, page("Check your inbox", "If that address is yours, there's an email waiting."))
  end

  # ── confirming a sign-up ───────────────────────────────────────────────────

  def confirm(conn, %{"token" => token}) do
    respond(conn, choice_page("Hear about new events?", "Tap to confirm – you can stop any time from the bottom of any email.", "/hf/#{token}", "Yes, tell me"))
  end

  def confirm_submit(conn, %{"token" => token}) do
    body =
      case HostAudience.confirm(token) do
        {:ok, row} -> page("You're in", "You'll hear when #{HostAudience.host_name(row.host_id)} has something new.", back_links(row))
        _ -> expired()
      end

    respond(conn, body)
  end

  # ── stopping ───────────────────────────────────────────────────────────────

  def stop(conn, %{"token" => token}) do
    body =
      case HostAudience.read_stop(token) do
        {:ok, [host_id, _email]} ->
          host = HostAudience.host_name(host_id)

          choice_page(
            "Stop hearing from #{host}?",
            "No more invitations or news from any of #{host}'s events. Events you're already on keep telling you about changes of plan.",
            "/h/#{token}",
            "Stop hearing from #{host}"
          )

        _ ->
          expired()
      end

    respond(conn, body)
  end

  def stop_submit(conn, %{"token" => token} = params) do
    body =
      case HostAudience.read_stop(token) do
        {:ok, [host_id, email]} ->
          door = if Map.has_key?(params, "List-Unsubscribe"), do: "one_click", else: "email"
          HostAudience.stop(host_id, email, door)
          host = HostAudience.host_name(host_id)
          page("Done", "You won't get invitations or news from #{host} any more.")

        _ ->
          expired()
      end

    respond(conn, body)
  end

  # ── the page ───────────────────────────────────────────────────────────────

  defp respond(conn, body) do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, body)
  end

  defp expired, do: page("Link expired", "This link is no longer valid.")

  defp esc(s), do: s |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp choice_page(heading, message, action, label) do
    shell(esc(heading), """
    <p style="font-size:15px;color:#52525b;margin:0 0 8px;">#{esc(message)}</p>
    <form method="post" action="#{esc(action)}" style="margin:12px 0 0;">
      <button type="submit" style="background:#18181b;color:#fff;border:0;width:100%;padding:12px 16px;border-radius:10px;font-size:15px;font-weight:600;cursor:pointer;">#{esc(label)}</button>
    </form>
    """)
  end

  defp page(heading, message, links \\ []),
    do: shell(esc(heading), ~s(<p style="font-size:15px;color:#52525b;margin:0;">#{esc(message)}</p>) <> link_buttons(links))

  # A WAY BACK (walk, Journey 15): "You're in" was a dead end – no link to the
  # event the guest followed from, nor to the host. The event when the row
  # remembers it and it still has a link; the host's page when it is on.
  defp back_links(row) do
    event =
      with id when is_integer(id) <- row.source_build_id,
           %{cancelled_at: nil} = build <- Autogenesis.Repo.get(Autogenesis.Sandbox.Build, id),
           url when is_binary(url) and url != "" <- Autogenesis.Addresses.url_for(build) do
        [{"Back to #{build.title || "the event"}", url}]
      else
        _ -> []
      end

    host =
      with true <- PublicPage.on?(row.host_id),
           handle when is_binary(handle) <- Autogenesis.Addresses.handle_for(row.host_id),
           url when url != "" <- Autogenesis.Addresses.page_url(handle) do
        [{"See #{HostAudience.host_name(row.host_id)}'s events", url}]
      else
        _ -> []
      end

    event ++ host
  rescue
    _ -> []
  end

  defp link_buttons([]), do: ""

  defp link_buttons(links) do
    Enum.map_join(links, "", fn {label, url} ->
      ~s(<a href="#{esc(url)}" style="display:block;margin:12px 0 0;background:#18181b;color:#fff;text-decoration:none;padding:12px 16px;border-radius:10px;font-size:15px;font-weight:600;">#{esc(label)}</a>)
    end)
  end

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
        <div style="max-width:420px;margin:80px auto;background:#fff;border-radius:16px;padding:40px;text-align:center;box-shadow:0 1px 4px rgba(0,0,0,0.06);">
          <div style="font-size:30px;font-weight:900;font-style:italic;color:#87CEEB;">Mimi</div>
          <h1 style="font-size:20px;color:#18181b;margin:20px 0 8px;">#{heading}</h1>
          #{inner}
        </div>
      </body>
    </html>
    """
  end
end
