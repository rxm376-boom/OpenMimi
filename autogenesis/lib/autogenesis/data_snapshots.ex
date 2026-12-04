defmodule Autogenesis.DataSnapshots do
  @moduledoc """
  Time-series history of resolved live data, keyed by (topic, params) — NOT by
  build. Live data isn't build-owned: the weather at a given lat/lon is the same
  regardless of which build displays it. Keying by topic+params means:
 
    - any build that fetches a topic reads the SAME history (a brand-new build
      is instantly history-aware for topics already being polled elsewhere);
    - the background poll — which knows topic+params but not which builds are
      watching — is the natural capture point, with no build attribution needed;
    - two users with identical params share one rich series, while genuinely
      caller-specific params stay separate because params are part of the key.
 
  The runtime assistant resolves "which series matter for THIS build" from the
  build's AST (the topics+params its fetch_data/subscribe_notification actions
  use), then looks them up here.
 
  RETENTION: bounded per (topic, params_hash) — newest N rows, pruned on write.
  """
 
  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.DataSnapshots.Snapshot
 
  @keep_per_series 200
  @context_window 40
 
  @doc """
  Deterministic hash for a (topic, params) series. Params are normalized
  (string keys, sorted, caller-identifying keys dropped) so logically-identical
  param maps hash the same.
  """
  def params_hash(params) when is_map(params) do
    params
    |> normalize_params()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end
 
  def params_hash(_), do: params_hash(%{})
 
  defp normalize_params(params) do
    params
    |> Enum.map(fn {k, v} -> {to_string(k), normalize_val(v)} end)
    |> Enum.reject(fn {k, _} -> k in ~w(exclude_user_id caller_id) end)
    |> Enum.sort()
  end
 
  defp normalize_val(v) when is_map(v), do: normalize_params(v)
  defp normalize_val(v), do: v
 
  @doc """
  Record a fresh value for a (topic, params) series. Fire-and-forget: errors are
  logged, never raised into the polling process.
  """
  def record(topic, params, data) when is_binary(topic) and is_map(params) do
    hash = params_hash(params)
 
    encoded =
      case Jason.encode(data) do
        {:ok, json} -> json
        _ -> nil
      end
 
    if is_nil(encoded) do
      :ok
    else
      %Snapshot{}
      |> Snapshot.changeset(%{
        topic: topic,
        params_hash: hash,
        data: encoded,
        captured_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })
      |> Repo.insert()
      |> case do
        {:ok, _} ->
          prune(topic, hash)
          :ok
 
        {:error, reason} ->
          require Logger
          Logger.warning("DataSnapshots.record failed: #{inspect(reason)}")
          :ok
      end
    end
  end
 
  def record(_topic, _params, _data), do: :ok
 
  defp prune(topic, hash) do
    keep_ids =
      from(s in Snapshot,
        where: s.topic == ^topic and s.params_hash == ^hash,
        order_by: [desc: s.captured_at, desc: s.id],
        limit: @keep_per_series,
        select: s.id
      )
      |> Repo.all()
 
    from(s in Snapshot,
      where:
        s.topic == ^topic and s.params_hash == ^hash and s.id not in ^keep_ids
    )
    |> Repo.delete_all()
 
    :ok
  end
 
  @doc """
  Recent history for one (topic, params) series, newest-first, decoded.
  """
  def recent(topic, params) when is_binary(topic) and is_map(params) do
    hash = params_hash(params)
 
    from(s in Snapshot,
      where: s.topic == ^topic and s.params_hash == ^hash,
      order_by: [desc: s.captured_at, desc: s.id],
      limit: @context_window,
      select: %{captured_at: s.captured_at, data: s.data}
    )
    |> Repo.all()
    |> Enum.map(fn row -> %{captured_at: row.captured_at, data: decode(row.data)} end)
  end
 
  def recent(_, _), do: []

  @doc """
  Like recent/2 but with an explicit row limit (still newest-first). Used by
  fetch_data's history mode, which charts/timelines a series in-app.
  """
  def recent(topic, params, limit)
      when is_binary(topic) and is_map(params) and is_integer(limit) do
    hash = params_hash(params)

    from(s in Snapshot,
      where: s.topic == ^topic and s.params_hash == ^hash,
      order_by: [desc: s.captured_at, desc: s.id],
      limit: ^max(1, min(limit, 100)),
      select: %{captured_at: s.captured_at, data: s.data}
    )
    |> Repo.all()
    |> Enum.map(fn row -> %{captured_at: row.captured_at, data: decode(row.data)} end)
  end

  def recent(_, _, _), do: []

  @doc """
  History for a set of {topic, params} series at once — pass the list a build's
  AST fetches. Returns %{label => recent_rows}, disambiguating repeated topics.
  """
  def recent_for_series(series) when is_list(series) do
    series
    |> Enum.reduce({%{}, %{}}, fn {topic, params}, {acc, seen} ->
      rows = recent(topic, params)
 
      if rows == [] do
        {acc, seen}
      else
        n = Map.get(seen, topic, 0)
        label = if n == 0, do: topic, else: "#{topic}_#{n + 1}"
        {Map.put(acc, label, rows), Map.put(seen, topic, n + 1)}
      end
    end)
    |> elem(0)
  end
 
  def recent_for_series(_), do: %{}
 
  defp decode(json) do
    case Jason.decode(json) do
      {:ok, v} -> v
      _ -> json
    end
  end
end