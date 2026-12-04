defmodule Autogenesis.Repo.Migrations.AddDeviceAttribution do
  use Ecto.Migration

  @moduledoc """
  Device-level attribution completes the client descriptor: platform said
  "ios", os_version says WHICH iOS, device_model says WHICH device. Funnel
  events pick up both columns so device questions are answerable from the one
  table without joining auth_attempts.
  """

  def change do
    alter table(:auth_attempts) do
      add :device_model, :string
    end

    alter table(:funnel_events) do
      add :os_version, :string
      add :device_model, :string
    end
  end
end
