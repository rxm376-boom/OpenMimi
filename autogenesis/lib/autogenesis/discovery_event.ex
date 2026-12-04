defmodule Autogenesis.DiscoveryEvent do
  @moduledoc """
  One row per submission that originated from a DISCOVERY surface — the
  unified funnel across every place the platform shows people what they
  could ask for. Surfaces:

    * "build_chip"           — Edit Mode suggestion chip → evolve
    * "idea_card"            — Edit Mode "Ideas" capability card → evolve
    * "automation_chip"      — Automations & Notifications suggested prompt
    * "assistant_edit"       — assistant "add this" button → Edit Mode → evolve
    * "assistant_automation" — assistant "set this up" button → automation

  `edited` records whether the person changed the prefilled text before
  sending (nil when not comparable) — the quality signal for each surface's
  phrasing. Kept-vs-reverted for evolves stays on generation_costs
  (from_suggestion / reverted); this table is the cross-surface view.

  Telemetry contract: `record/1` NEVER raises into the caller — a metrics
  write must not take down the action it measures.
  """

  use Ecto.Schema
  import Ecto.Changeset
  require Logger

  @surfaces ~w(build_chip idea_card automation_chip assistant_edit assistant_automation)

  schema "discovery_events" do
    field :user_id, :integer
    field :build_id, :integer
    field :surface, :string
    field :suggestion, :string
    field :prompt, :string
    field :edited, :boolean

    timestamps(updated_at: false, type: :utc_datetime)
  end

  @doc "The known discovery surfaces (for tooling/tests)."
  def surfaces, do: @surfaces

  @doc """
  Best-effort insert. Trims oversized text, validates the surface, and
  swallows every failure with a log line.
  """
  def record(attrs) when is_map(attrs) do
    attrs =
      attrs
      |> Map.update(:suggestion, nil, &trim_text/1)
      |> Map.update(:prompt, nil, &trim_text/1)

    %__MODULE__{}
    |> cast(attrs, [:user_id, :build_id, :surface, :suggestion, :prompt, :edited])
    |> validate_required([:surface])
    |> validate_inclusion(:surface, @surfaces)
    |> Autogenesis.Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, cs} -> Logger.warning("discovery_event insert failed: #{inspect(cs.errors)}")
    end

    :ok
  rescue
    e ->
      Logger.warning("discovery_event raised (ignored): #{Exception.message(e)}")
      :ok
  end

  defp trim_text(nil), do: nil
  defp trim_text(s) when is_binary(s), do: String.slice(s, 0, 500)
  defp trim_text(other), do: to_string(other)
end
