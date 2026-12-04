defmodule Autogenesis.EditEvent do
  @moduledoc """
  One row per DIRECT-MANIPULATION edit event — the telemetry for Edit Mode's
  non-LLM surface (the quick node-op overlay) and the draft lifecycle that
  frames it. Kinds:

    * "node_delete"    — a block removed via the quick-op overlay
    * "node_move_up"   — a block moved among its siblings
    * "node_move_down"
    * "node_insert"    — a block added from the block list (node_type: its template)
    * "node_set_style" — a block's style sheet changed
    * "node_move_node" — a block dragged to a new place
    * "draft_publish"  — an edit session published (meta: has_ast, overrides)
    * "draft_discard"  — an edit session thrown away (meta: had_ast, had_changes)

  Evolve cost/kept-vs-reverted analysis stays on generation_costs; this table
  answers two product questions: do quick ops earn their place (volume + which
  node types people delete/reorder), and how do edit sessions end (the
  publish : discard ratio).

  Telemetry contract (mirrors DiscoveryEvent): `record/1` NEVER raises into
  the caller — a metrics write must not take down the edit it measures.
  """

  use Ecto.Schema
  import Ecto.Changeset
  require Logger

  # Every op `draft_node_op` records as "node_<op>" (Draft.apply_node_op). The
  # three added here were refused by the inclusion check, so every insert,
  # restyle and drag went unrecorded with a warning (WALK-LOG journey 7).
  @kinds ~w(node_delete node_move_up node_move_down node_insert node_set_style node_move_node node_move_decor
            draft_publish draft_discard
            draft_undo draft_redo draft_theme draft_clear_styles
            surface_fork surface_relink)

  schema "edit_events" do
    field :user_id, :integer
    field :build_id, :integer
    field :kind, :string
    field :node_type, :string
    field :meta, :map

    timestamps(updated_at: false, type: :utc_datetime)
  end

  @doc "The known event kinds (for tooling/tests)."
  def kinds, do: @kinds

  @doc """
  Best-effort insert. Validates the kind, bounds the node_type, and swallows
  every failure with a log line.
  """
  def record(attrs) when is_map(attrs) do
    attrs = Map.update(attrs, :node_type, nil, &trim_text/1)

    %__MODULE__{}
    |> cast(attrs, [:user_id, :build_id, :kind, :node_type, :meta])
    |> validate_required([:kind])
    |> validate_inclusion(:kind, @kinds)
    |> Autogenesis.Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, cs} -> Logger.warning("edit_event insert failed: #{inspect(cs.errors)}")
    end

    :ok
  rescue
    e ->
      Logger.warning("edit_event raised (ignored): #{Exception.message(e)}")
      :ok
  end

  defp trim_text(nil), do: nil
  defp trim_text(s) when is_binary(s), do: String.slice(s, 0, 100)
  defp trim_text(other), do: other |> to_string() |> String.slice(0, 100)
end
