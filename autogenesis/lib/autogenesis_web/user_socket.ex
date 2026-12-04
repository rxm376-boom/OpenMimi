defmodule AutogenesisWeb.UserSocket do
  use Phoenix.Socket

  require Logger

  channel "user:*", AutogenesisWeb.UserChannel
  channel "build:*", AutogenesisWeb.BuildChannel

  # Accepted `token` credentials, in Auth.verify_token/1 order: DB-backed API
  # session (revocable, sliding) → 2-minute socket handshake token → legacy
  # stateless token (pre-migration clients). The client also sends a VALIDATED
  # descriptor (platform/app_version/install_id/...) — the "Dart/3.12 (dart:io)"
  # User-Agent identifies every native platform at once, so attribution comes
  # from declared-and-validated params, never UA inference.
  @impl true
  def connect(%{"token" => token} = params, socket, _connect_info) do
    case Autogenesis.Auth.verify_token(token) do
      {:ok, user_id} ->
        socket =
          socket
          |> assign(:user_id, user_id)
          |> assign_observability(params)

        record_session_started(socket, params, user_id)
        {:ok, socket}

      :error ->
        :error
    end
  end

  # Public-link GUEST connection. The identity is a SERVER-SIGNED token (see
  # Auth.sign_guest/verify_guest): the client presents whatever signed token it
  # holds; we verify it and namespace the id ("guest:") so a guest can never
  # collide with — or impersonate — an integer account id.
  #
  # A missing / empty / invalid / LEGACY-raw token is NOT trusted — we mint a
  # FRESH signed identity and stash the token to hand back on channel join. This
  # is what closes the impersonation vector: presenting another guest's leaked raw
  # id no longer grants that identity, it just yields a brand-new one. Real
  # authorization still lives in BuildChannel.
  def connect(%{"guest" => token} = params, socket, _connect_info)
      when is_binary(token) and token != "" do
    socket = assign_observability(socket, params)

    case Autogenesis.Auth.verify_guest(token) do
      {:ok, guest_id} -> {:ok, socket |> assign(:user_id, nil) |> assign(:guest_id, "guest:" <> guest_id)}
      :error -> {:ok, mint_guest(socket)}
    end
  end

  def connect(%{"guest" => _} = params, socket, _connect_info),
    do: {:ok, socket |> assign_observability(params) |> mint_guest()}

  def connect(_, _, _), do: :error

  # Fresh server-issued guest identity. The signed token is stashed in assigns so
  # the first channel join can return it for the client to persist and reuse.
  #
  # `user_id: nil` is assigned EXPLICITLY on every guest socket (here and in
  # the verified-token clause above): dozens of BuildChannel handlers read
  # `socket.assigns.user_id` with strict access, written when only authed
  # sockets could reach them. Under guest-by-possession (events pivot) guests
  # reach those handlers too, and a missing key is a KeyError that KILLS the
  # channel process — the client sees the drop as a denial and shows the
  # ask-to-join gate right after a successful join. With the key present-but-
  # nil, the existing nil/owner? guards do their job instead.
  defp mint_guest(socket) do
    guest_id = Ecto.UUID.generate()

    socket
    |> assign(:user_id, nil)
    |> assign(:guest_id, "guest:" <> guest_id)
    |> assign(:issued_guest_token, Autogenesis.Auth.sign_guest(guest_id))
  end

  # ======================================================================
  # OBSERVABILITY — per-connection correlation id + validated descriptor.
  # conn_id ties every user:*/build:* join from this websocket together in
  # logs (see Autogenesis.Obs.channel_meta), replacing IP archaeology.
  # ======================================================================
  @platforms ~w(ios android web windows macos linux)
  @channels ~w(appstore testflight play sideload web dev)

  defp assign_observability(socket, params) do
    socket
    |> assign(:conn_id, Ecto.UUID.generate())
    |> assign(:client, %{
      platform: enum_param(params["platform"], @platforms),
      app_version: str_param(params["app_version"]),
      os_version: str_param(params["os_version"]),
      dist_channel: enum_param(params["dist_channel"], @channels),
      install_id: str_param(params["install_id"]),
      client_session_id: str_param(params["client_session_id"])
    })
  end

  defp enum_param(v, allowed) when is_binary(v) do
    v = v |> String.downcase() |> String.trim()
    if v in allowed, do: v, else: "unknown"
  end

  defp enum_param(_, _), do: "unknown"

  defp str_param(v) when is_binary(v) and v != "", do: String.slice(v, 0, 120)
  defp str_param(_), do: nil

  # session_started funnel event + installations upsert. Best-effort — a
  # metrics hiccup must never refuse a connect. Fires on every (re)connect;
  # reconnects are cheap rows and are themselves signal.
  defp record_session_started(socket, _params, user_id) do
    client = socket.assigns[:client] || %{}

    Autogenesis.Funnel.track("session_started", %{
      user_id: user_id,
      conn_id: socket.assigns[:conn_id],
      install_id: client[:install_id],
      client_session_id: client[:client_session_id],
      platform: client[:platform],
      app_version: client[:app_version],
      dist_channel: client[:dist_channel]
    })

    upsert_installation(client, user_id)
  rescue
    _ -> :ok
  end

  # The installations table answers what App Store Connect can't: first
  # launches (new install_id), reinstalls (new install_id, same user),
  # TestFlight vs App Store (dist_channel), authenticated devices.
  defp upsert_installation(%{install_id: install_id} = client, user_id)
       when is_binary(install_id) do
    now = DateTime.utc_now(:second)

    Autogenesis.Repo.insert_all(
      "installations",
      [
        %{
          install_id: install_id,
          user_id: user_id,
          platform: client[:platform] || "unknown",
          app_version: client[:app_version],
          os_version: client[:os_version],
          dist_channel: client[:dist_channel] || "unknown",
          first_seen_at: now,
          last_seen_at: now
        }
      ],
      on_conflict: [
        set: [
          user_id: user_id,
          platform: client[:platform] || "unknown",
          app_version: client[:app_version],
          os_version: client[:os_version],
          dist_channel: client[:dist_channel] || "unknown",
          last_seen_at: now
        ]
      ],
      conflict_target: :install_id
    )

    :ok
  rescue
    _ -> :ok
  end

  defp upsert_installation(_, _), do: :ok

  @impl true
  def id(socket) do
    case socket.assigns do
      %{user_id: user_id} when not is_nil(user_id) -> "user_socket:#{user_id}"
      %{guest_id: guest_id} -> "guest_socket:#{guest_id}"
      _ -> nil
    end
  end
end
