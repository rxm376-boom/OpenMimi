defmodule Autogenesis.Integrations.Spotify do
  @moduledoc """
  Spotify account connection — authorization-code OAuth, token custody, and the
  two read calls that power live "now playing".

  DELIBERATELY NOT AN IDENTITY. `Accounts.OAuth` and the `user_identities` table
  are about LOGIN: a verified `{provider, provider_uid}` that proves who someone
  is. A Spotify connection proves nothing about identity and must never become a
  way to sign in, so it lives in its own `linked_accounts` table. Practically
  this also frees the uniqueness policy: `user_identities` has a global unique
  index on `{provider, provider_uid}` (correct for a login — one Google account
  is one person), whereas two housemates sharing a Spotify Family login should
  both be able to connect it.

  WHAT THE AST CAN SEE. Nothing here reaches generated AST logic. Tokens never
  leave this module. The app tree sees exactly two things, both server-owned:

    * `$context.connected_spotify` — a boolean capability flag
    * the `now_playing` topic — an already-resolved, already-narrowed map

  That is the whole surface. A build cannot ask for a token, cannot call the
  Spotify API, and cannot tell whether a viewer other than the owner has
  connected anything.

  SCOPES are the minimum that answers "what are you listening to":
  `user-read-currently-playing` and `user-read-recently-played`. No playback
  control, no library access, no email, no follows. Widening this list
  invalidates existing grants — every connected user is re-prompted — so add a
  scope only when a feature actually needs it.

  ENCRYPTION AT REST. This project has no Cloak/vault (see mix.exs), and a
  refresh token is a long-lived key to someone's listening history, so tokens
  are sealed here with AES-256-GCM under a key derived from `secret_key_base`.
  CONSEQUENCE: rotating `secret_key_base` makes stored tokens undecryptable and
  every connected user must reconnect. That is a deliberate trade — reconnecting
  is one tap, and it matches how the codebase already treats that secret
  (runtime.exs documents rotation as invalidating outstanding signed tokens).
  `open/1` returns "" rather than raising on an undecryptable blob, so a
  post-rotation read degrades to "not connected" instead of crashing a page.

  REFRESH RACES are tolerated, not locked. Spotify does not rotate refresh
  tokens on use, so two concurrent refreshes both succeed and both yield valid
  access tokens; the later write simply wins. A lock here would add a failure
  mode (a stuck lock blocks a page render) to prevent something harmless.
  """

  require Logger

  import Ecto.Query

  alias Autogenesis.Accounts.LinkedAccount
  alias Autogenesis.Repo

  @provider "spotify"

  @authorize_url "https://accounts.spotify.com/authorize"
  @token_url "https://accounts.spotify.com/api/token"
  @api "https://api.spotify.com/v1"

  @scopes ~w(user-read-currently-playing user-read-recently-played)

  # The signed-state salt. State carries the user id so the callback — which
  # arrives as a bare browser GET with no session and no bearer header — can be
  # bound to the account that started the flow. Signed and short-lived, so it is
  # also the CSRF defence the OAuth spec asks state to be.
  @state_salt "spotify_oauth_state"
  @state_max_age 600

  @http_timeout 8_000

  # Refresh this many seconds BEFORE nominal expiry, so a token can't die
  # mid-request. Spotify's access tokens last an hour.
  @expiry_skew 60

  # ====================================================================
  # CONFIG
  # ====================================================================

  @doc "True when client credentials are configured. Everything else no-ops without them."
  def configured?, do: client_id() != nil and client_secret() != nil

  defp cfg, do: Application.get_env(:autogenesis, __MODULE__, [])
  defp client_id, do: cfg()[:client_id]
  defp client_secret, do: cfg()[:client_secret]
  defp redirect_uri, do: cfg()[:redirect_uri]

  @doc "Scopes this integration requests."
  def scopes, do: @scopes

  # ====================================================================
  # STEP 1 — send the owner to Spotify
  # ====================================================================

  @doc """
  The URL to send `user_id` to. `{:error, :not_configured}` when creds are unset.
  """
  def authorize_url(user_id) when is_integer(user_id) do
    if configured?() do
      state =
        Phoenix.Token.sign(AutogenesisWeb.Endpoint, @state_salt, %{uid: user_id})

      query =
        URI.encode_query(%{
          "client_id" => client_id(),
          "response_type" => "code",
          "redirect_uri" => redirect_uri(),
          "scope" => Enum.join(@scopes, " "),
          "state" => state,
          # Always re-show the consent screen. Without this, a user who wants to
          # switch Spotify accounts is silently reconnected to the one their
          # browser is already signed into, with no way to tell why.
          "show_dialog" => "true"
        })

      {:ok, @authorize_url <> "?" <> query}
    else
      {:error, :not_configured}
    end
  end

  def authorize_url(_), do: {:error, :not_configured}

  # ====================================================================
  # STEP 2 — the callback
  # ====================================================================

  @doc """
  Complete the flow: verify `state`, exchange `code`, store the connection.

  Returns `{:ok, user_id, display_name}` or `{:error, reason}`.
  """
  def connect(code, state) when is_binary(code) and is_binary(state) do
    with {:ok, user_id} <- verify_state(state),
         {:ok, tokens} <- exchange_code(code),
         {:ok, profile} <- fetch_profile(tokens["access_token"]),
         {:ok, _row} <- store(user_id, tokens, profile) do
      invalidate(user_id)
      {:ok, user_id, profile["display_name"] || ""}
    end
  end

  def connect(_, _), do: {:error, :bad_request}

  defp verify_state(state) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @state_salt, state,
           max_age: @state_max_age
         ) do
      {:ok, %{uid: uid}} when is_integer(uid) -> {:ok, uid}
      {:error, :expired} -> {:error, :state_expired}
      _ -> {:error, :bad_state}
    end
  end

  defp exchange_code(code) do
    post_token(%{
      "grant_type" => "authorization_code",
      "code" => code,
      "redirect_uri" => redirect_uri()
    })
  end

  # ====================================================================
  # TOKEN CUSTODY
  # ====================================================================

  # Spotify's token endpoint takes client credentials via HTTP Basic, and a
  # form-encoded body. Deliberately bare Req, NOT ProviderHTTP: a user pressing
  # "Connect" is a one-shot interactive action, and ProviderHTTP would let an
  # open circuit breaker or an exhausted rate-limit bucket refuse it with an
  # error the person can do nothing about. Accounts.OAuth uses bare Req for the
  # same reason.
  defp post_token(form) do
    basic = Base.encode64("#{client_id()}:#{client_secret()}")

    case Req.post(@token_url,
           form: form,
           headers: [
             {"authorization", "Basic #{basic}"},
             {"content-type", "application/x-www-form-urlencoded"}
           ],
           receive_timeout: @http_timeout,
           retry: false
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("[spotify] token endpoint #{status}: #{inspect(body)}")
        {:error, token_error(body)}

      {:error, e} ->
        Logger.warning("[spotify] token endpoint transport error: #{inspect(e)}")
        {:error, :unavailable}
    end
  end

  defp token_error(%{"error" => "invalid_grant"}), do: :invalid_grant
  defp token_error(%{"error" => "invalid_client"}), do: :invalid_client
  defp token_error(_), do: :token_exchange_failed

  defp fetch_profile(access_token) do
    case api_get("/me", access_token) do
      {:ok, %{} = profile} -> {:ok, profile}
      other -> other
    end
  end

  defp store(user_id, tokens, profile) do
    expires_at =
      DateTime.utc_now()
      |> DateTime.add(int(tokens["expires_in"], 3600), :second)
      |> DateTime.truncate(:second)

    attrs = %{
      user_id: user_id,
      provider: @provider,
      provider_uid: to_string(profile["id"] || ""),
      display_name: to_string(profile["display_name"] || ""),
      access_token: seal(tokens["access_token"]),
      refresh_token: seal(tokens["refresh_token"]),
      expires_at: expires_at,
      scopes: String.split(to_string(tokens["scope"] || ""), " ", trim: true)
    }

    %LinkedAccount{}
    |> LinkedAccount.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:provider_uid, :display_name, :access_token, :refresh_token, :expires_at, :scopes, :updated_at]},
      conflict_target: [:user_id, :provider]
    )
  end

  @doc """
  A currently-valid access token for `user_id`, refreshing if needed.

  `{:error, :not_connected}` when there is no connection, `{:error, :revoked}`
  when Spotify has rejected the refresh token (the user disconnected on their
  side) — in which case the row is deleted so the UI stops claiming a
  connection that no longer exists.
  """
  def access_token(user_id) do
    case get_account(user_id) do
      nil ->
        {:error, :not_connected}

      account ->
        if fresh?(account) do
          {:ok, open(account.access_token)}
        else
          refresh(account)
        end
    end
  end

  defp fresh?(%{expires_at: nil}), do: false

  defp fresh?(%{expires_at: exp}) do
    DateTime.compare(exp, DateTime.utc_now() |> DateTime.add(@expiry_skew, :second)) == :gt
  end

  defp refresh(account) do
    refresh_token = open(account.refresh_token)

    if refresh_token == "" do
      {:error, :not_connected}
    else
      case post_token(%{"grant_type" => "refresh_token", "refresh_token" => refresh_token}) do
        {:ok, tokens} ->
          expires_at =
            DateTime.utc_now()
            |> DateTime.add(int(tokens["expires_in"], 3600), :second)
            |> DateTime.truncate(:second)

          # Spotify usually omits refresh_token on a refresh; keep the existing
          # one when it does, or we'd blank it and force a reconnect.
          new_refresh =
            case tokens["refresh_token"] do
              t when is_binary(t) and t != "" -> seal(t)
              _ -> account.refresh_token
            end

          {:ok, updated} =
            account
            |> LinkedAccount.changeset(%{
              access_token: seal(tokens["access_token"]),
              refresh_token: new_refresh,
              expires_at: expires_at
            })
            |> Repo.update()

          {:ok, open(updated.access_token)}

        {:error, :invalid_grant} ->
          # The user revoked us in their Spotify settings. Stop pretending.
          Repo.delete(account)
          invalidate(account.user_id)
          {:error, :revoked}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # ====================================================================
  # READS
  # ====================================================================

  @doc """
  What `user_id` is listening to right now, as a flat, already-narrowed map.

  Falls back to the most recent track when nothing is playing, flagged
  `"playing" => false` — a profile that reads "nothing playing" the moment
  someone pauses is worse than one that says what they last played.

  Always returns a map with every key present (never nil, never a bare error),
  because this feeds a topic that a page binds to directly.
  """
  def now_playing(user_id) do
    case access_token(user_id) do
      {:ok, token} -> do_now_playing(token)
      {:error, _} -> not_connected_payload()
    end
  end

  defp do_now_playing(token) do
    case api_get("/me/player/currently-playing", token) do
      # 204 = nothing playing. Req gives us an empty body.
      {:ok, %{"item" => item}} when is_map(item) ->
        track_payload(item, true)

      _ ->
        case api_get("/me/player/recently-played?limit=1", token) do
          {:ok, %{"items" => [%{"track" => track} | _]}} when is_map(track) ->
            track_payload(track, false)

          _ ->
            empty_payload(true)
        end
    end
  end

  defp track_payload(track, playing?) do
    album = track["album"] || %{}
    artwork = album["images"] |> List.wrap() |> List.first() || %{}

    artists =
      track["artists"]
      |> List.wrap()
      |> Enum.map(&to_string(&1["name"] || ""))
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(", ")

    %{
      "connected" => true,
      "playing" => playing?,
      "found" => true,
      "title" => to_string(track["name"] || ""),
      "artist" => artists,
      "album" => to_string(album["name"] || ""),
      "artwork" => to_string(artwork["url"] || ""),
      "url" => get_in(track, ["external_urls", "spotify"]) || "",
      "preview_url" => to_string(track["preview_url"] || ""),
      "duration_ms" => int(track["duration_ms"], 0)
    }
  end

  defp empty_payload(connected?) do
    %{
      "connected" => connected?,
      "playing" => false,
      "found" => false,
      "title" => "",
      "artist" => "",
      "album" => "",
      "artwork" => "",
      "url" => "",
      "preview_url" => "",
      "duration_ms" => 0
    }
  end

  defp not_connected_payload, do: empty_payload(false)

  defp api_get(path, token) do
    case Req.get(@api <> path,
           headers: [{"authorization", "Bearer #{token}"}],
           receive_timeout: @http_timeout,
           retry: false
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %{status: 204}} -> {:error, :no_content}
      {:ok, %{status: 401}} -> {:error, :unauthorized}
      {:ok, %{status: 429}} -> {:error, :rate_limited}
      {:ok, %{status: status}} -> {:error, {:http, status}}
      {:error, _} -> {:error, :unavailable}
    end
  end

  # ====================================================================
  # CONNECTION STATE (what the rest of the app asks)
  # ====================================================================

  @doc "True when this user has a live Spotify connection. Backs $context.connected_spotify."
  def connected?(user_id) when is_integer(user_id), do: get_account(user_id) != nil
  def connected?(_), do: false

  # Both of the below feed $context, which is rebuilt on EVERY dispatch — an
  # uncached DB hit (let alone an uncached Spotify API call) per button press
  # would be a self-inflicted load problem. TTLs are deliberately short: a
  # profile song that lags reality by half a minute reads as live, and one that
  # costs an API round-trip per tap does not.

  @connected_ttl_ms 60_000
  @now_playing_ttl_ms 30_000
  @cache :spotify_cache

  @doc "Cached `connected?/1` for the per-dispatch $context path."
  def connected_cached?(user_id) when is_integer(user_id) do
    case Autogenesis.BoundedCache.get(@cache, {:connected, user_id}) do
      {:ok, v} ->
        v

      :miss ->
        v = connected?(user_id)
        Autogenesis.BoundedCache.put(@cache, {:connected, user_id}, v, @connected_ttl_ms, 5_000)
        v
    end
  end

  def connected_cached?(_), do: false

  @doc """
  Cached `now_playing/1`. Only ever called for a build's OWNER, and only when
  the tree actually contains a now_playing MediaCard — see BuildChannel.
  """
  def now_playing_cached(user_id) when is_integer(user_id) do
    case Autogenesis.BoundedCache.get(@cache, {:now_playing, user_id}) do
      {:ok, v} ->
        v

      :miss ->
        v = now_playing(user_id)
        # Don't cache a transport blip as "not connected" for 30s — a failed
        # read should retry on the next dispatch, not stick.
        ttl = if v["connected"], do: @now_playing_ttl_ms, else: 5_000
        Autogenesis.BoundedCache.put(@cache, {:now_playing, user_id}, v, ttl, 5_000)
        v
    end
  end

  def now_playing_cached(_), do: not_connected_payload()

  @doc "Drop cached state for a user (called on connect/disconnect)."
  def invalidate(user_id) when is_integer(user_id) do
    Autogenesis.BoundedCache.delete(@cache, {:connected, user_id})
    Autogenesis.BoundedCache.delete(@cache, {:now_playing, user_id})
    :ok
  end

  def invalidate(_), do: :ok

  @doc "Connection summary for the settings screen. Never includes a token."
  def status(user_id) do
    case get_account(user_id) do
      nil ->
        %{"connected" => false, "display_name" => "", "connected_at" => "", "configured" => configured?()}

      a ->
        %{
          "connected" => true,
          "display_name" => a.display_name || "",
          "connected_at" => a.inserted_at && NaiveDateTime.to_iso8601(a.inserted_at),
          "configured" => configured?()
        }
    end
  end

  @doc """
  Disconnect. Spotify has no token-revocation endpoint, so this deletes our
  copy — which is the whole of our access. Users can also revoke at
  spotify.com/account/apps, and `refresh/1` handles that arriving out of band.
  """
  def disconnect(user_id) when is_integer(user_id) do
    from(l in LinkedAccount, where: l.user_id == ^user_id and l.provider == @provider)
    |> Repo.delete_all()

    invalidate(user_id)
    :ok
  end

  def disconnect(_), do: :ok

  defp get_account(user_id) when is_integer(user_id) do
    Repo.get_by(LinkedAccount, user_id: user_id, provider: @provider)
  end

  defp get_account(_), do: nil

  # ====================================================================
  # SEALING — AES-256-GCM under a secret_key_base-derived key
  # ====================================================================

  defp seal(nil), do: nil
  defp seal(""), do: nil

  defp seal(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(12)

    {ct, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, seal_key(), iv, plaintext, <<>>, true)

    Base.encode64(iv <> tag <> ct)
  end

  defp open(nil), do: ""
  defp open(""), do: ""

  defp open(sealed) when is_binary(sealed) do
    # NOTE THE ARITY: encryption is crypto_one_time_aead/6 (last arg `true`),
    # decryption is /7 — cipher, key, iv, ciphertext, aad, TAG, false. Calling
    # the 6-arg form with the tag in the aad slot doesn't fail to decrypt, it
    # raises FunctionClauseError, which would bypass the rescue below and 500
    # the request instead of degrading to "not connected".
    with {:ok, <<iv::binary-12, tag::binary-16, ct::binary>>} <- Base.decode64(sealed),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, seal_key(), iv, ct, <<>>, tag, false) do
      plain
    else
      _ ->
        # Almost always a secret_key_base rotation. Degrade to "not connected"
        # rather than crashing whatever page asked.
        Logger.warning("[spotify] could not open a stored token (secret_key_base rotated?)")
        ""
    end
  end

  defp seal_key do
    base =
      Application.get_env(:autogenesis, AutogenesisWeb.Endpoint, [])
      |> Keyword.get(:secret_key_base) || "autogenesis-dev-secret-key-base-fallback"

    :crypto.hash(:sha256, "spotify.linked_account.v1" <> base)
  end

  # ====================================================================

  defp int(v, _default) when is_integer(v), do: v

  defp int(v, default) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> default
    end
  end

  defp int(_, default), do: default
end
