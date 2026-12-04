defmodule Autogenesis.Accounts.OAuth do
  @moduledoc """
  Sign in with Google / Sign in with Apple.

  The client (iOS, Android, or web) runs the provider's own flow and sends us
  the resulting ID TOKEN — a JWT the provider signed. THIS MODULE IS THE TRUST
  BOUNDARY. It verifies that signature against the provider's published keys
  and checks every claim that matters before any account is touched. Nothing
  here trusts a field the client could have written: the client supplies a
  token and nothing else, and even the email is only believed because the
  provider signed a claim saying it verified it.

  ## Why ID tokens rather than an access token + userinfo call
  An ID token is self-contained and signed, so a sign-in costs one cached JWKS
  lookup instead of a round trip to the provider. It is also the only thing
  Apple hands back on the native path.

  ## Identity resolution, and why it is not the email
  Lookup is by `{provider, sub}`. `sub` is stable for the life of the provider
  account and unique within that provider. An EMAIL IS NOT AN IDENTITY: people
  change them, providers recycle them, and an address on an unverified provider
  account proves nothing about who controls the inbox.

  So the ladder is:

    1. `{provider, sub}` already linked -> that user. Always. Even if the email
       on the token now differs from the one we stored.
    2. Not linked, and the provider ASSERTS THE EMAIL IS VERIFIED, and a local
       account holds that address -> link and sign in (the auto-link policy).
    3. Not linked, no local account with that address -> create one, confirmed.
    4. Not linked, a local account holds the address, but the provider did NOT
       verify it -> REFUSED. Treating an unverified provider email as proof of
       ownership is the classic account-takeover path: anyone can put your
       address on a provider account they control. Returning an error here is
       the whole point of the policy.

  Apple sends `email_verified` as a STRING on some paths and a boolean on
  others; both spellings are accepted. Apple private-relay addresses
  (`@privaterelay.appleid.com`) are accepted as verified because Apple only
  ever issues addresses it controls.

  ## Configuration
  Audiences are the OAuth client IDs this server will accept a token for. A
  token minted for someone else's app must never sign a user in here, so an
  empty audience list REFUSES EVERYTHING rather than defaulting open.

      config :autogenesis, Autogenesis.Accounts.OAuth,
        google_audiences: ["<web-client-id>", "<ios-client-id>", "<android-client-id>"],
        apple_audiences: ["com.mimiapps.mimi", "<services-id-for-web>"]
  """

  require Logger

  alias Autogenesis.{Accounts, BoundedCache, Repo}
  alias Autogenesis.Accounts.{User, UserIdentity}

  @cache :oauth_jwks_cache
  # Providers rotate signing keys on the order of days; a short TTL keeps a
  # rotation from locking sign-in out for long, and a cache MISS on an unknown
  # kid re-fetches immediately anyway (see fetch_key/2).
  @jwks_ttl_ms :timer.hours(6)
  @http_timeout 5_000
  # Tolerance for clock skew between us and the provider.
  @leeway_seconds 60

  @google_jwks "https://www.googleapis.com/oauth2/v3/certs"
  @apple_jwks "https://appleid.apple.com/auth/keys"
  @google_issuers ["https://accounts.google.com", "accounts.google.com"]
  @apple_issuers ["https://appleid.apple.com"]

  @doc """
  Verify an ID token and resolve it to a user, creating or linking as the
  policy above dictates.

  Options:
    * `:nonce` — when the client generated one, the value it used. Checked
      against the token's `nonce` claim. Omit only where the platform flow
      cannot carry one.

  Returns `{:ok, user, :signed_in | :linked | :registered}` so the caller can
  report the right funnel event, or `{:error, reason}`.
  """
  def sign_in(provider, id_token, opts \\ [])

  def sign_in(provider, id_token, opts)
      when provider in ["google", "apple"] and is_binary(id_token) and id_token != "" do
    with {:ok, claims} <- verify(provider, id_token, opts),
         {:ok, sub} <- require_sub(claims) do
      resolve(provider, sub, claims)
    end
  end

  def sign_in(_provider, _id_token, _opts), do: {:error, :bad_request}

  # ======================================================================
  # TOKEN VERIFICATION
  # ======================================================================

  @doc "Verify signature + claims. Exposed for tests; sign_in/3 is the entry point."
  def verify(provider, id_token, opts \\ []) do
    with {:ok, kid, alg} <- peek_header(id_token),
         :ok <- allowed_alg(alg),
         {:ok, jwk} <- fetch_key(provider, kid),
         {:ok, claims} <- verify_signature(jwk, alg, id_token),
         :ok <- check_issuer(provider, claims),
         :ok <- check_audience(provider, claims),
         :ok <- check_expiry(claims),
         :ok <- check_nonce(claims, opts[:nonce]) do
      {:ok, claims}
    end
  end

  # The header is UNVERIFIED at this point — it is read only to pick which
  # published key to check the signature with. Nothing else may be taken from it.
  # Decoded straight from the token's first segment rather than through
  # JOSE.JWT.peek_protected/1: that returns a %JOSE.JWS{} whose `alg` is an
  # internal tuple and whose `fields` map holds only the params JOSE did not
  # recognise, so reading "alg" back out of it is version-dependent. The header
  # is plain base64url JSON; decoding it here is unambiguous.
  defp peek_header(token) do
    with [header_b64 | _] <- String.split(token, "."),
         {:ok, json} <- Base.url_decode64(header_b64, padding: false),
         {:ok, %{"kid" => kid, "alg" => alg}} when is_binary(kid) and is_binary(alg) <-
           Jason.decode(json) do
      {:ok, kid, alg}
    else
      _ -> {:error, :malformed_token}
    end
  end

  # Both providers sign with RS256. Pinning it closes the "alg": "none" and
  # HMAC-confusion families outright rather than trusting the library's defaults.
  defp allowed_alg("RS256"), do: :ok
  defp allowed_alg(_), do: {:error, :unsupported_alg}

  defp verify_signature(jwk, alg, token) do
    case JOSE.JWT.verify_strict(jwk, [alg], token) do
      {true, %JOSE.JWT{fields: claims}, _jws} -> {:ok, claims}
      _ -> {:error, :bad_signature}
    end
  rescue
    _ -> {:error, :bad_signature}
  end

  defp check_issuer(provider, %{"iss" => iss}) do
    if iss in issuers(provider), do: :ok, else: {:error, :bad_issuer}
  end

  defp check_issuer(_provider, _claims), do: {:error, :bad_issuer}

  defp issuers("google"), do: @google_issuers
  defp issuers("apple"), do: @apple_issuers

  # An empty configured audience list refuses everything. That is deliberate:
  # a misconfigured deploy must fail closed, never accept tokens minted for
  # some other application.
  defp check_audience(provider, %{"aud" => aud}) do
    allowed = audiences(provider)

    cond do
      allowed == [] -> {:error, :audience_not_configured}
      is_binary(aud) and aud in allowed -> :ok
      is_list(aud) and Enum.any?(aud, &(&1 in allowed)) -> :ok
      true -> {:error, :bad_audience}
    end
  end

  defp check_audience(_provider, _claims), do: {:error, :bad_audience}

  defp audiences(provider) do
    :autogenesis
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:"#{provider}_audiences", [])
    |> List.wrap()
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  defp check_expiry(%{"exp" => exp}) when is_integer(exp) do
    if exp + @leeway_seconds > System.system_time(:second),
      do: :ok,
      else: {:error, :token_expired}
  end

  defp check_expiry(_), do: {:error, :token_expired}

  # No expected nonce -> nothing to check (some platform flows cannot carry
  # one). An expected nonce that does NOT match is always fatal.
  defp check_nonce(_claims, nil), do: :ok
  defp check_nonce(%{"nonce" => n}, expected) when is_binary(n) and n == expected, do: :ok
  defp check_nonce(_claims, _expected), do: {:error, :bad_nonce}

  # ---- JWKS ----

  defp fetch_key(provider, kid) do
    case cached_keys(provider) do
      {:ok, keys} ->
        case find_kid(keys, kid) do
          nil ->
            # Unknown kid usually means the provider just rotated. Force one
            # refresh before giving up, so a rotation costs a request, not an
            # outage.
            with {:ok, fresh} <- refresh_keys(provider) do
              case find_kid(fresh, kid) do
                nil -> {:error, :unknown_key}
                key -> {:ok, JOSE.JWK.from_map(key)}
              end
            end

          key ->
            {:ok, JOSE.JWK.from_map(key)}
        end

      :error ->
        {:error, :jwks_unavailable}
    end
  end

  defp cached_keys(provider) do
    case BoundedCache.get(@cache, provider) do
      {:ok, keys} when is_list(keys) -> {:ok, keys}
      _ -> refresh_keys(provider) |> normalize_refresh()
    end
  end

  defp normalize_refresh({:ok, keys}), do: {:ok, keys}
  defp normalize_refresh(_), do: :error

  defp refresh_keys(provider) do
    url = jwks_url(provider)

    case Req.get(url, receive_timeout: @http_timeout, retry: false) do
      {:ok, %{status: 200, body: %{"keys" => keys}}} when is_list(keys) ->
        BoundedCache.put(@cache, provider, keys, @jwks_ttl_ms, 8)
        {:ok, keys}

      other ->
        Logger.error("[oauth] JWKS fetch failed for #{provider}: #{inspect(other)}")
        {:error, :jwks_unavailable}
    end
  rescue
    e ->
      Logger.error("[oauth] JWKS fetch crashed for #{provider}: #{inspect(e)}")
      {:error, :jwks_unavailable}
  end

  defp jwks_url("google"), do: @google_jwks
  defp jwks_url("apple"), do: @apple_jwks

  defp find_kid(keys, kid), do: Enum.find(keys, &(is_map(&1) and &1["kid"] == kid))

  # ======================================================================
  # IDENTITY RESOLUTION
  # ======================================================================

  defp require_sub(%{"sub" => sub}) when is_binary(sub) and sub != "", do: {:ok, sub}
  defp require_sub(_), do: {:error, :missing_subject}

  defp resolve(provider, sub, claims) do
    email = normalize_email(claims["email"])
    verified? = email_verified?(provider, claims, email)

    case get_identity(provider, sub) do
      %UserIdentity{user_id: user_id} = identity ->
        touch(identity)

        case Accounts.get_user(user_id) do
          %User{} = user -> {:ok, user, :signed_in}
          _ -> {:error, :user_missing}
        end

      nil ->
        link_or_register(provider, sub, email, verified?)
    end
  end

  defp link_or_register(_provider, _sub, nil, _verified?), do: {:error, :no_email}

  defp link_or_register(provider, sub, email, verified?) do
    case {Accounts.get_user_by_email(email), verified?} do
      {%User{} = user, true} ->
        with {:ok, _} <- create_identity(user, provider, sub, email),
             do: {:ok, user, :linked}

      # The address is spoken for and the provider would not vouch for it.
      # Refuse rather than link (takeover) or create (unique-email violation).
      {%User{}, false} ->
        {:error, :email_taken_unverified}

      {nil, _} ->
        register(provider, sub, email)
    end
  end

  defp register(provider, sub, email) do
    result =
      Repo.transaction(fn ->
        with {:ok, user} <- Accounts.register_user(%{"email" => email}),
             {:ok, user} <- Repo.update(User.confirm_changeset(user)),
             {:ok, _identity} <- create_identity(user, provider, sub, email) do
          user
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, user} -> {:ok, user, :registered}
      {:error, reason} -> {:error, reason}
    end
  end

  defp create_identity(%User{id: user_id}, provider, sub, email) do
    %UserIdentity{}
    |> UserIdentity.changeset(%{
      user_id: user_id,
      provider: provider,
      provider_uid: sub,
      email: email,
      last_used_at: now()
    })
    |> Repo.insert()
  end

  defp get_identity(provider, sub) do
    Repo.get_by(UserIdentity, provider: provider, provider_uid: sub)
  end

  defp touch(%UserIdentity{} = identity) do
    identity
    |> UserIdentity.changeset(%{last_used_at: now()})
    |> Repo.update()
  rescue
    _ -> :ok
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp normalize_email(email) when is_binary(email) do
    case email |> String.trim() |> String.downcase() do
      "" -> nil
      e -> e
    end
  end

  defp normalize_email(_), do: nil

  # Google states it plainly. Apple sends the same claim as a string on some
  # paths, and its private-relay addresses are Apple-controlled by definition.
  defp email_verified?(_provider, _claims, nil), do: false

  defp email_verified?("apple", claims, email) do
    truthy(claims["email_verified"]) or String.ends_with?(email, "@privaterelay.appleid.com")
  end

  defp email_verified?("google", claims, _email), do: truthy(claims["email_verified"])

  defp truthy(true), do: true
  defp truthy("true"), do: true
  defp truthy(_), do: false
end
