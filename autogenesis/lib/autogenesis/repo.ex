defmodule Autogenesis.Repo do
  use Ecto.Repo,
    otp_app: :autogenesis,
    adapter: Ecto.Adapters.Postgres
end
