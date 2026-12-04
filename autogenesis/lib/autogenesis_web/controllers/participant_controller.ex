defmodule AutogenesisWeb.ParticipantController do
  use AutogenesisWeb, :controller

  @moduledoc """
  Public email-unsubscribe endpoints (CAN-SPAM/CASL): `/u/:token` for
  account-less participants, `/eu/:token` for account holders' alert emails.
  The token is signed and names the person, so no login is needed and a link
  works indefinitely.

  UX-AUDIT M9 — ASK FIRST, THEN ACT, AND OFFER THE NARROW DOOR.

    * GET renders a CHOICE and changes nothing. It used to unsubscribe on the
      GET itself, so a mail scanner that opens every link in a message could
      silently unsubscribe a guest — and a guest escaping a busy chat could
      only stop EVERYTHING, which also stopped "it's tomorrow at 7".
    * POST acts: "just this event's chat" or "all of it". A mail client's
      one-click unsubscribe (RFC 8058, the `List-Unsubscribe-Post` header) is a
      POST too, and takes the narrowest reading of the link it came from.

  Every page renders the same whatever the token, so a bad or expired one
  never tells anybody whether it was ever valid.
  """

  alias Autogenesis.{ChatDelivery, Participants, Sandbox}

  # ── /u/:token — a guest with no account ────────────────────────────────────

  def unsubscribe(conn, %{"token" => token} = params) do
    body =
      case Participants.read_unsubscribe(token) do
        {:ok, p} ->
          chat_first? = params["c"] == "chat"
          title = event_title(p.build_id)

          choice_page(
            "Fewer emails from #{title}",
            "Choose what stops. Changes of plan, and calling it off, always reach you.",
            "/u/#{token}",
            [
              {"chat", "Just the chat messages"},
              {"all", "All emails from #{title}"}
            ]
            |> order(chat_first?)
          )

        _ ->
          expired()
      end

    respond(conn, body)
  end

  def unsubscribe_submit(conn, %{"token" => token} = params) do
    scope = scope(params, "chat", "all")

    body =
      case Participants.read_unsubscribe(token) do
        {:ok, p} when scope == "chat" ->
          ChatDelivery.turn_chat_mail_off(p.build_id, p.token)
          track("chat", p.build_id, params)
          page("Chat emails are off", "You won't get the chat from #{event_title(p.build_id)} by email any more. Reminders and updates still come.")

        {:ok, p} ->
          Participants.unsubscribe(token)
          track("all", p.build_id, params)
          page("You're unsubscribed", "You won't get any more emails from #{event_title(p.build_id)}, apart from a change of plan or it being called off.")

        _ ->
          expired()
      end

    respond(conn, body)
  end

  # ── /eu/:token — an account holder's alert emails ──────────────────────────

  def unsubscribe_account(conn, %{"token" => token}) do
    body =
      case Autogenesis.Accounts.read_email_unsubscribe(token) do
        {:ok, _user, _category, build_id} when is_integer(build_id) ->
          title = event_title(build_id)

          choice_page(
            "Fewer emails from #{title}",
            "Choose what stops.",
            "/eu/#{token}",
            [
              {"event", "Just the chat from #{title}"},
              {"all", "These emails from every event"}
            ]
          )

        {:ok, _user, _category, nil} ->
          choice_page("Stop these emails?", "You can turn them back on any time in Notification settings.", "/eu/#{token}", [
            {"all", "Stop alert emails"}
          ])

        _ ->
          expired()
      end

    respond(conn, body)
  end

  def unsubscribe_account_submit(conn, %{"token" => token} = params) do
    body =
      case Autogenesis.Accounts.read_email_unsubscribe(token) do
        {:ok, user, _category, build_id} when is_integer(build_id) ->
          if scope(params, "event", "all") == "event" do
            ChatDelivery.turn_chat_mail_off(build_id, to_string(user.id))
            track("chat", build_id, params)
            page("Chat emails are off", "You won't get the chat from #{event_title(build_id)} by email any more.")
          else
            Autogenesis.Accounts.unsubscribe_email_alerts(token)
            track("all", build_id, params)
            page("You're unsubscribed", "You won't receive these emails from Mimi. Turn them back on any time in Notification settings.")
          end

        {:ok, _user, _category, nil} ->
          Autogenesis.Accounts.unsubscribe_email_alerts(token)
          page("You're unsubscribed", "You won't receive alert emails from Mimi. Turn them back on any time in Notification settings.")

        _ ->
          expired()
      end

    respond(conn, body)
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  # A form sends `scope`. A mail client's one-click sends only
  # "List-Unsubscribe=One-Click", and then the link's own hint decides — the
  # NARROW reading, because stopping more than the person asked for is the one
  # mistake an unsubscribe must not make.
  defp scope(params, narrow, wide) do
    cond do
      params["scope"] in [narrow, wide] -> params["scope"]
      params["c"] == "chat" -> narrow
      Map.has_key?(params, "List-Unsubscribe") -> if(narrow == "event", do: narrow, else: wide)
      true -> wide
    end
  end

  defp order(options, true), do: options
  defp order(options, false), do: Enum.reverse(options)

  defp track(scope, build_id, params) do
    Autogenesis.Funnel.track("email_unsubscribed", %{
      build_id: build_id,
      props: %{"scope" => scope, "one_click" => Map.has_key?(params, "List-Unsubscribe")}
    })
  rescue
    _ -> :ok
  end

  defp event_title(build_id) do
    case Sandbox.get_build(build_id) do
      %{title: t} when is_binary(t) and t != "" -> t
      _ -> "this event"
    end
  rescue
    _ -> "this event"
  end

  defp respond(conn, body) do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, body)
  end

  defp expired, do: page("Link expired", "This unsubscribe link is no longer valid.")

  defp esc(s), do: s |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp choice_page(heading, message, action, options) do
    buttons =
      options
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {{scope, label}, i} ->
        style =
          if i == 0,
            do: "background:#18181b;color:#fff;border:0;",
            else: "background:#fff;color:#18181b;border:1px solid #d4d4d8;"

        """
        <form method="post" action="#{esc(action)}" style="margin:12px 0 0;">
          <input type="hidden" name="scope" value="#{esc(scope)}" />
          <button type="submit" style="#{style}width:100%;padding:12px 16px;border-radius:10px;font-size:15px;font-weight:600;cursor:pointer;">#{esc(label)}</button>
        </form>
        """
      end)

    shell(esc(heading), """
    <p style="font-size:15px;color:#52525b;margin:0 0 8px;">#{esc(message)}</p>
    #{buttons}
    """)
  end

  defp page(heading, message),
    do: shell(esc(heading), ~s(<p style="font-size:15px;color:#52525b;margin:0;">#{esc(message)}</p>))

  defp shell(heading, inner) do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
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
