defmodule Autogenesis.Sandbox.BuildActivityPreference do
  use Ecto.Schema
  import Ecto.Changeset

  schema "build_activity_preferences" do
    field :build_id, :integer
    field :user_id, :integer
    field :show_activity, :boolean, default: true

    timestamps(type: :utc_datetime)
  end

  def changeset(pref, attrs) do
    pref
    |> cast(attrs, [:build_id, :user_id, :show_activity])
    |> validate_required([:build_id, :user_id, :show_activity])
    |> unique_constraint([:build_id, :user_id],
      name: :build_activity_preferences_build_id_user_id_index
    )
  end
end
