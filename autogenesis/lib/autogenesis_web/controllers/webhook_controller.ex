defmodule AutogenesisWeb.WebhookController do
  use AutogenesisWeb, :controller

  require Logger
  alias Autogenesis.{Accounts, Funnel}

  @moduledoc """
  Email-provider webhooks (Resend). Distinguishes "user abandoned before
  checking email" from "email never arrived" from "link opened but failed" —
  without this, those three funnel exits are indistinguishable.

  Security: Resend signs via Svix. We verify HMAC-SHA256 over
  "{svix-id}.{svix-timestamp}.{raw_body}" against RESEND_WEBHOOK_SECRET
  ("whsec_..."), with a ±5 minute timestamp tolerance. If the secret is not
  configured the endpoint refuses (404-shaped) — an unauthenticated webhook
  sink is worse than none.

  Click tracking is deliberately NOT ingested: Resend's click tracking rewrites
  links through its redirector, which breaks universal links; our own
  interstitial GET/POST is a strictly better open signal.
  """

  @tolerance_seconds 300

  @status_map %{
    "email.sent" => {"sent", "email_sent"},
    "email.delivered" => {"delivered", "email_delivered"},
    "email.delivery_delayed" => {"deferred", "email_deferred"},
    "email.bounced" => {"bounced", "email_bounced"},
    "email.complained" => {"complained", "email_complained"}
  }

  def resend(conn, _params) do
    secret = Application.get_env(:autogenesis, :resend_webhook_secret)

    with true <- is_binary(secret) and secret != "",
         raw when is_binary(raw) <- conn.assigns[:raw_body],
         :ok <- verify_svix(conn, raw, secret),
         {:ok, event} <- Jason.decode(raw) do
      handle_event(event)
      json(conn, %{ok: true})
    else
      _ ->
        # Uniform refusal: no oracle about whether the secret is set or merely wrong.
        conn |> put_status(404) |> json(%{error: "not found"})
    end
  end

  # UX-AUDIT M2: a guest replied to an event email (`Autogenesis.EmailReplies`).
  # Answered at once and handled after: the body is a second fetch, and a slow
  # one must not make Resend retry the webhook.
  defp handle_event(%{"type" => "email.received", "data" => data}) when is_map(data) do
    Task.start(fn -> Autogenesis.EmailReplies.handle_received(data) end)
    :ok
  end

  defp handle_event(%{"type" => type, "data" => data}) when is_map(data) do
    case Map.get(@status_map, type) do
      {status, funnel_event} ->
        message_id = data["email_id"] || data["id"]

        if is_binary(message_id) do
          Accounts.record_email_status(message_id, status)
          Funnel.track(funnel_event, %{props: %{provider: "resend"}})
        end

      nil ->
        :ok
    end

    maybe_note_unreachable(type, data)
  end

  defp handle_event(_), do: :ok

  # REACH: a bounce is a fact about the ADDRESS, and until now it reached
  # nothing that cared. `record_email_status/2` above updates AUTH ATTEMPT
  # rows only, so a bounced notification email changed nothing anywhere — and
  # the manager went on chasing somebody down a channel that had been dead the
  # whole time.
  #
  # `email.bounced` is the right and only trigger: Resend fires it when the
  # recipient's server PERMANENTLY rejected the message. The transient case has
  # its own event (`email.delivery_delayed`) and is deliberately not treated as
  # a failure — a full mailbox is not an unreachable person.
  #
  # A COMPLAINT IS NOT A BOUNCE and is deliberately not handled here: the
  # address works, the person does not want the mail. The honest response is to
  # stop sending, which the unsubscribe machinery already does, and switching
  # off somebody's email behind their back is a product decision rather than a
  # webhook's.
  #
  # UX-AUDIT-4 M2: the same call now marks the GUEST records holding the
  # address too (an invitee, a guest's own RSVP address, a contact the host
  # added) – the account path is unchanged. Nothing more to do here: the
  # host's desk, People and the guest's own event all read the mark.
  defp maybe_note_unreachable("email.bounced", data) do
    Autogenesis.Reach.note_bounce(recipients(data), "the address bounced")
  end

  defp maybe_note_unreachable(_type, _data), do: :ok

  defp recipients(%{"to" => to}) when is_list(to), do: to
  defp recipients(%{"to" => to}) when is_binary(to), do: [to]
  defp recipients(_), do: []

  defp verify_svix(conn, raw_body, "whsec_" <> b64_secret) do
    with [msg_id | _] <- get_req_header(conn, "svix-id"),
         [ts | _] <- get_req_header(conn, "svix-timestamp"),
         [sigs | _] <- get_req_header(conn, "svix-signature"),
         {ts_int, ""} <- Integer.parse(ts),
         true <- abs(System.system_time(:second) - ts_int) <= @tolerance_seconds,
         {:ok, key} <- Base.decode64(b64_secret) do
      expected =
        :hmac
        |> :crypto.mac(:sha256, key, "#{msg_id}.#{ts}.#{raw_body}")
        |> Base.encode64()

      # Header carries space-separated versioned sigs: "v1,<b64> v1,<b64>..."
      ok? =
        sigs
        |> String.split(" ", trim: true)
        |> Enum.any?(fn
          "v1," <> sig -> Plug.Crypto.secure_compare(sig, expected)
          _ -> false
        end)

      if ok?, do: :ok, else: :error
    else
      _ -> :error
    end
  end

  defp verify_svix(_conn, _raw, _secret), do: :error
end
