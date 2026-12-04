defmodule Autogenesis.Intents.Intent do
  @moduledoc "One act in the queue (see `Autogenesis.Intents`)."
  use Ecto.Schema
  import Ecto.Changeset

  @states ~w(held stopped queued delivering sent delivery_unknown skipped failed)

  schema "mimi_intents" do
    field :build_id, :integer
    field :key, :string
    field :job, :string
    field :kind, :string, default: "held"
    field :state, :string, default: "held"
    field :title, :string
    field :words, :string
    field :edited, :boolean, default: false
    field :editable, :boolean, default: true
    field :audience, :string
    field :recipients, :integer
    field :verb, :string
    field :args, :map, default: %{}
    field :concern_id, :string
    field :due_at, :utc_datetime
    field :sent_at, :utc_datetime
    field :broadcast_id, :string
    field :result, :string
    field :measure, :map, default: %{}
    field :by_user_id, :integer

    timestamps(type: :utc_datetime)
  end

  @fields ~w(build_id key job kind state title words edited editable audience recipients verb args
             concern_id due_at sent_at broadcast_id result measure by_user_id)a

  def changeset(row, attrs) do
    row
    |> cast(attrs, @fields)
    |> validate_required([:build_id, :key, :job, :kind, :state])
    |> validate_inclusion(:state, @states)
    |> validate_inclusion(:kind, ~w(held scheduled))
    |> update_change(:title, &clip(&1, 250))
    |> update_change(:result, &clip(&1, 250))
    |> unique_constraint([:build_id, :key])
  end

  defp clip(s, n) when is_binary(s), do: String.slice(s, 0, n)
  defp clip(s, _), do: s
end
