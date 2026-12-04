defmodule Autogenesis.LocalPlayerValidator do
  @moduledoc """
  LOCAL PLAYERS guard (pass-and-play): several people sharing ONE device for a
  sitting are play-SLOTS within a single `$context`, not members. The roster is a
  `$local.players` (or `$state.players`) array and the current actor is the
  `$local.active_player_id` pointer; records the game produces must stamp
  `"player_id":"$local.active_player_id"`.

  THE BUG THIS CATCHES: stamping the per-player actor from `$context.caller_id`.
  On one shared device caller_id is a single value, so every score/move is
  credited to the one device-holder — the roster looks alive but only "player 1"
  ever scores.

  DELIBERATELY CONSERVATIVE (the platform's validator philosophy: under-flag,
  never reject a working app). It fires ONLY when the app has DECLARED local
  players — i.e. it references `$local.active_player_id` somewhere. Without that
  marker this is a no-op, so a genuine one-device-per-player online game (where
  `player_id == caller_id` is correct) is never touched.

  Runs in the binding-validation slot (same category as the other stamp checks),
  so it needs no extra plumbing.
  """

  # Keys whose value names the per-player actor. Stamping any of these from the
  # single device identity is the actor-collapse bug.
  @actor_keys ~w(player_id active_player_id player active_player player_name)

  @marker "$local.active_player_id"

  def validate(ast) when is_map(ast) do
    if local_player_app?(ast) do
      case Enum.uniq(scan(ast, [])) do
        [] -> :ok
        msgs -> {:error, msgs}
      end
    else
      :ok
    end
  end

  def validate(_), do: :ok

  # The app opts in by referencing the active-player pointer anywhere.
  defp local_player_app?(ast), do: contains_token?(ast, @marker)

  # Walk every map/list; flag a map that binds an actor key to the caller
  # identity ($context.caller_id / caller_name).
  defp scan(node, acc) when is_map(node) do
    acc =
      Enum.reduce(@actor_keys, acc, fn key, a ->
        case Map.get(node, key) do
          v when is_binary(v) -> if caller_identity?(v), do: [actor_error(key) | a], else: a
          _ -> a
        end
      end)

    Enum.reduce(Map.values(node), acc, &scan/2)
  end

  defp scan(list, acc) when is_list(list), do: Enum.reduce(list, acc, &scan/2)
  defp scan(_other, acc), do: acc

  defp caller_identity?(v), do: String.starts_with?(v, "$context.caller")

  # Cheap recursive substring scan for the opt-in marker (no full re-encode).
  defp contains_token?(node, tok) when is_map(node),
    do: Enum.any?(Map.values(node), &contains_token?(&1, tok))

  defp contains_token?(list, tok) when is_list(list),
    do: Enum.any?(list, &contains_token?(&1, tok))

  defp contains_token?(s, tok) when is_binary(s), do: String.contains?(s, tok)
  defp contains_token?(_other, _tok), do: false

  defp actor_error(key) do
    "Local-player app stamps \"#{key}\" from the caller identity ($context.caller*). " <>
      "On one shared device caller_id is a SINGLE value, so every record is credited " <>
      "to the device-holder and only one player ever scores. Stamp the local actor " <>
      "instead: \"value_source\":{\"player_id\":\"$local.active_player_id\", ...}. The " <>
      "active player is chosen on-device ($local), never $context."
  end
end
