defmodule Autogenesis.Auth do
  @moduledoc """
  Token-based authentication for API + channel clients.

  THREE credential kinds, by lifetime and revocability:

    * API SESSION (long-lived) — an OPAQUE, DB-BACKED token (users_tokens,
      context "api_session"). Hashed at rest, revocable server-side (logout
      deletes the row), slides forward on use (see Accounts.touch_api_session).
      This replaced the stateless 90-day Phoenix.Token, which could not be
      revoked and died wholesale on any SECRET_KEY_BASE rotation.
    * SOCKET HANDSHAKE (2 minutes) — a signed one-shot minted from a valid API
      session, used ONLY in the websocket URL. Browsers can't set WS headers,
      so a URL token is unavoidable; making it 2-minute-lived makes a logged
      WS URL worthless. Legacy clients may still connect with the API session
      token directly — accepted, redacted from logs, phased out client-side.
    * GUEST (long-lived, cheap) — signed wrapper over a random id; deliberately
      stateless (guests have nothing durable to revoke).

  verify_token/1 accepts, in order: DB api_session → socket handshake →
  LEGACY stateless Phoenix.Token (pre-migration clients keep working; remove
  the legacy clause once fleet metrics show it unused).
  """

  alias Autogenesis.Accounts

  # Legacy stateless API token (pre DB-backed sessions). Kept ONLY for
  # verification fallback so existing signed-in clients survive the migration.
  @legacy_salt "autogenesis socket token"
  @legacy_max_age 60 * 60 * 24 * 90

  @socket_salt "autogenesis socket handshake"
  @socket_max_age 120

  @token_max_age 60 * 60 * 24 * 90

  @doc """
  Issue a long-lived API session for a user. Returns the encoded opaque token.
  DB-backed: revocable, sliding, survives SECRET_KEY_BASE rotation.
  """
  def issue_api_session(%{id: _} = user), do: Accounts.create_api_session(user)

  @doc """
  Verify any accepted credential -> {:ok, user_id} | :error.

  Order matters: opaque DB tokens are the common case; socket handshake tokens
  are short/likely; the legacy stateless check runs last (it is the one we are
  retiring). The DB path also slides the session forward.
  """
  def verify_token(token) when is_binary(token) and token != "" do
    case Accounts.get_user_id_by_api_session(token) do
      {:ok, user_id} ->
        {:ok, user_id}

      :error ->
        case verify_socket_token(token) do
          {:ok, user_id} -> {:ok, user_id}
          :error -> verify_legacy_token(token)
        end
    end
  end

  def verify_token(_), do: :error

  # Native app resources only. Identity/session issuance, OAuth consent,
  # account recovery and the normal socket continue to use verify_token/1.
  def verify_app_bearer("mab_" <> _ = token) do
    with {:ok, %{user: uid}} <- Autogenesis.AgentBrowser.authenticate(token), do: {:ok, uid}
  end
  def verify_app_bearer(token), do: verify_token(token)

  @doc "Revoke an API session (logout). Legacy stateless tokens cannot be revoked; returns :ok either way (idempotent logout)."
  def revoke_token(token) when is_binary(token) do
    Accounts.delete_api_session(token)
    :ok
  end

  def revoke_token(_), do: :ok

  # ====================================================================
  # SOCKET HANDSHAKE TOKENS — 2-minute, URL-safe by virtue of dying fast.
  # ====================================================================
  def issue_socket_token(user_id) do
    Phoenix.Token.sign(AutogenesisWeb.Endpoint, @socket_salt, user_id)
  end

  def verify_socket_token(token) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @socket_salt, token, max_age: @socket_max_age) do
      {:ok, user_id} -> {:ok, user_id}
      _ -> :error
    end
  end

  def verify_socket_token(_), do: :error

  defp verify_legacy_token(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @legacy_salt, token, max_age: @legacy_max_age) do
      {:ok, user_id} -> {:ok, user_id}
      _ -> :error
    end
  end

  # ====================================================================
  # GUEST IDENTITY — SERVER-SIGNED, account-less callers.
  # ====================================================================
  # A guest's identity used to be a RAW client-supplied string trusted verbatim,
  # so anyone who learned another guest's id (e.g. from the member roster) could
  # present it and BECOME that participant — inheriting their role and scoped
  # data. Now the server issues a SIGNED token wrapping a random id; the raw id is
  # worthless without the signature. verify_guest/1 returns the id only for a
  # token this server signed, so a leaked/guessed id fails and the caller is
  # minted a fresh identity instead of impersonating anyone.
  @guest_salt "autogenesis guest token"

  def sign_guest(guest_id) when is_binary(guest_id) do
    Phoenix.Token.sign(AutogenesisWeb.Endpoint, @guest_salt, guest_id)
  end

  def verify_guest(token) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @guest_salt, token, max_age: @token_max_age) do
      {:ok, guest_id} when is_binary(guest_id) and guest_id != "" -> {:ok, guest_id}
      _ -> :error
    end
  end

  def verify_guest(_), do: :error

end
