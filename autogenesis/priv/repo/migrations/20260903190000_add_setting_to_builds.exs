defmodule Autogenesis.Repo.Migrations.AddSettingToBuilds do
  @moduledoc """
  CARE-PLAN §2a — where the event happens: outdoor | indoor | mixed |
  unknown. Intake classifies it from the prompt (a picnic is outdoors), the
  create sheet / Event details let the host flip it. Only the world readers
  (weather, daylight, heat) key on it — a wrong guess costs one ignorable
  brief line, never a wrong action.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :setting, :string, null: false, default: "unknown"
    end
  end
end
