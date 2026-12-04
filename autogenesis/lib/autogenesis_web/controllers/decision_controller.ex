defmodule AutogenesisWeb.DecisionController do
  @moduledoc """
  APPROVE FROM ANYWHERE – the email half (ASSISTANT-BLUEPRINT §3.6, Sep 21
  2026).

  A host without the app, or with notifications off, hears that Mimi is
  about to send something by email, and can stop it or send it now from
  there. The link is signed for that host and that one send, and expires
  after a week.

  In the :interstitial pipeline for the unsubscribe links' reason: GET shows
  what will go and changes nothing (mail scanners open every link before a
  person does); only the POST from that page acts. The host must still be a
  host of the event when they tap – a link outlives a co-host's role.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{Intents, Sandbox}

  @salt "mimi_decision"
  @max_age 7 * 86_400

  @doc "The signed link for one host and one queued send."
  def url_for(build_id, intent_id, user_id) do
    token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @salt, %{"b" => build_id, "i" => intent_id, "u" => user_id})
    AutogenesisWeb.Endpoint.url() <> "/d/" <> token
  end

  def show(conn, %{"token" => token}) do
    body =
      with {:ok, build, row, _uid} <- read(token) do
        if row.state == "held" do
          choice(build, row, token)
        else
          page("Already dealt with", gone_line(row))
        end
      else
        _ -> page("Link expired", "Open the event in Mimi to see what's coming up.")
      end

    respond(conn, body)
  end

  def act(conn, %{"token" => token} = params) do
    op = params["op"]

    body =
      with {:ok, build, row, uid} <- read(token),
           "held" <- row.state do
        track(build, uid, op)

        case op do
          "stop" ->
            case Intents.stop(build, row.key, %{}, uid) do
              {:ok, _} -> page("Stopped", "You can find the stopped message on the event desk.")
              _ -> page("Already dealt with", "Open the event to see its delivery status.")
            end

          "edit" when row.verb == "agent_message" and row.editable ->
            case Intents.edit(build, row.key, params["words"] || "", %{}, uid) do
              {:ok, updated} -> choice(build, updated, token)
              _ -> page("Couldn’t save the edit", "A held message accepts 1–500 characters. Open the event to check its status.")
            end

          "send" when row.verb == "agent_message" ->
            case Autogenesis.AgentEvents.Host.deliver(build, row) do
              :ok -> page("Submitted", "Mimi submitted your message for delivery.")
              _ -> page("Check delivery status", "Open the event desk to see what happened.")
            end

          "send" ->
            {:ok, row} = Intents.mark(row, "held", %{due_at: DateTime.utc_now() |> DateTime.truncate(:second)})

            case Autogenesis.Care.run_intent(row) do
              :ok -> page("Sent", "Mimi sent it. You can fix the wording from Done on the desk.")
              _ -> page("It didn't go", "It's no longer needed, or something changed – open the desk to see.")
            end

          _ ->
            choice(build, row, token)
        end
      else
        {:ok, _build, row, _uid} -> page("Already dealt with", gone_line(row))
        "sent" -> page("Already sent", "Mimi already sent it.")
        _ -> page("Already dealt with", "Open the event in Mimi to see what's coming up.")
      end

    respond(conn, body)
  end

  defp read(token) do
    with {:ok, %{"b" => b, "i" => i, "u" => u}} <- Phoenix.Token.verify(AutogenesisWeb.Endpoint, @salt, token, max_age: @max_age),
         %{} = build <- Sandbox.get_build(b),
         true <- AutogenesisWeb.BuildChannel.Writes.host?(u, build),
         %Intents.Intent{} = row <- Intents.fetch(build.id, i) do
      {:ok, build, row, u}
    else
      _ -> :error
    end
  end

  defp gone_line(%{state: "sent"}), do: "Mimi already sent it."
  defp gone_line(%{state: "stopped"}), do: "It was stopped – nothing went."
  defp gone_line(%{state: "skipped", result: r}) when is_binary(r), do: "It didn't go: #{r}."
  defp gone_line(_), do: "Nothing is waiting on you here."

  defp track(build, uid, op) do
    Autogenesis.Funnel.track("decision_answered", %{user_id: uid, build_id: build.id, props: %{"door" => "email", "answer" => to_string(op)}})
  end

  defp choice(build, row, token) do
    when_line =
      case row.due_at do
        %DateTime{} = d ->
          local = Autogenesis.OwnerClock.now_local(build, d)
          "Goes " <> Calendar.strftime(local, "%a %-d %b at %H:%M") <> " unless you stop it."

        _ ->
          ""
      end

    to = if row.audience, do: "To " <> row.audience <> ".", else: ""

    shell(esc(row.title || "Mimi has something to send"), """
    <p style="font-size:14px;color:#52525b;margin:0 0 12px;">#{esc(build.title || "Your event")}</p>
    <div style="text-align:left;background:#f4f4f7;border-radius:12px;padding:14px 16px;font-size:15px;color:#18181b;white-space:pre-wrap;">#{esc(row.words || "")}</div>
    <p style="font-size:13px;color:#52525b;margin:10px 0 0;">#{esc(to)} #{esc(when_line)}</p>
    #{button("/d/#{token}", "send", "Send it now", true)}
    #{button("/d/#{token}", "stop", "Stop it", false)}
    #{edit_control(row, token)}
    """)
  end

  defp edit_control(%{verb: "agent_message", editable: true} = row, token) do
    """
    <form method="post" action="/d/#{esc(token)}">
      <input type="hidden" name="op" value="edit" />
      <label>Edit message <textarea name="words" required maxlength="500">#{esc(row.words)}</textarea></label>
      <button type="submit">Save words</button>
    </form>
    """
  end

  defp edit_control(_, _), do: "<p>To change the words, open the event in Mimi.</p>"

  defp button(action, op, label, primary?) do
    style =
      if primary?,
        do: "background:#18181b;color:#fff;border:0;",
        else: "background:#fff;color:#18181b;border:1px solid #d4d4d8;"

    """
    <form method="post" action="#{esc(action)}" style="margin:12px 0 0;">
      <input type="hidden" name="op" value="#{esc(op)}" />
      <button type="submit" style="#{style}width:100%;padding:12px 16px;border-radius:10px;font-size:15px;font-weight:600;cursor:pointer;">#{esc(label)}</button>
    </form>
    """
  end

  defp respond(conn, body) do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, body)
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
