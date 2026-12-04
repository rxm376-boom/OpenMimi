defmodule AutogenesisWeb.AuthController do
  use AutogenesisWeb, :controller

  require Logger
  alias Autogenesis.{Auth, Accounts, Funnel, SpamGuard}
  alias Autogenesis.Accounts.OAuth

  @moduledoc """
  Authentication endpoints for every client (native + web).

  Design invariants (the ones that were violated in production):

    * A reused / expired / malformed / scanner-visited magic link NEVER raises —
      every path terminates in a branded state with a reason code.
    * The failure path never writes the cookie session (the old `put_flash` on a
      short SECRET_KEY_BASE was the 500) and never redirects to routes that
      don't exist (`/login` did not exist).
    * No long-lived credential ever rides a URL. The web callback carries a
      60-second single-use HANDOFF code in the URL FRAGMENT (fragments never
      reach server logs); the client exchanges it via POST for the real session.
    * GET /verify never consumes the token — mail scanners and link previewers
      GET links before humans do. Consumption happens only on the interstitial's
      POST (or the app's POST /api/v1/auth/verify).
    * Every attempt gets an attempt_id; the app can always finish with the
      emailed 6-DIGIT CODE regardless of where the link opened. This is the
      primary fix for "authenticated in Chrome, stranded out of the app".
    * Rate-limited responses are indistinguishable from success (no email
      oracle); limits are per-email AND per-IP via SpamGuard.
  """

  # ========================================================================
  # STEP 1 — request a magic link (+ code). Returns attempt_id.
  # ========================================================================

  def send_magic_link(conn, %{"email" => email} = params) do
    email = String.trim(String.downcase(to_string(email)))
    meta = client_meta(conn, params)

    cond do
      not valid_email_shape?(email) ->
        conn |> put_status(422) |> json(%{error: "That doesn't look like an email address."})

      not (SpamGuard.allow?({:magic_link_email, email}, [{3, 300}, {10, 3600}]) and
             SpamGuard.allow?({:magic_link_ip, client_ip(conn)}, [{10, 600}, {30, 3600}])) ->
        # Indistinguishable from success — the limiter must not become an
        # account-existence oracle or a retry dead-end. Nothing is sent.
        Funnel.track("magic_link_rate_limited", Map.put(meta, :props, %{email_domain: domain_of(email)}))
        json(conn, %{message: "Magic link sent successfully.", attempt_id: Ecto.UUID.generate()})

      true ->
        user_result =
          case Accounts.get_user_by_email(email) do
            nil -> Accounts.register_user(%{"email" => email})
            existing_user -> {:ok, existing_user}
          end

        case user_result do
          {:ok, user} ->
            backend_url = url_for(:backend)
            url_fun = fn token -> "#{backend_url}/verify?token=#{token}" end

            {:ok, attempt} = Accounts.start_login_attempt(user, url_fun, meta)

            Funnel.track(
              "magic_link_requested",
              meta
              |> Map.put(:user_id, user.id)
              |> Map.put(:attempt_id, attempt.id)
            )

            if attempt.email_status == "sent" do
              Funnel.track("email_sent", %{user_id: user.id, attempt_id: attempt.id})
            end

            json(conn, %{message: "Magic link sent successfully.", attempt_id: attempt.id})

          {:error, %Ecto.Changeset{} = changeset} ->
            conn |> put_status(422) |> json(%{error: changeset_to_message(changeset)})
        end
    end
  end

  def send_magic_link(conn, _) do
    conn |> put_status(422) |> json(%{error: "Missing email address"})
  end

  # ========================================================================
  # STEP 2a — 6-digit code entry (the reliable path; works wherever the
  # email was opened, on whatever device the user is actually holding).
  # ========================================================================

  def verify_code(conn, %{"attempt_id" => attempt_id, "code" => code} = params) do
    if SpamGuard.allow?({:verify_code, to_string(attempt_id)}, [{10, 300}]) do
      case Accounts.verify_attempt_code(to_string(attempt_id), to_string(code),
             self_user_id: bearer_uid(conn)
           ) do
        {:ok, user} ->
          Funnel.track("code_entered", %{user_id: user.id, attempt_id: to_string(attempt_id), props: %{ok: true}})
          issue_session_json(conn, user, "code_verified", client_meta(conn, params))

        {:error, reason} ->
          Funnel.track("code_entered", %{attempt_id: to_string(attempt_id), props: %{ok: false, reason: to_string(reason)}})

          {status, message} = code_error(reason)
          conn |> put_status(status) |> json(%{error: message, reason: to_string(reason)})
      end
    else
      conn
      |> put_status(429)
      |> json(%{error: "Too many tries – request a fresh code.", reason: "rate_limited"})
    end
  end

  def verify_code(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Missing attempt_id or code"})

  # ========================================================================
  # ADDING A SECOND ADDRESS to the signed-in account. The verified set
  # (`user_emails`) is what invitation resolution reads, and nothing could
  # write to it: an invitation sent to somebody's other address was
  # unclaimable for good. Proof is a code mailed to that inbox; no link, no
  # session, so the worst a typo can do is send one ignorable email.
  # ========================================================================

  def add_email(conn, %{"email" => email}) do
    with {:ok, user} <- bearer_user(conn),
         true <- SpamGuard.allow?({:add_email, user.id}, [{5, 3_600}]) do
      case Accounts.start_add_email(user, email) do
        {:ok, attempt_id} ->
          Funnel.track("add_email_started", %{user_id: user.id})
          json(conn, %{attempt_id: attempt_id})

        {:error, :already} ->
          conn |> put_status(409) |> json(%{error: "That address is already on your account.", reason: "already"})

        {:error, :taken} ->
          conn |> put_status(409) |> json(%{error: "That address is on another Mimi account.", reason: "taken"})

        _ ->
          conn |> put_status(422) |> json(%{error: "That doesn't look like an email address.", reason: "invalid"})
      end
    else
      false -> conn |> put_status(429) |> json(%{error: "That's a lot of addresses – try again later.", reason: "rate_limited"})
      _ -> conn |> put_status(401) |> json(%{error: "Sign in first.", reason: "unauthenticated"})
    end
  end

  def add_email(conn, _), do: conn |> put_status(422) |> json(%{error: "Missing email"})

  def add_email_verify(conn, %{"attempt_id" => attempt_id, "code" => code}) do
    with {:ok, user} <- bearer_user(conn),
         true <- SpamGuard.allow?({:add_email_verify, to_string(attempt_id)}, [{10, 300}]) do
      case Accounts.confirm_add_email(user, attempt_id, to_string(code)) do
        {:ok, email} ->
          Funnel.track("add_email_confirmed", %{user_id: user.id})
          json(conn, %{email: email})

        {:error, reason} ->
          {status, message} = code_error(reason)
          conn |> put_status(status) |> json(%{error: message, reason: to_string(reason)})
      end
    else
      false -> conn |> put_status(429) |> json(%{error: "Too many tries – ask for a fresh code.", reason: "rate_limited"})
      _ -> conn |> put_status(401) |> json(%{error: "Sign in first.", reason: "unauthenticated"})
    end
  end

  def add_email_verify(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Missing attempt_id or code"})

  defp bearer_user(conn) do
    case bearer_uid(conn) do
      uid when is_integer(uid) ->
        case Accounts.get_user(uid) do
          %Accounts.User{} = user -> {:ok, user}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp code_error(:invalid_code), do: {401, "That code isn't right – check the latest email."}
  defp code_error(:expired), do: {401, "That code expired. Request a new one."}
  defp code_error(:too_many_attempts), do: {429, "Too many tries – request a fresh code."}
  defp code_error(:consumed), do: {401, "That code was already used – request a fresh one."}
  defp code_error(_), do: {401, "That code isn't valid. Request a new one."}

  # ========================================================================
  # STEP 2b — native app opened the universal link: exchanges the emailed
  # token for a session. POST-only (consuming) — scanner GETs never land here.
  # ========================================================================

  def verify_magic_link(conn, %{"token" => token} = params) do
    case Accounts.login_user_by_magic_link(token, self_user_id: bearer_uid(conn)) do
      {:ok, {user, _expired_tokens}} ->
        Accounts.complete_login_attempt_by_link(token, "verified_native")
        issue_session_json(conn, user, "verified_native", client_meta(conn, params))

      {:error, _reason} ->
        reason = link_failure_reason(token)
        Funnel.track("verification_failed", %{props: %{path: "native", reason: reason}})

        conn
        |> put_status(401)
        |> json(%{
          error: failure_copy(reason),
          reason: reason,
          # The app shows the code screen as the recovery path — the emailed
          # code is still honored for its own TTL even when the link is dead.
          recovery: "enter_code_or_resend"
        })
    end
  end

  def verify_magic_link(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Missing token", reason: "malformed"})

  # ========================================================================
  # STEP 2c — WEB: GET renders a branded, NON-CONSUMING interstitial;
  # its button POSTs to actually verify. Failure states redirect to the
  # SPA's branded status route with a reason code in the fragment.
  # ========================================================================

  def verify_magic_link_web(conn, params) do
    token = to_string(params["token"] || "")

    case Accounts.magic_link_status(token) do
      :valid ->
        Funnel.track("magic_link_opened", %{props: %{path: "web"}})
        html(conn, interstitial_html(token))

      :expired ->
        Funnel.track("verification_failed", %{props: %{path: "web", reason: "expired"}})
        redirect_status(conn, "expired")

      :invalid ->
        Funnel.track("verification_failed", %{props: %{path: "web", reason: "invalid_or_used"}})
        redirect_status(conn, "invalid_or_used")
    end
  end

  def verify_magic_link_web_submit(conn, %{"token" => token}) do
    # No self signal here ON PURPOSE: the interstitial pipeline carries no
    # session (see router), so a browser confirmation of an unconfirmed
    # password account always applies the contested-account defense. The
    # trade: an unconfirmed password registrant who finishes THEIR OWN link in
    # a browser loses that password + pre-confirmation sessions (they hold a
    # fresh browser session from this very response, and the app recovers via
    # a new email). Squatting victims overwhelmingly complete in a browser —
    # weakening this path would reopen the hole where it matters most.
    case Accounts.login_user_by_magic_link(token) do
      {:ok, {user, _}} ->
        Accounts.complete_login_attempt_by_link(token, "verified_web")

        # 60-second single-use handoff in the URL FRAGMENT — never a session
        # token, never in a query string, never in an access log.
        handoff = Accounts.create_handoff(user)

        Funnel.track("verification_succeeded", %{
          user_id: user.id,
          props: %{path: "web"}
        })

        redirect(conn, external: "#{url_for(:frontend)}/#/auth/callback?code=#{handoff}")

      {:error, _} ->
        reason = link_failure_reason(token)
        Funnel.track("verification_failed", %{props: %{path: "web", reason: reason}})
        redirect_status(conn, reason)
    end
  end

  def verify_magic_link_web_submit(conn, _), do: redirect_status(conn, "malformed")

  # ========================================================================
  # STEP 3 — the SPA exchanges the handoff code for the real session.
  # ========================================================================

  def exchange_handoff(conn, %{"code" => code} = params) do
    if SpamGuard.allow?({:handoff_ip, client_ip(conn)}, [{20, 300}]) do
      case Accounts.exchange_handoff(to_string(code)) do
        {:ok, user} ->
          Funnel.track("native_handoff_completed", %{user_id: user.id})
          issue_session_json(conn, user, "handoff", client_meta(conn, params))

        :error ->
          conn
          |> put_status(401)
          |> json(%{error: "That sign-in expired – request a new link.", reason: "handoff_invalid"})
      end
    else
      conn |> put_status(429) |> json(%{error: "Slow down a moment.", reason: "rate_limited"})
    end
  end

  def exchange_handoff(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Missing code", reason: "malformed"})

  # ========================================================================
  # SESSION UTILITIES
  # ========================================================================

  @doc "Mint a 2-minute socket handshake token from a valid API session (Authorization: Bearer)."
  def socket_token(conn, _params) do
    case bearer_user_id(conn) do
      {:ok, user_id} -> json(conn, %{socket_token: Auth.issue_socket_token(user_id)})
      :error -> conn |> put_status(401) |> json(%{error: "Not signed in", reason: "unauthorized"})
    end
  end

  @doc "Server-side logout: revokes the presented session token. Idempotent."
  def logout(conn, params) do
    token = bearer_token(conn) || to_string(params["token"] || "")

    case Accounts.get_user_id_by_api_session(token) do
      {:ok, user_id} -> Funnel.track("session_revoked", %{user_id: user_id})
      :error -> :ok
    end

    Auth.revoke_token(token)
    json(conn, %{ok: true})
  end

  # ========================================================================
  # PASSWORD FLOWS (App Store review accounts + users who set a password)
  # ========================================================================

  def register_with_password(conn, %{"email" => email, "password" => password} = params)
      when is_binary(email) and is_binary(password) do
    email = String.trim(String.downcase(email))

    if SpamGuard.allow?({:register_ip, client_ip(conn)}, [{5, 600}, {20, 86_400}]) do
      case Accounts.get_user_by_email(email) do
        nil ->
          case Accounts.register_user_with_password(%{"email" => email, "password" => password}) do
            {:ok, user} ->
              conn
              |> put_status(201)
              |> issue_session_json(user, "password_register", client_meta(conn, params))

            {:error, %Ecto.Changeset{} = changeset} ->
              conn |> put_status(422) |> json(%{error: changeset_to_message(changeset)})
          end

        _existing ->
          # Deliberately keeps refusing (never set a password on an existing
          # account — takeover vector), but rate-limited so it can't be used to
          # bulk-enumerate addresses.
          conn
          |> put_status(409)
          |> json(%{error: "An account with that email already exists. Sign in instead."})
      end
    else
      conn |> put_status(429) |> json(%{error: "Too many attempts — try again later."})
    end
  end

  def register_with_password(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Email and password are required."})

  def login_with_password(conn, %{"email" => email, "password" => password} = params)
      when is_binary(email) and is_binary(password) do
    email = String.trim(String.downcase(email))

    if SpamGuard.allow?({:pw_login, client_ip(conn)}, [{10, 300}, {50, 86_400}]) do
      case Accounts.get_user_by_email_and_password(email, password) do
        %{} = user ->
          issue_session_json(conn, user, "password", client_meta(conn, params))

        _ ->
          # Deliberately generic: don't reveal whether the email exists.
          conn |> put_status(401) |> json(%{error: "Incorrect email or password."})
      end
    else
      conn |> put_status(429) |> json(%{error: "Too many attempts — try again later."})
    end
  end

  def login_with_password(conn, _),
    do: conn |> put_status(422) |> json(%{error: "Email and password are required."})

  # ========================================================================
  # FEDERATED SIGN-IN (Sign in with Google / Sign in with Apple)
  # ========================================================================

  @doc """
  Exchange a provider ID token for one of OUR sessions.

  The client runs the provider's flow and posts the resulting `id_token`; every
  trust decision lives in `Accounts.OAuth`, which verifies the signature
  against the provider's published keys before any account is touched. This
  action deliberately holds NO policy of its own.

  The reply is byte-identical to the password and magic-link replies, so the
  client's session handling stays one code path no matter how someone signed
  in. 201 means a new account was created (sign-up is implicit), 200 means an
  existing one was matched or linked.
  """
  def oauth(conn, %{"provider" => provider, "id_token" => id_token} = params)
      when is_binary(provider) and is_binary(id_token) do
    # Per-IP only: there is no email to key on before the token is verified,
    # and verification itself is cheap (cached JWKS, no provider round trip).
    if SpamGuard.allow?({:oauth, client_ip(conn)}, [{20, 300}, {100, 86_400}]) do
      case OAuth.sign_in(provider, id_token, nonce: params["nonce"]) do
        {:ok, user, outcome} ->
          conn
          |> put_status(if outcome == :registered, do: 201, else: 200)
          |> issue_session_json(user, "oauth_" <> provider, client_meta(conn, params))

        # The one refusal a user can act on, so it gets a real message. See the
        # takeover note in Accounts.OAuth: linking on an unverified provider
        # email would let anyone who can name your address take your account.
        {:error, :email_taken_unverified} ->
          conn
          |> put_status(409)
          |> json(%{
            error:
              "An account already uses that email. Sign in the way you did before, " <>
                "then connect #{String.capitalize(provider)} from your settings.",
            code: "email_taken_unverified"
          })

        {:error, :no_email} ->
          conn
          |> put_status(422)
          |> json(%{
            error: "That account did not share an email address, so we can't create a profile.",
            code: "no_email"
          })

        # Everything else is a verification failure. Stay generic to the client
        # (a precise reason is a probing oracle) and keep the detail in logs.
        {:error, reason} ->
          Logger.warning("[auth] oauth #{provider} rejected: #{inspect(reason)}")

          conn
          |> put_status(401)
          |> json(%{error: "That sign-in could not be verified. Please try again."})
      end
    else
      conn |> put_status(429) |> json(%{error: "Too many attempts — try again later."})
    end
  end

  def oauth(conn, _),
    do: conn |> put_status(422) |> json(%{error: "provider and id_token are required."})

  @doc """
  Apple's web return URL.

  Apple `form_post`s the result here rather than redirecting with query params,
  so this is a BROWSER POST carrying no CSRF token — routed through
  :interstitial for exactly that reason, same as /verify. The signed token in
  the body IS the credential.

  It cannot simply log the browser in: the session lives in the Flutter app's
  own storage, not a cookie. So it mints the same 60-second single-use handoff
  the magic-link web flow uses and bounces to the SPA's EXISTING
  /#/auth/callback route, which already knows how to exchange it. That is why
  adding Apple-on-web needed no client change at all.

  NOTE ON THE NONCE: none is checked here. The client generated one and Apple
  echoed it into the token, but this endpoint never saw the original — the
  browser went to Apple directly, so there is nothing to compare against.
  Signature and audience still bind the token to this app. See the nonce note
  in Accounts.OAuth for why a server-issued challenge would be stronger.
  """
  def apple_callback(conn, %{"id_token" => id_token} = params) when is_binary(id_token) do
    case OAuth.sign_in("apple", id_token) do
      {:ok, user, _outcome} ->
        Funnel.track(
          "verification_succeeded",
          conn
          |> client_meta(params)
          |> Map.put(:user_id, user.id)
          |> Map.put(:props, %{method: "oauth_apple_web"})
        )

        handoff = Accounts.create_handoff(user)
        redirect(conn, external: "#{url_for(:frontend)}/#/auth/callback?code=#{handoff}")

      {:error, reason} ->
        Logger.warning("[auth] apple web callback rejected: #{inspect(reason)}")
        redirect_status(conn, apple_failure_reason(reason))
    end
  end

  # Apple also form_posts here when the user cancels, with only `error` set.
  def apple_callback(conn, _), do: redirect_status(conn, "invalid_or_used")

  defp apple_failure_reason(:email_taken_unverified), do: "email_taken"
  defp apple_failure_reason(_), do: "invalid_or_used"

  # ========================================================================
  # HELPERS
  # ========================================================================

  defp issue_session_json(conn, user, method, meta) do
    api_token = Auth.issue_api_session(user)

    # UX-AUDIT-3 M8: every sign-in door ends here, so this is where the guest
    # records under the account's confirmed addresses become its own
    # (`Identity.absorb_by_email/1` – it folds nothing for an unconfirmed
    # address). Backgrounded: a sign-in never waits on it.
    Task.start(fn -> Autogenesis.Identity.absorb_by_email(user) end)

    Funnel.track(
      "verification_succeeded",
      meta |> Map.put(:user_id, user.id) |> Map.put(:props, %{method: method})
    )

    json(conn, %{token: api_token, user: %{id: user.id, email: user.email}})
  end

  # Was the failure "old link" or "unknown/used link"? Non-consuming check
  # against the retained (aged) rows so the copy can be honest.
  defp link_failure_reason(token) do
    case Accounts.magic_link_status(token) do
      :expired -> "expired"
      _ -> "invalid_or_used"
    end
  end

  defp failure_copy("expired"),
    do: "That sign-in link expired. Request a fresh one — or enter the code from your newest email."

  defp failure_copy(_),
    do: "That sign-in link is invalid or was already used. Request a fresh one."

  # Branded status redirect: the SPA renders the state + actions. Reason rides
  # the FRAGMENT so it never appears in access logs either.
  defp redirect_status(conn, reason) do
    redirect(conn, external: "#{url_for(:frontend)}/#/auth/status?reason=#{reason}")
  end

  @doc "The sign-in link an emailed attempt carries (also the co-host door's, `BuildChannel` \"cohost_sign_in\")."
  def verify_url(token), do: "#{url_for(:backend)}/verify?token=#{token}"

  defp url_for(which) do
    urls = Application.get_env(:autogenesis, :urls, [])

    Keyword.get(urls, which) ||
      case which do
        :backend -> System.get_env("BACKEND_URL") || "http://localhost:4000"
        :frontend -> System.get_env("FRONTEND_URL") || "http://localhost:3000"
      end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token | _] when token != "" -> token
      _ -> nil
    end
  end

  defp bearer_user_id(conn) do
    case bearer_token(conn) do
      nil -> :error
      token -> Auth.verify_token(token)
    end
  end

  # The bearer identity as a plain value (or nil) — the "is the person
  # confirming this email the same signed-in account?" signal for the
  # contested-account defense. Never required; auth never depends on it.
  defp bearer_uid(conn) do
    case bearer_user_id(conn) do
      {:ok, user_id} -> user_id
      :error -> nil
    end
  end

  defp client_ip(conn) do
    # Dokku/nginx sits in front; prefer the first forwarded hop, fall back to
    # the peer. Used ONLY as a rate-limit bucket key, never stored.
    case get_req_header(conn, "x-forwarded-for") do
      [forwarded | _] -> forwarded |> String.split(",") |> hd() |> String.trim()
      _ -> conn.remote_ip |> :inet.ntoa() |> to_string()
    end
  end

  # Validated client descriptor from the X-Mimi-Client header (JSON) or params.
  # "Dart/3.12 (dart:io)" told us nothing; this is the replacement. Junk is
  # normalized by AuthAttempt's changeset — attribution can never break auth.
  defp client_meta(conn, params) do
    header =
      case get_req_header(conn, "x-mimi-client") do
        [json | _] ->
          case Jason.decode(json) do
            {:ok, m} when is_map(m) -> m
            _ -> %{}
          end

        _ ->
          %{}
      end

    src =
      Map.merge(
        header,
        Map.take(
          params,
          ~w(platform app_version os_version device_model dist_channel install_id client_session_id)
        )
      )

    %{
      platform: str(src["platform"]),
      app_version: str(src["app_version"]),
      os_version: str(src["os_version"]),
      device_model: str(src["device_model"]),
      dist_channel: str(src["dist_channel"]),
      install_id: str(src["install_id"]),
      client_session_id: str(src["client_session_id"])
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp str(v) when is_binary(v) and v != "", do: String.slice(v, 0, 120)
  defp str(_), do: nil

  defp valid_email_shape?(email),
    do: is_binary(email) and String.match?(email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/) and byte_size(email) < 255

  defp domain_of(email) do
    case String.split(email, "@") do
      [_, d] -> d
      _ -> "unknown"
    end
  end

  # ------------------------------------------------------------------------
  # The interstitial: branded, self-contained, ZERO session/cookie writes (it
  # must render correctly even if the cookie secret were misconfigured again),
  # and non-consuming until the human presses the button.
  # ------------------------------------------------------------------------
  defp interstitial_html(token) do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8"/>
        <meta name="viewport" content="width=device-width, initial-scale=1.0"/>
        <meta name="robots" content="noindex"/>
        <title>Sign in to Mimi</title>
      </head>
      <body style="margin:0;padding:0;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;">
        <div style="max-width:440px;margin:9vh auto 0;padding:0 16px;">
          <div style="background:#fff;border-radius:16px;box-shadow:0 1px 4px rgba(0,0,0,.06);overflow:hidden;">
            <div style="background:#87CEEB;padding:26px 36px;">
              <div style="font-size:30px;font-weight:900;font-style:italic;color:#fff;font-family:'Montserrat',-apple-system,sans-serif;">Mimi</div>
            </div>
            <div style="padding:28px 36px 32px;">
              <h1 style="margin:0 0 10px;font-size:20px;color:#18181b;">Almost there</h1>
              <p style="margin:0 0 22px;font-size:15px;line-height:1.5;color:#52525b;">
                Tap below to finish signing in on this device.
              </p>
              <form method="post" action="/verify" style="margin:0;">
                <input type="hidden" name="token" value="#{Plug.HTML.html_escape(token)}"/>
                <input type="hidden" name="src" value="interstitial"/>
                <button type="submit" style="display:block;width:100%;padding:14px 0;border:0;border-radius:12px;background:#87CEEB;color:#fff;font-size:16px;font-weight:700;cursor:pointer;">
                  Sign in to Mimi
                </button>
              </form>
              <p style="margin:22px 0 0;font-size:13px;line-height:1.5;color:#a1a1aa;">
                Using the Mimi app? You can also just type the 6-digit code from
                this email into the app — no need to continue here.
              </p>
            </div>
          </div>
        </div>
      </body>
    </html>
    """
  end

  def changeset_to_message(changeset) do
    Enum.map(changeset.errors, fn {field, {msg, opts}} ->
      formatted_msg =
        Enum.reduce(opts, msg, fn {key, val}, acc ->
          String.replace(acc, "%{#{key}}", safe_to_string(val))
        end)

      "#{field} #{formatted_msg}"
    end)
    |> Enum.join("; ")
  end

  defp safe_to_string(val) when is_list(val), do: inspect(val)
  defp safe_to_string(val), do: to_string(val)
end
