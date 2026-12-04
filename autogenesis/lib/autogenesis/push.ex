defmodule Autogenesis.Push do
  @moduledoc """
  Push-notification delivery (FCM for Android/web, APNs via FCM for iOS).

  Fully implemented (FCM HTTP v1), but GATED on configuration: until
  `config :autogenesis, :fcm` (project_id + service-account credentials) is set,
  `notify/3` logs and no-ops, so selecting "push" on a rule is harmless before
  push is switched on. Once configured, Goth (started in the supervision tree)
  mints a service-account token and `send_to_token/3` POSTs to the v1 endpoint.

  Remaining to actually deliver: the Firebase service-account env vars
  (FCM_PROJECT_ID + FCM_CREDENTIALS_JSON, see config/runtime.exs) and, for iOS,
  an APNs key uploaded to Firebase. Token registration works regardless.
  """

  import Ecto.Query
  require Logger
  alias Autogenesis.Repo

  @fcm_scope "https://www.googleapis.com/auth/firebase.messaging"

  @doc """
  Whether push SENDING is configured. Needs a Firebase service account + project
  id (config :autogenesis, :fcm, project_id: ..., credentials: %{...}). Token
  REGISTRATION works regardless — devices can register before sending is on.
  """
  def configured? do
    case Application.get_env(:autogenesis, :fcm) do
      %{project_id: pid, credentials: creds} when is_binary(pid) and is_map(creds) -> true
      _ -> false
    end
  end

  defp fcm_config, do: Application.get_env(:autogenesis, :fcm, %{})

  @doc """
  Register (or refresh) a device's push token for a user. Idempotent on the
  token (a token re-registers to its latest user/platform). Best-effort.
  """
  def register_token(user_id, token, platform)
      when is_integer(user_id) and is_binary(token) and token != "" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(
      "device_tokens",
      [
        %{
          user_id: user_id,
          token: token,
          platform: to_string(platform || "unknown"),
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: {:replace, [:user_id, :platform, :updated_at]},
      conflict_target: :token
    )

    :ok
  rescue
    e ->
      Logger.warning("Push.register_token failed: #{inspect(e)}")
      :error
  end

  def register_token(_, _, _), do: :error

  @doc """
  Send a push to all of a user's registered devices. No-ops (with a debug log)
  until push is configured.
  """
  def notify(user_id, title, body), do: notify(user_id, title, body, [])

  @doc """
  `notify/3` with options:

    * `:tag` — a COLLAPSE key. A device shows only the newest notification
      carrying a tag, so a lively event chat is one line on the lock screen
      that keeps updating rather than forty stacked ones.
    * `:data` — string-to-string map handed to the app verbatim, for routing
      a tap to the right place.
    * `:link` — UX-AUDIT-2 H1: where a tap on the WEB notification goes (the
      event's address). The installed app routes from `:data` itself.
    * `:image` — MEDIA-AUDIT U8: a picture shown in the notification (an https
      address with no credentials in it – every device fetches it itself).
  """
  def notify(user_id, title, body, opts) when is_list(opts) do
    if configured?() do
      # UX-AUDIT-4 H2: no push carries a web address. Applied HERE, the one
      # door every push leaves by – the notifications pipeline, the event
      # chat (`ChatDelivery`, where a guest can type a link) and held pushes
      # released after quiet hours – so no sender can skip it.
      title = Autogenesis.Notifications.push_text(title)
      body = Autogenesis.Notifications.push_text(body)

      user_id
      |> tokens_for()
      |> Enum.each(&send_to_token(&1, title, body, opts))

      :ok
    else
      Logger.debug("Push not configured — skipping push for user #{user_id}")
      :not_configured
    end
  end

  # Never the steward's (`Accounts.steward!/0`): it cannot sign in, so it
  # should have no device, and the join keeps that true at no extra query.
  defp tokens_for(user_id) do
    Repo.all(
      from(t in "device_tokens",
        join: u in "users",
        on: u.id == t.user_id,
        where: t.user_id == ^user_id and u.email != ^Autogenesis.Accounts.steward_email(),
        select: t.token
      )
    )
  rescue
    _ -> []
  end

  # FCM HTTP v1 send: a service-account OAuth token (via Goth, started in the
  # supervision tree when :fcm is configured) + a POST to the v1 endpoint.
  defp send_to_token(token, title, body, opts) do
    cfg = fcm_config()
    url = "https://fcm.googleapis.com/v1/projects/#{cfg.project_id}/messages:send"

    payload = %{message: message(token, title, body, opts)}

    with {:ok, %Goth.Token{token: access_token}} <- Goth.fetch(Autogenesis.Goth),
         {:ok, %Req.Response{status: status}} when status in 200..299 <-
           Req.post(url, auth: {:bearer, access_token}, json: payload, receive_timeout: 10_000) do
      :ok
    else
      {:ok, %Req.Response{status: 404}} ->
        # Stale/unregistered token — prune it so we stop trying.
        prune_token(token)
        :error

      other ->
        Logger.warning("FCM send failed: #{inspect(other)}")
        :error
    end
  rescue
    e ->
      Logger.warning("FCM send crashed: #{inspect(e)}")
      :error
  catch
    # Goth down or restarting is an EXIT, not an exception – and one push
    # must never take its caller with it (the countdown sweep sends for every
    # event in one pass). Time-travel test, Sep 30 2026.
    :exit, reason ->
      Logger.warning("FCM send exited: #{inspect(reason)}")
      :error
  end

  @doc """
  The FCM message for one device – pure, so what a push carries can be tested
  without sending one.
  """
  def message(token, title, body, opts \\ []) do
    %{
      token: token,
      notification: %{title: title, body: body}
    }
    |> put_collapse(Keyword.get(opts, :tag))
    |> put_link(Keyword.get(opts, :link))
    |> put_data(Keyword.get(opts, :data))
    |> put_mimi_icon(Keyword.get(opts, :data))
    |> put_image(Keyword.get(opts, :image))
  end

  # A PICTURE IN THE NOTIFICATION (MEDIA-AUDIT U8, Sep 28 2026). "Sam added 14
  # photos" with the first of them in it is the strongest pull back into an
  # event there is. FCM's `notification.image` shows it on Android and on the
  # web; iOS draws it only through a notification service extension, so APNs
  # is told the payload is mutable and handed the address – until the app ships
  # that extension an iPhone shows the words, exactly as before.
  defp put_image(message, "https://" <> _ = url) do
    notification = Map.put(message.notification, :image, url)

    # The web: the Firebase SDK in the service worker draws the notification
    # itself, from `webpush.notification` – said there too, beside the icon
    # and the collapse Topic already on it.
    webpush = Map.get(message, :webpush, %{})
    webpush = Map.put(webpush, :notification, webpush |> Map.get(:notification, %{}) |> Map.put(:image, url))

    apns = Map.get(message, :apns, %{})
    payload = Map.get(apns, :payload, %{})
    aps = payload |> Map.get(:aps, %{}) |> Map.put(:"mutable-content", 1)

    apns =
      apns
      |> Map.put(:payload, Map.put(payload, :aps, aps))
      |> Map.put(:fcm_options, %{image: url})

    message
    |> Map.put(:notification, notification)
    |> Map.put(:webpush, webpush)
    |> Map.put(:apns, apns)
  end

  defp put_image(message, _), do: message

  # THE MIMI STAR on a web push Mimi sent (owner, Sep 24 2026) – her words,
  # or her post in the event's chat. Only the WEB can show it: an installed
  # app's notification always wears the app's own icon. Anything that does
  # not say it is Mimi's keeps the browser's default.
  defp put_mimi_icon(message, data) do
    if Autogenesis.Attribution.from_mimi?(data) do
      webpush = Map.get(message, :webpush, %{})
      notification = Map.get(webpush, :notification, %{})
      icon = Autogenesis.Attribution.mimi_star_url()
      Map.put(message, :webpush, Map.put(webpush, :notification, Map.put(notification, :icon, icon)))
    else
      message
    end
  end

  # One tag, spelled for each platform FCM fans out to: Android's notification
  # tag, APNs' collapse id, and the web push topic.
  defp put_collapse(message, tag) when is_binary(tag) and tag != "" do
    Map.merge(message, %{
      android: %{notification: %{tag: tag}},
      apns: %{headers: %{"apns-collapse-id" => tag}},
      webpush: %{headers: %{"Topic" => String.slice(String.replace(tag, ~r/[^A-Za-z0-9_-]/, ""), 0, 32)}}
    })
  end

  defp put_collapse(message, _), do: message

  # UX-AUDIT-2 H1: a browser notification had nowhere to go when tapped. FCM
  # opens `fcm_options.link` itself on the web; merged beside the Topic header
  # a collapse tag may have put there.
  defp put_link(message, link) when is_binary(link) and link != "" do
    webpush = Map.get(message, :webpush, %{})
    Map.put(message, :webpush, Map.put(webpush, :fcm_options, %{link: link}))
  end

  defp put_link(message, _), do: message

  # FCM data values must be strings.
  defp put_data(message, %{} = data) when map_size(data) > 0 do
    Map.put(message, :data, Map.new(data, fn {k, v} -> {to_string(k), to_string(v)} end))
  end

  defp put_data(message, _), do: message

  @doc "The OAuth scope Goth must request for FCM (used when starting Goth)."
  def fcm_scope, do: @fcm_scope

  @doc "Service-account source for Goth, or nil when push isn't configured."
  def goth_source do
    case Application.get_env(:autogenesis, :fcm) do
      %{credentials: creds} when is_map(creds) ->
        {:service_account, creds, scopes: [@fcm_scope]}

      _ ->
        nil
    end
  end

  defp prune_token(token) do
    Repo.delete_all(from(t in "device_tokens", where: t.token == ^token))
  rescue
    _ -> :ok
  end
end
