defmodule Autogenesis.SurfaceConsistency do
  @moduledoc """
  Cross-surface semantic lint for audience-forked docs.

  Surfaces execute against their OWN actions maps, so a name collision never
  breaks at runtime — but when the SAME action name means different things on
  different tabs (base `log_workout` = array_push into $state.workouts while
  the private fork's `log_workout` = collection_insert into "logs"), the
  user's data silently fragments: they log on one tab and the other tab's
  stats never move. No single-surface validator can see this, and repairing
  it mechanically would require choosing which semantics win — intent we
  don't have. So this is a LINT: detect divergence where the full doc first
  exists (persist time), log it as a build metric, and let the telemetry
  drive doctrine/exemplar work (and, later, a fix_code category if the class
  persists).

  Divergence = same action name on ≥2 surfaces with a different action
  "type", or the same storage-op type pointed at a different store
  (collection name / state target). Cosmetic differences (labels, toasts,
  open_to / host_only) are NOT divergence — forks legitimately re-gate.

  READ-ONLY ops are exempt: a `load_stickers` querying "stickers" on one
  surface and "guest_stickers" on another is DELIBERATE isolation
  (collections are surface-scoped by design), not fragmentation. Only
  divergent WRITES fragment the user's data — a same-named action that
  stores the same concept in different places is the bug this lint exists
  to catch. A name that is read-only on one surface but a write on another
  still flags (that IS semantic divergence).
  """

  require Logger

  # Ops that only READ — divergence among these across surfaces is the
  # intended surface isolation, never data fragmentation.
  @read_types ~w(collection_query collection_count fetch_data)

  @doc """
  All divergent action names across the doc's surfaces:
  [%{action: name, surfaces: [%{surface: s, type: t, store: str}]}].
  [] for docs without audience forks. Never raises.
  """
  def divergent_actions(ast) when is_map(ast) do
    case Map.get(ast, "audiences") do
      audiences when is_map(audiences) and map_size(audiences) > 0 ->
        surfaces =
          [{"internal", Map.delete(ast, "audiences")}] ++
            (for {name, doc} <- audiences, is_map(doc), do: {name, doc})

        surfaces
        |> Enum.flat_map(fn {surface, doc} ->
          case Map.get(doc, "actions") do
            actions when is_map(actions) ->
              for {id, a} <- actions, is_map(a), do: {id, surface, signature(a)}

            _ ->
              []
          end
        end)
        |> Enum.group_by(fn {id, _s, _sig} -> id end)
        |> Enum.flat_map(fn {id, entries} ->
          sigs = entries |> Enum.map(fn {_id, _s, sig} -> sig end) |> Enum.uniq()

          # All-read divergence = deliberate per-surface isolation; skip.
          all_reads? =
            Enum.all?(entries, fn {_id, _s, {type, _store}} -> type in @read_types end)

          if length(entries) > 1 and length(sigs) > 1 and not all_reads? do
            [
              %{
                action: id,
                surfaces:
                  Enum.map(entries, fn {_id, s, {type, store}} ->
                    %{surface: s, type: type, store: store}
                  end)
              }
            ]
          else
            []
          end
        end)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  def divergent_actions(_), do: []

  @doc """
  Decode + lint + log as a build metric. Fire-and-forget from the persist
  path — never raises, never blocks a publish.
  """
  def log(build_id, ast_json) when is_binary(ast_json) do
    case Jason.decode(ast_json) do
      {:ok, ast} ->
        case divergent_actions(ast) do
          [] ->
            :ok

          divergences ->
            Logger.notice(
              "[build_metrics] surface_action_divergence build=#{build_id} " <>
                inspect(divergences, limit: :infinity, printable_limit: 2_000)
            )

            {:divergent, divergences}
        end

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def log(_build_id, _ast_json), do: :ok

  # What an action MEANS for data: its type plus, for storage ops, where it
  # writes. Sequences/conditionals compare by their nested step signatures.
  defp signature(%{"type" => "sequence"} = a),
    do: {"sequence", a["steps"] |> List.wrap() |> Enum.map(&signature/1)}

  defp signature(%{"type" => "conditional"} = a) do
    {"conditional",
     {a["on_true"] |> List.wrap() |> Enum.map(&signature/1),
      a["on_false"] |> List.wrap() |> Enum.map(&signature/1)}}
  end

  defp signature(%{"type" => type} = a) when is_binary(type) do
    store =
      cond do
        is_binary(a["collection"]) -> {:collection, a["collection"]}
        is_binary(a["target"]) -> {:target, a["target"]}
        true -> nil
      end

    {type, store}
  end

  defp signature(_), do: {nil, nil}
end
