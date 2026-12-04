defmodule AutogenesisWeb.WellKnownController do
  use AutogenesisWeb, :controller

  # Serves the Apple AASA File.
  #
  # EVENTS PIVOT (Phase 1): /e/* joins /verify — a tapped share link opens
  # inside the app for people who have it (mobile web for everyone else).
  # The frontend nginx proxies /.well-known/ on the web apex and on every
  # slug subdomain to this route, forwarding the ORIGINAL host in
  # x-original-host; a slug host additionally claims its ROOT path (the
  # whole subdomain IS the page), while the apex claims only /verify and
  # /e/* so the marketing site keeps opening in the browser. The app's
  # entitlement claims applinks:mimi.example and applinks:*.mimi.example.
  def apple(conn, _params) do
    host =
      case get_req_header(conn, "x-original-host") do
        [h | _] when is_binary(h) and h != "" -> h
        _ -> conn.host || ""
      end

    # ADDRESS-PLAN: an event's address is /<handle>/<event>, two segments.
    # The web origin's own static folders are excluded FIRST (components are
    # read in order), so a privacy page still opens in the browser.
    base_components = [
      %{"/" => "/verify", "comment" => "Opens email login links in Mimi"},
      %{"/" => "/e/*", "comment" => "Opens shared event links inside Mimi"},
      %{"/" => "/privacy/*", "exclude" => true},
      %{"/" => "/support/*", "exclude" => true},
      %{"/" => "/icons/*", "exclude" => true},
      %{"/" => "/assets/*", "exclude" => true},
      %{"/" => "/canvaskit/*", "exclude" => true},
      %{"/" => "/share/*", "exclude" => true},
      %{"/" => "/*/*", "comment" => "Opens event addresses (mimi.example/<handle>/<event>)"}
    ]

    components =
      if slug_host?(host),
        do: base_components ++ [%{"/" => "/", "comment" => "A slug subdomain root IS the page"}],
        else: base_components

    json(conn, %{
      "applinks" => %{
        "details" => [
          %{
            "appIDs" => List.wrap(System.get_env("APPLE_APP_ID")),
            "components" => components
          }
        ]
      }
    })
  end

  # <slug>.mimi.example, excluding the apex/www/api hosts.
  defp slug_host?(host) do
    apex = Application.fetch_env!(:autogenesis, :public_web_base_url) |> URI.parse() |> Map.fetch!(:host)
    String.ends_with?(host, "." <> apex) and
      not Enum.member?(["www." <> apex, "api." <> apex], host)
  end

  # Serves the Android App Links File.
  #
  # UX-AUDIT-9 M3 — THE FINGERPRINT COMES FROM CONFIG, and until it is set
  # this file serves an EMPTY fingerprint list rather than a placeholder
  # string. The difference matters: Android treats a file listing a
  # fingerprint that does not match as a failed verification and gives the app
  # no claim to ANY of the paths the manifest declares — so every Mimi link on
  # Android fell to Chrome, the sign-in link included, which leaves a person
  # signed in to a browser beside an app that is still signed out on the same
  # device. An empty list fails the same way, but it fails HONESTLY, and
  # `fingerprints_configured?/0` below gives the release check something true
  # to assert on.
  #
  # Set it as a 32-pair colon-separated uppercase hex string, from the RELEASE
  # keystore (`keytool -list -v -keystore <release.jks> -alias <alias>`), or
  # from Play App Signing if Google holds the key — which is the usual case
  # and the usual way to get this wrong, since the upload key's fingerprint is
  # not the one that ships.
  def android(conn, _params) do
    json(conn, [
      %{
        "relation" => ["delegate_permission/common.handle_all_urls"],
        "target" => %{
          "namespace" => "android_app",
          "package_name" => package_name(),
          "sha256_cert_fingerprints" => fingerprints()
        }
      }
    ])
  end

  @doc """
  The release key fingerprints this deployment claims, `[]` when none is set.

  Read at request time rather than at compile time so a release can be
  configured without a rebuild.
  """
  def fingerprints do
    :autogenesis
    |> Application.get_env(:android_app_links, [])
    |> Keyword.get(:sha256_cert_fingerprints, [])
    |> List.wrap()
    |> Enum.filter(&valid_fingerprint?/1)
  end

  @doc """
  Is this deployment's Android App Links file actually capable of verifying?

  The whole failure mode is invisible on the server — the route answers 200
  with well-formed JSON either way — and only shows up on a device, which is
  why a placeholder survived in here. `SmokeCheck` asserts this.
  """
  def fingerprints_configured?, do: fingerprints() != []

  @doc "The Android package the links file claims."
  def package_name do
    :autogenesis
    |> Application.get_env(:android_app_links, [])
    |> Keyword.get(:package_name, "com.example.mimi")
  end

  # 32 colon-separated hex pairs, which is what a SHA-256 fingerprint is. A
  # value of any other shape is a placeholder, a truncated paste or the wrong
  # algorithm, and publishing it would break verification exactly as loudly as
  # publishing nothing while looking like it had been done.
  defp valid_fingerprint?(v) when is_binary(v),
    do: Regex.match?(~r/\A(?:[0-9A-Fa-f]{2}:){31}[0-9A-Fa-f]{2}\z/, String.trim(v))

  defp valid_fingerprint?(_), do: false
end
