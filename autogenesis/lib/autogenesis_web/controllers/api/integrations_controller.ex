defmodule AutogenesisWeb.Api.IntegrationsController do
  @moduledoc """
  Connect / inspect / disconnect third-party service accounts.

  THE TWO HALVES ARE DIFFERENT ANIMALS, which is why they sit in different
  router pipelines:

    * `start` and `status`/`disconnect` are ordinary authenticated API calls the
      Flutter client makes with `Authorization: Bearer <api session>`.
    * `callback` is a BROWSER redirect arriving from Spotify with no session, no
      bearer header and no CSRF token. It goes in the :interstitial pipeline for
      exactly the same reason `apple_callback` does. The signed `state` param —
      not the request context — is what binds it to a user.

  There is no auth PLUG in this codebase (the :api pipeline is `accepts` and
  nothing else), so bearer extraction is done per-action here, mirroring
  AuthController.
  """

  use AutogenesisWeb, :controller

  require Logger

  alias Autogenesis.Auth
  alias Autogenesis.Integrations.{Spotify, Zoom}

  # ====================================================================
  # AUTHENTICATED (Bearer)
  # ====================================================================

  @doc "Hand the client a URL to open. The client opens it in a browser/tab."
  def start(conn, %{"provider" => "spotify"}) do
    with {:ok, user_id} <- bearer_user_id(conn),
         {:ok, url} <- Spotify.authorize_url(user_id) do
      json(conn, %{url: url})
    else
      :error ->
        conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})

      {:error, :not_configured} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "Spotify isn't set up on this server yet.", code: "not_configured"})
    end
  end

  # CALLS-PLAN §3.1: the host's Zoom account, for the event's meeting.
  def start(conn, %{"provider" => "zoom"}) do
    with {:ok, user_id} <- bearer_user_id(conn),
         {:ok, url} <- Zoom.authorize_url(user_id) do
      json(conn, %{url: url})
    else
      :error ->
        conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})

      {:error, :not_configured} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{error: "Zoom isn't set up on this server yet.", code: "not_configured"})
    end
  end

  def start(conn, _), do: unknown_provider(conn)

  def status(conn, %{"provider" => "spotify"}) do
    case bearer_user_id(conn) do
      {:ok, user_id} -> json(conn, Spotify.status(user_id))
      :error -> conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})
    end
  end

  def status(conn, %{"provider" => "zoom"}) do
    case bearer_user_id(conn) do
      {:ok, user_id} -> json(conn, Zoom.status(user_id))
      :error -> conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})
    end
  end

  def status(conn, _), do: unknown_provider(conn)

  def disconnect(conn, %{"provider" => "spotify"}) do
    case bearer_user_id(conn) do
      {:ok, user_id} ->
        Spotify.disconnect(user_id)
        json(conn, %{connected: false})

      :error ->
        conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})
    end
  end

  def disconnect(conn, %{"provider" => "zoom"}) do
    case bearer_user_id(conn) do
      {:ok, user_id} ->
        Zoom.disconnect(user_id)
        json(conn, %{connected: false})

      :error ->
        conn |> put_status(:unauthorized) |> json(%{error: "Sign in first."})
    end
  end

  def disconnect(conn, _), do: unknown_provider(conn)

  # ====================================================================
  # BROWSER CALLBACK (no session — state is the binding)
  # ====================================================================

  def spotify_callback(conn, %{"code" => code, "state" => state}) do
    case Spotify.connect(code, state) do
      {:ok, _user_id, _name} ->
        redirect_result(conn, "connected")

      {:error, reason} ->
        Logger.warning("[spotify] connect failed: #{inspect(reason)}")
        redirect_result(conn, failure_reason(reason))
    end
  end

  # Spotify sends ?error=access_denied when the person hits Cancel.
  def spotify_callback(conn, %{"error" => _}), do: redirect_result(conn, "cancelled")
  def spotify_callback(conn, _), do: redirect_result(conn, "failed")

  def zoom_callback(conn, %{"code" => code, "state" => state}) do
    case Zoom.connect(code, state) do
      {:ok, _user_id, _email} ->
        redirect_result(conn, "zoom", "connected")

      {:error, reason} ->
        Logger.warning("[zoom] connect failed: #{inspect(reason)}")
        redirect_result(conn, "zoom", failure_reason(reason))
    end
  end

  # Zoom sends ?error=access_denied when the person cancels.
  def zoom_callback(conn, %{"error" => _}), do: redirect_result(conn, "zoom", "cancelled")
  def zoom_callback(conn, _), do: redirect_result(conn, "zoom", "failed")

  defp failure_reason(:state_expired), do: "expired"
  defp failure_reason(:bad_state), do: "failed"
  defp failure_reason(:not_configured), do: "not_configured"
  defp failure_reason(_), do: "failed"

  # Land back in the SPA. The result rides the FRAGMENT — partly so it never
  # shows up in access logs (same posture as AuthController's
  # redirect_status/2), partly because that's the only query the app reads:
  # MaterialApp has no `routes:` table, so a path like /#/settings/connections
  # would resolve to `home:` anyway. Root + a fragment query is the honest
  # version of that. SpotifyConnectionCard re-fetches its status on resume, so
  # the card is already correct by the time the person looks at it.
  defp redirect_result(conn, result), do: redirect_result(conn, "spotify", result)

  defp redirect_result(conn, provider, result) do
    redirect(conn, external: "#{url_for(:frontend)}/#/?#{provider}=#{result}")
  end

  # ====================================================================
  # HELPERS
  # ====================================================================

  defp unknown_provider(conn) do
    conn |> put_status(:not_found) |> json(%{error: "Unknown provider."})
  end

  defp bearer_user_id(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token | _] when token != "" -> Auth.verify_app_bearer(token)
      _ -> :error
    end
  end

  defp url_for(which) do
    urls = Application.get_env(:autogenesis, :urls, [])

    Keyword.get(urls, which) ||
      case which do
        :backend -> System.get_env("BACKEND_URL") || "http://localhost:4000"
        :frontend -> System.get_env("FRONTEND_URL") || "http://localhost:3000"
      end
  end
end
