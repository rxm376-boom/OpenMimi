defmodule Autogenesis.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
    warn_unverifiable_app_links()

    children = [
      AutogenesisWeb.Telemetry,
      Autogenesis.Repo,
      {Ecto.Migrator,
      repos: Application.fetch_env!(:autogenesis, :ecto_repos), skip: skip_migrations?()},
      {DNSCluster, query: Application.get_env(:autogenesis, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Autogenesis.PubSub},
      {Oban, Application.fetch_env!(:autogenesis, Oban)},
      #{Cachex, name: :live_data_cache},
      # Owns the data layer's shared ETS tables (rate-limit buckets, circuit
      # breakers, bounded caches, warehouse single-flight locks). Must start
      # before anything that fetches external data.
      Autogenesis.Topics.TableOwner,
      Autogenesis.Topics.RateLimiter,
      # Abuse gate: per-user rate limits on user-generated writes to PUBLIC
      # builds (guestbook signs, dispatched actions, chat, open inputs).
      Autogenesis.SpamGuard,
      # Upload-time PDF→markdown transcription cache (one Haiku call per file;
      # the Cerebras build loop only ever sees the cached text).
      Autogenesis.PdfTranscripts,
      Autogenesis.Topics.Registry,
      {Registry, keys: :unique, name: Autogenesis.Topics.EvaluatorRegistry},
      Autogenesis.Topics.Supervisor,
      {DynamicSupervisor,
      strategy: :one_for_one, name: Autogenesis.Topics.EvaluatorSupervisor},
      # Per-build state-write serializers (see Builds.StateServer).
      {Registry, keys: :unique, name: Autogenesis.BuildStateRegistry},
      {DynamicSupervisor, strategy: :one_for_one, name: Autogenesis.BuildStateSupervisor},
      # Re-attach RuleEvaluators for persisted notification rules after a
      # restart (must come after Repo + the evaluator registry/supervisor).
      Autogenesis.Notifications.Rehydrator,
      {Finch, name: Autogenesis.Finch},
      # MEDIA-AUDIT S2: link previews, email headers and posters drawn once
      # per picture, a few at a time (Autogenesis.ShareArt).
      {Task.Supervisor, name: Autogenesis.ShareArt.Tasks},
      Autogenesis.ShareArt
    ] ++
      push_children() ++
      [
        # Start to serve requests, typically the last entry
        AutogenesisWeb.Endpoint
      ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Autogenesis.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Start Goth (service-account OAuth for FCM) ONLY when push is configured, so
  # the app boots fine without Firebase credentials. Once :fcm is set,
  # Autogenesis.Push.send_to_token resolves tokens via Goth.fetch(Autogenesis.Goth).
  defp push_children do
    case Autogenesis.Push.goth_source() do
      nil -> []
      source -> [{Goth, name: Autogenesis.Goth, source: source}]
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AutogenesisWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end

  # UX-AUDIT-9 M3 — SAY IT OUT LOUD AT BOOT, because nothing else ever will.
  #
  # An Android App Links file with no usable fingerprint answers 200 with
  # well-formed JSON, so the server looks fine; Android silently gives the app
  # no claim to any declared path and every Mimi link opens in Chrome. That
  # includes the sign-in link, which leaves a person signed in to a browser
  # beside an app that is still signed out on the same device — the state that
  # makes people give up. A placeholder string sat in that file for months
  # because the only place the failure is visible is a phone.
  #
  # Only in a RELEASE. In dev there is no release keystore to configure and a
  # warning on every `mix phx.server` is a warning nobody reads.
  defp warn_unverifiable_app_links do
    if System.get_env("RELEASE_NAME") != nil and
         not AutogenesisWeb.WellKnownController.fingerprints_configured?() do
      Logger.error("""
      ANDROID APP LINKS WILL NOT VERIFY: no valid release fingerprint is configured.

      /.well-known/assetlinks.json is being served with an empty fingerprint list, \
      so Android will treat #{AutogenesisWeb.WellKnownController.package_name()} as \
      having no claim to mimi.example — every event link, and the sign-in link, \
      will open in the browser instead of the app.

      Set config :autogenesis, :android_app_links, sha256_cert_fingerprints: ["AA:BB:…"] \
      with the RELEASE key's SHA-256 (Play App Signing's, when Google holds the key — \
      the upload key's is not the one that ships), as 32 colon-separated hex pairs.
      """)
    end
  rescue
    _ -> :ok
  end
end
