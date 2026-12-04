defmodule Autogenesis.Integrations.Zoom do
  @moduledoc """
  CALLS-PLAN §3 — a host's Zoom account: the OAuth connection, token custody,
  and the handful of Zoom calls the event's meeting needs.

  Built on `Integrations.Spotify`'s shape, and for its reasons: a connection is
  NEVER an identity (its own `linked_accounts` row, never a way to sign in),
  tokens are sealed at rest (AES-256-GCM under a `secret_key_base`-derived key
  of its own), the callback is bound to the account that started it by a
  signed `state`, and nothing here reaches generated AST logic.

  ## Two differences from Spotify

    * ZOOM ROTATES REFRESH TOKENS. Every refresh returns a new refresh token
      and the old one dies, so two refreshes racing would leave the loser
      holding a dead token – and Spotify's "invalid_grant means they revoked
      us" rule would then delete a perfectly good connection. A refresh here
      runs inside a transaction holding the row's lock (`SELECT … FOR
      UPDATE`), re-reads the row, and only refreshes if it is still stale.
    * ZOOM CAN TELL US A HOST LEFT. The `app_deauthorized` webhook deletes the
      connection (`forget_zoom_user/1`) – a marketplace requirement, and the
      honest thing anyway.

  ## The HTTP seam

  Every request goes through `transport().request/1` with Req options, so the
  tests can stand in a Zoom that refuses what the real one refuses
  (`Autogenesis.Integrations.Zoom.Transport` in production). Deliberately bare
  Req, not ProviderHTTP: these are interactive, one-shot host actions, and a
  circuit breaker refusing "Create the Zoom meeting" would be an error the host
  can do nothing about.
  """

  require Logger

  import Ecto.Query

  alias Autogenesis.Accounts.LinkedAccount
  alias Autogenesis.Repo

  @provider "zoom"

  @authorize_url "https://zoom.us/oauth/authorize"
  @token_url "https://zoom.us/oauth/token"
  @revoke_url "https://zoom.us/oauth/revoke"
  @api "https://api.zoom.us/v2"

  @state_salt "zoom_oauth_state"
  @state_max_age 600

  # Refresh a minute before nominal expiry (Zoom's access tokens last an hour).
  @expiry_skew 60

  # ====================================================================
  # CONFIG
  # ====================================================================

  @doc "True when client credentials are configured."
  def configured?, do: is_binary(client_id()) and is_binary(client_secret())

  defp cfg, do: Application.get_env(:autogenesis, __MODULE__, [])
  defp client_id, do: cfg()[:client_id]
  defp client_secret, do: cfg()[:client_secret]
  defp redirect_uri, do: cfg()[:redirect_uri]

  @doc "The app's webhook Secret Token, or nil (then every webhook is refused)."
  def webhook_secret, do: cfg()[:webhook_secret]

  defp transport, do: Application.get_env(:autogenesis, :zoom_transport, Autogenesis.Integrations.Zoom.Transport)

  # ====================================================================
  # CONNECTING
  # ====================================================================

  @doc "The URL to send `user_id` to, or `{:error, :not_configured}`."
  def authorize_url(user_id) when is_integer(user_id) do
    if configured?() do
      state = Phoenix.Token.sign(AutogenesisWeb.Endpoint, @state_salt, %{uid: user_id})

      query =
        URI.encode_query(%{
          "response_type" => "code",
          "client_id" => client_id(),
          "redirect_uri" => redirect_uri(),
          "state" => state
        })

      {:ok, @authorize_url <> "?" <> query}
    else
      {:error, :not_configured}
    end
  end

  def authorize_url(_), do: {:error, :not_configured}

  @doc "Complete the flow. `{:ok, user_id, email}` or `{:error, reason}`."
  def connect(code, state) when is_binary(code) and is_binary(state) do
    with {:ok, user_id} <- verify_state(state),
         {:ok, tokens} <- post_token(%{"grant_type" => "authorization_code", "code" => code, "redirect_uri" => redirect_uri()}),
         {:ok, me} <- api(:get, "/users/me", tokens["access_token"]),
         {:ok, _row} <- store(user_id, tokens, me) do
      Autogenesis.Funnel.track("zoom_connected", %{user_id: user_id, props: %{"door" => "settings", "licensed" => me["type"] != 1}})
      {:ok, user_id, to_string(me["email"] || "")}
    end
  end

  def connect(_, _), do: {:error, :bad_request}

  defp verify_state(state) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @state_salt, state, max_age: @state_max_age) do
      {:ok, %{uid: uid}} when is_integer(uid) -> {:ok, uid}
      {:error, :expired} -> {:error, :state_expired}
      _ -> {:error, :bad_state}
    end
  end

  defp store(user_id, tokens, me) do
    %LinkedAccount{}
    |> LinkedAccount.changeset(%{
      user_id: user_id,
      provider: @provider,
      provider_uid: to_string(me["id"] || ""),
      display_name: to_string(me["email"] || me["display_name"] || ""),
      access_token: seal(tokens["access_token"]),
      refresh_token: seal(tokens["refresh_token"]),
      expires_at: expires_at(tokens),
      scopes: String.split(to_string(tokens["scope"] || ""), [" ", ","], trim: true)
    })
    |> Repo.insert(
      on_conflict: {:replace, [:provider_uid, :display_name, :access_token, :refresh_token, :expires_at, :scopes, :updated_at]},
      conflict_target: [:user_id, :provider]
    )
  end

  @doc "True when this user has a Zoom connection."
  def connected?(user_id) when is_integer(user_id), do: get_account(user_id) != nil
  def connected?(_), do: false

  @doc "Connection summary for Profile settings. Never a token."
  def status(user_id) do
    case get_account(user_id) do
      nil ->
        %{"connected" => false, "account" => "", "configured" => configured?()}

      a ->
        %{"connected" => true, "account" => a.display_name || "", "configured" => configured?()}
    end
  end

  @doc "Disconnect: revoke at Zoom (best effort) and delete our copy."
  def disconnect(user_id) when is_integer(user_id) do
    case get_account(user_id) do
      nil ->
        :ok

      account ->
        _ = post_form(@revoke_url, %{"token" => open(account.access_token)})
        Repo.delete(account)
        Autogenesis.Funnel.track("zoom_disconnected", %{user_id: user_id, props: %{"door" => "settings"}})
        :ok
    end
  end

  def disconnect(_), do: :ok

  @doc """
  Zoom's `app_deauthorized`: the Zoom user removed the app on their side.
  Every connection to that Zoom user goes.
  """
  def forget_zoom_user(zoom_user_id) when is_binary(zoom_user_id) and zoom_user_id != "" do
    from(l in LinkedAccount, where: l.provider == @provider and l.provider_uid == ^zoom_user_id)
    |> Repo.delete_all()

    :ok
  end

  def forget_zoom_user(_), do: :ok

  @doc "The Mimi account connected to this Zoom user, or nil."
  def user_for_zoom_id(zoom_user_id) when is_binary(zoom_user_id) and zoom_user_id != "" do
    from(l in LinkedAccount,
      where: l.provider == @provider and l.provider_uid == ^zoom_user_id,
      select: l.user_id,
      limit: 1
    )
    |> Repo.one()
  end

  def user_for_zoom_id(_), do: nil

  defp get_account(user_id) when is_integer(user_id),
    do: Repo.get_by(LinkedAccount, user_id: user_id, provider: @provider)

  defp get_account(_), do: nil

  # ====================================================================
  # TOKENS
  # ====================================================================

  @doc """
  A valid access token for `user_id`: `{:ok, token}`, `{:error, :not_connected}`,
  or `{:error, :revoked}` (Zoom refused the refresh token – the connection is
  deleted so nothing keeps claiming it).
  """
  def access_token(user_id) do
    case get_account(user_id) do
      nil -> {:error, :not_connected}
      account -> if fresh?(account), do: {:ok, open(account.access_token)}, else: refresh(user_id)
    end
  end

  defp fresh?(%{expires_at: nil}), do: false
  defp fresh?(%{expires_at: exp}), do: DateTime.compare(exp, DateTime.add(DateTime.utc_now(), @expiry_skew, :second)) == :gt

  defp refresh(user_id) do
    result = refresh_locked(user_id)

    # Deleted OUTSIDE the transaction: a delete inside it would be undone by
    # the very rollback that reports the refusal.
    if result == {:error, :revoked} do
      from(l in LinkedAccount, where: l.user_id == ^user_id and l.provider == @provider) |> Repo.delete_all()
    end

    result
  end

  defp refresh_locked(user_id) do
    Repo.transaction(fn ->
      account =
        from(l in LinkedAccount, where: l.user_id == ^user_id and l.provider == @provider, lock: "FOR UPDATE")
        |> Repo.one()

      cond do
        is_nil(account) ->
          Repo.rollback(:not_connected)

        # Somebody else refreshed while we waited for the lock.
        fresh?(account) ->
          open(account.access_token)

        true ->
          case post_token(%{"grant_type" => "refresh_token", "refresh_token" => open(account.refresh_token)}) do
            {:ok, tokens} ->
              {:ok, updated} =
                account
                |> LinkedAccount.changeset(%{
                  access_token: seal(tokens["access_token"]),
                  refresh_token: seal(tokens["refresh_token"]) || account.refresh_token,
                  expires_at: expires_at(tokens)
                })
                |> Repo.update()

              open(updated.access_token)

            {:error, :invalid_grant} ->
              Repo.rollback(:revoked)

            {:error, reason} ->
              Repo.rollback(reason)
          end
      end
    end)
  end

  defp post_token(form), do: post_form(@token_url, form)

  defp post_form(url, form) do
    basic = Base.encode64("#{client_id()}:#{client_secret()}")

    case transport().request(method: :post, url: url, form: form, headers: [{"authorization", "Basic #{basic}"}]) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, if(is_map(body), do: body, else: %{})}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("[zoom] #{url} #{status}: #{inspect(body)}")

        case body do
          %{"error" => "invalid_grant"} -> {:error, :invalid_grant}
          %{"error" => "invalid_client"} -> {:error, :invalid_client}
          _ -> {:error, {:http, status}}
        end

      {:error, e} ->
        Logger.warning("[zoom] #{url} transport error: #{inspect(e)}")
        {:error, :unavailable}
    end
  end

  defp expires_at(tokens) do
    secs =
      case tokens["expires_in"] do
        n when is_integer(n) -> n
        s when is_binary(s) -> String.to_integer(s)
        _ -> 3600
      end

    DateTime.utc_now() |> DateTime.add(secs, :second) |> DateTime.truncate(:second)
  rescue
    _ -> DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
  end

  # ====================================================================
  # THE API — as the connected host
  # ====================================================================

  @doc "The host's own Zoom profile (`type` 1 is a free, unlicensed user)."
  def me(user_id), do: as(user_id, :get, "/users/me", nil)

  @doc "Create a meeting on the host's account. `params` is Zoom's meeting body."
  def create_meeting(user_id, params), do: as(user_id, :post, "/users/me/meetings", params)

  @doc "Change a meeting. `:ok` (Zoom answers 204)."
  def update_meeting(user_id, meeting_id, params) do
    case as(user_id, :patch, "/meetings/#{meeting_id}", params) do
      {:ok, _} -> :ok
      other -> other
    end
  end

  @doc """
  Delete a meeting WITHOUT Zoom's own cancellation email – Mimi's change notice
  already told the people who matter. A meeting already gone counts as done.
  """
  def delete_meeting(user_id, meeting_id) do
    case as(user_id, :delete, "/meetings/#{meeting_id}?schedule_for_reminder=false&cancel_meeting_reminder=false", nil) do
      {:ok, _} -> :ok
      {:error, {:http, 404, _}} -> :ok
      other -> other
    end
  end

  @doc "Register one person: `{:ok, %{\"registrant_id\", \"join_url\"}}`."
  def add_registrant(user_id, meeting_id, %{} = person),
    do: as(user_id, :post, "/meetings/#{meeting_id}/registrants", person)

  @doc """
  Everybody who was in one finished meeting instance, following Zoom's pages.
  `uuid` is the instance's UUID, double-encoded when Zoom's rule says so.
  """
  def past_participants(user_id, uuid) when is_binary(uuid) do
    path = "/past_meetings/#{encode_uuid(uuid)}/participants?page_size=300"
    collect(user_id, path, nil, [])
  end

  defp collect(user_id, path, token, acc) do
    full = if token in [nil, ""], do: path, else: path <> "&next_page_token=" <> URI.encode_www_form(token)

    case as(user_id, :get, full, nil) do
      {:ok, %{"participants" => rows} = body} when is_list(rows) ->
        acc = acc ++ rows

        case body["next_page_token"] do
          t when is_binary(t) and t != "" and length(acc) < 3000 -> collect(user_id, path, t, acc)
          _ -> {:ok, acc}
        end

      {:ok, _} ->
        {:ok, acc}

      other ->
        other
    end
  end

  # Zoom: a UUID that starts with "/" or contains "//" must be URL-encoded
  # twice; any other is encoded once.
  @doc false
  def encode_uuid(uuid) do
    once = URI.encode_www_form(uuid)
    if String.starts_with?(uuid, "/") or String.contains?(uuid, "//"), do: URI.encode_www_form(once), else: once
  end

  defp as(user_id, method, path, body) do
    with {:ok, token} <- access_token(user_id) do
      api(method, path, token, body)
    end
  end

  defp api(method, path, token, body \\ nil) do
    opts = [method: method, url: @api <> path, headers: [{"authorization", "Bearer #{token}"}]]
    opts = if is_map(body), do: Keyword.put(opts, :json, body), else: opts

    case transport().request(opts) do
      {:ok, %{status: status, body: resp}} when status in 200..299 ->
        {:ok, if(is_map(resp), do: resp, else: %{})}

      {:ok, %{status: status, body: resp}} ->
        Logger.warning("[zoom] #{method} #{path} #{status}: #{inspect(resp)}")
        {:error, {:http, status, zoom_code(resp)}}

      {:error, e} ->
        Logger.warning("[zoom] #{method} #{path} transport error: #{inspect(e)}")
        {:error, :unavailable}
    end
  end

  defp zoom_code(%{"code" => c}), do: c
  defp zoom_code(_), do: nil

  # ====================================================================
  # SEALING — AES-256-GCM (see Integrations.Spotify for the arity note)
  # ====================================================================

  defp seal(nil), do: nil
  defp seal(""), do: nil

  defp seal(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(12)
    {ct, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, seal_key(), iv, plaintext, <<>>, true)
    Base.encode64(iv <> tag <> ct)
  end

  defp open(nil), do: ""
  defp open(""), do: ""

  defp open(sealed) when is_binary(sealed) do
    with {:ok, <<iv::binary-12, tag::binary-16, ct::binary>>} <- Base.decode64(sealed),
         plain when is_binary(plain) <- :crypto.crypto_one_time_aead(:aes_256_gcm, seal_key(), iv, ct, <<>>, tag, false) do
      plain
    else
      _ ->
        Logger.warning("[zoom] could not open a stored token (secret_key_base rotated?)")
        ""
    end
  end

  defp seal_key do
    base =
      Application.get_env(:autogenesis, AutogenesisWeb.Endpoint, [])
      |> Keyword.get(:secret_key_base) || "autogenesis-dev-secret-key-base-fallback"

    :crypto.hash(:sha256, "zoom.linked_account.v1" <> base)
  end
end

defmodule Autogenesis.Integrations.Zoom.Transport do
  @moduledoc "The real HTTP under `Integrations.Zoom` – bare Req, no retries, 8 s."
  def request(opts), do: Req.request(Keyword.merge([retry: false, receive_timeout: 8_000], opts))
end
