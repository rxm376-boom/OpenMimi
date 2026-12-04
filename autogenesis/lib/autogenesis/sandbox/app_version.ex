defmodule Autogenesis.Sandbox.AppVersion do
  use Ecto.Schema
  import Ecto.Changeset

  schema "app_versions" do
    belongs_to :build, Autogenesis.Sandbox.Build
    field :prompt, :string
    field :raw_code, :string
    field :version_number, :integer
    # Which audience surface this version's prompt targeted ("internal" |
    # "external"); nil for ordinary apps and legacy rows.
    field :audience, :string
    # Plain-language what-changed summary for THIS version (%{added,changed,removed}).
    # Powers the readable edit history. nil for the baseline/original version.
    field :changes, :map

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(app_version, attrs) do
    app_version
    |> cast(attrs, [:build_id, :prompt, :raw_code, :version_number, :changes, :audience])
    |> validate_required([:build_id, :prompt, :raw_code, :version_number])
  end
end
