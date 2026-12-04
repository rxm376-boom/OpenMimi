defmodule Autogenesis.SeedBaseline do
  @moduledoc """
  What the platform last seeded into an event, so a later mount can tell a
  CHANGED declaration from an unchanged one.

  One `build_stores` row per surface, mirroring the app_state convention
  exactly ("app_seed" for internal, "app_seed:<surface>" otherwise) so the
  audience surfaces never read each other's baseline. The value is
  `%{"raw" => .., "applied" => .., "at" => iso}` — see `Autogenesis.SeedMerge`
  for why both halves are kept.

  WRITTEN ONLY WHEN THE RAW DECLARATION CHANGES. A seed carrying a date macro
  ($today+3d) expands to different bytes every day, so re-recording on every
  mount would (a) write on every join for no reason and (b) destroy the record
  of what was ACTUALLY written, which is the half "has anyone touched this?"
  is asked of. Comparing the raw halves keeps both properties.

  Writes use `put_quiet` — a baseline is platform bookkeeping, not state, and
  must not broadcast a state change to every open page.

  READ AND WRITTEN INSIDE THE StateServer CLOSURE by `Builds.load_state`, so
  it is serialized against the state write it describes; the two can never
  disagree about which seed produced which state.
  """

  alias Autogenesis.Sandbox.Store

  @doc "The recorded baseline for this surface, or nil when none exists."
  def read(build_id, surface) when is_integer(build_id) and is_binary(surface) do
    case Store.get_raw(build_id, key(surface), nil) do
      %{} = recorded -> recorded
      _ -> nil
    end
  end

  def read(_build_id, _surface), do: nil

  @doc "The recorded declaration of state, as written. `%{}` when there is none."
  def state_raw(recorded) when is_map(recorded) do
    case Map.get(recorded, "raw") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  def state_raw(_recorded), do: %{}

  @doc "The recorded collection schemas. `%{}` when there are none."
  def schemas(recorded) when is_map(recorded) do
    case Map.get(recorded, "schemas") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  def schemas(_recorded), do: %{}

  @doc "The recorded binding map (state key -> node ids). `%{}` when there is none."
  def bindings(recorded) when is_map(recorded) do
    case Map.get(recorded, "bindings") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  def bindings(_recorded), do: %{}

  @doc """
  Record `baseline` (from `SeedMerge.baseline/2`, plus "schemas") when the
  declaration differs from what is already recorded. Returns :ok either way.
  """
  def record(build_id, surface, recorded, baseline)
      when is_integer(build_id) and is_binary(surface) and is_map(baseline) do
    if changed?(recorded, baseline) do
      Store.put_quiet(
        build_id,
        key(surface),
        recorded
        |> keep_applied(baseline)
        |> Map.put("at", DateTime.utc_now() |> DateTime.to_iso8601())
      )
    end

    :ok
  end

  def record(_build_id, _surface, _recorded, _baseline), do: :ok

  @doc """
  Forget the baseline. Called wherever the live state is destroyed (Reuse.reset)
  — a baseline describing state that no longer exists would make the next mount
  reason about an event that never happened.
  """
  def clear(build_id, surface \\ "internal") when is_integer(build_id) do
    Store.delete(build_id, key(surface))
    :ok
  end

  defp changed?(nil, _baseline), do: true

  defp changed?(recorded, baseline) when is_map(recorded) do
    Map.get(recorded, "raw") != Map.get(baseline, "raw") or
      Map.get(recorded, "schemas") != Map.get(baseline, "schemas") or
      Map.get(recorded, "bindings") != Map.get(baseline, "bindings")
  end


  defp changed?(_recorded, _baseline), do: true

  # "applied" must always describe the last time the RAW declaration changed —
  # it is the exact bytes the merge asks "has anyone touched this?" of. A mount
  # that only moved the bindings or the schemas must NOT restamp it with a
  # fresh expansion of the same macros, or every date-bearing key would start
  # reading as edited and stop accepting the host's changes.
  defp keep_applied(recorded, baseline) when is_map(recorded) do
    if Map.get(recorded, "raw") == Map.get(baseline, "raw") and
         is_map(Map.get(recorded, "applied")) do
      Map.put(baseline, "applied", Map.get(recorded, "applied"))
    else
      baseline
    end
  end

  defp keep_applied(_recorded, baseline), do: baseline

  # Mirrors StateServer.state_key/1 deliberately: same surface, same suffix.
  defp key("internal"), do: "app_seed"
  defp key(surface), do: "app_seed:" <> surface
end
