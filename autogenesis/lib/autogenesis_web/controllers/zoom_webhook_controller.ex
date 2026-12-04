defmodule AutogenesisWeb.ZoomWebhookController do
  @moduledoc """
  CALLS-PLAN §3.4 / §4 — Zoom's event notifications for the app.

  EVERY REQUEST IS SIGNED with the app's Secret Token: `x-zm-signature` is
  `v0=` + hex HMAC-SHA256 of `v0:<x-zm-request-timestamp>:<raw body>`. The raw
  body comes from `AutogenesisWeb.BodyCache` (the re-encoded JSON would not
  verify), and a timestamp more than five minutes off is refused as a replay.
  With no Secret Token configured, everything is refused – the safe default.

  Zoom checks the endpoint by sending `endpoint.url_validation` with a
  `plainToken`; the answer is that token and its HMAC under the Secret Token,
  which only the real endpoint can compute.

  Handled: `meeting.participant_joined` / `meeting.participant_left`
  (attendance, inline – one Store write), `meeting.ended` (the participant
  report, a job a few minutes later), `recording.completed` (the copy into
  Memories, a job), `app_deauthorized` (the host removed the app at Zoom – the
  connection is deleted, a marketplace requirement). Anything else is
  acknowledged and ignored. Zoom wants a 200 within three seconds, so nothing
  slow runs here.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.CallAttendance
  alias Autogenesis.Integrations.Zoom

  @max_skew 300

  def event(conn, params) do
    secret = Zoom.webhook_secret()

    cond do
      not (is_binary(secret) and secret != "") ->
        send_resp(conn, 401, "")

      params["event"] == "endpoint.url_validation" ->
        plain = to_string(get_in(params, ["payload", "plainToken"]) || "")
        json(conn, %{plainToken: plain, encryptedToken: hmac(secret, plain)})

      not signed?(conn, secret) ->
        send_resp(conn, 401, "")

      true ->
        handle(params["event"], params)
        send_resp(conn, 200, "")
    end
  end

  @doc false
  def signed?(conn, secret) do
    raw = conn.assigns[:raw_body] || ""

    with [ts] <- get_req_header(conn, "x-zm-request-timestamp"),
         [sig] <- get_req_header(conn, "x-zm-signature"),
         {t, ""} <- Integer.parse(ts),
         true <- abs(System.system_time(:second) - t) <= @max_skew do
      Plug.Crypto.secure_compare(sig, "v0=" <> hmac(secret, "v0:#{ts}:#{raw}"))
    else
      _ -> false
    end
  end

  defp hmac(secret, data), do: :crypto.mac(:hmac, :sha256, secret, data) |> Base.encode16(case: :lower)

  defp handle("meeting.participant_joined", %{"payload" => %{"object" => obj}}),
    do: CallAttendance.participant(:joined, obj)

  defp handle("meeting.participant_left", %{"payload" => %{"object" => obj}}),
    do: CallAttendance.participant(:left, obj)

  defp handle("meeting.ended", %{"payload" => %{"object" => %{"id" => mid, "uuid" => uuid}}}) do
    %{"meeting_id" => to_string(mid), "uuid" => uuid}
    |> Autogenesis.Workers.ZoomMeetingEnded.new(schedule_in: 300)
    |> Oban.insert()
  end

  defp handle("recording.completed", %{"payload" => %{"object" => obj}} = params) do
    %{"object" => obj, "download_token" => params["download_token"]}
    |> Autogenesis.Workers.ZoomRecording.new()
    |> Oban.insert()
  end

  defp handle("app_deauthorized", %{"payload" => %{"user_id" => zoom_user}}),
    do: Zoom.forget_zoom_user(to_string(zoom_user))

  defp handle(_, _), do: :ignored
end
