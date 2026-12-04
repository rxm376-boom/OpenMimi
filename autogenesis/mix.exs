defmodule Autogenesis.MixProject do
  use Mix.Project

  def project do
    [
      app: :autogenesis,
      version: "0.1.0",
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Autogenesis.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:pbkdf2_elixir, "~> 2.0"},
      {:phoenix, "~> 1.8.7"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.16"},
      {:finch, "~> 0.16"},
      {:req, "~> 0.5"},
      # Service-account OAuth tokens for FCM HTTP v1 (push notifications).
      {:goth, "~> 1.4"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:floki, "~> 0.36.0"}, # For parsing HTML (scraping)
      {:uniq, "~> 0.6.0"},
      {:oban, "~> 2.17"},
      {:money, "~> 1.14"},
      {:earmark, "~> 1.4"},
      {:abacus, "~> 2.0"},
      #{:cachex, "~> 4.1"},
      {:cors_plug, "~> 3.0"},
      {:ex_aws, "~> 2.4"},
      {:ex_aws_s3, "~> 2.4"},
      {:sweet_xml, "~> 0.7"}, # Required by ex_aws
      {:jsonpatch, "~> 2.2"},
      # ID-token (JWT) verification for Sign in with Google / Apple. Already
      # present transitively via :goth; declared explicitly because
      # Accounts.OAuth depends on it directly and a transitive dep can vanish.
      {:jose, "~> 1.11"},
      # VIRTUAL-PLAN §M2 (the floor). A zoned event's .ics needs a real
      # VTIMEZONE, and a VTIMEZONE needs the tz database — there is no way to
      # know when America/Chicago changes offset without one. `tz` rather than
      # `tzdata` because it needs no auto-updating data store and no
      # supervision tree: it compiles the database in, which is what a
      # calendar file wants.
      {:tz, "~> 0.26"},
      # MEDIA-AUDIT U3 – the QR code on the poster and the printable flyer
      # (Autogenesis.QrCode). Pure Elixir, so it builds everywhere.
      {:eqrcode, "~> 0.2"},
      # Grid thumbnails (Autogenesis.Thumbnails). libvips, with prebuilt
      # binaries for Linux and macOS — and NONE for Windows, where compiling it
      # needs nmake and a local libvips. So :prod only: the Docker build gets
      # it, a Windows dev machine still compiles, and without it the /files
      # proxy serves originals exactly as before.
      {:vix, "~> 0.41", only: :prod}

    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind autogenesis", "esbuild autogenesis"],
      "assets.deploy": [
        "tailwind autogenesis --minify",
        "esbuild autogenesis --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
