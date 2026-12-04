defmodule Autogenesis.GoalTargetValidator do
  @moduledoc """
  Checks the optional top-level `"goal_target"` declaration — the one state key
  the platform writes the HOST'S declared finish line into (see
  `Autogenesis.Outcome` for the contract).

  WHY. The target is a build column (`outcome_target`, set at intake and
  editable from the details sheet), and before this the `goal` lifecycle told
  the builder to "seed it into state as a number" — a second copy that stops
  agreeing with the host the first time they change it, and then disagrees with
  the manager on the same screen. `goal_target` names where the platform's copy
  lands so there is only ever one number.

  The failure this catches is silent in both directions: a key that is not
  seeded means the platform writes into a page that never reads it, and a page
  binding a target that never arrives shows a progress bar against nothing.

  Checks (base tree only, like `PulseValidator`):

    * `"goal_target"` is a non-empty string;
    * it is a BARE top-level key — `"$state."` is tolerated and stripped, a
      path is not a key;
    * that key is SEEDED in `state`, so the page has a shape and a sensible
      default before the mirror lands (and on an event whose host declared no
      target, the seed is all there ever is);
    * the seed is a NUMBER, because a number is what the platform writes there.
      A page that seeds `"£500"` and then receives `500` has its own copy
      change type underneath it.

  `"outcome_source"` takes the same grammar but the OPPOSITE rule on where the
  number may come from: the platform only READS it, so a derived key is legal
  (an `array_sum` over the page's own pledges is the normal answer) and only a
  per-viewer `mine` derivation is refused, because that one is stripped before
  the mount is stored.
  """

  def validate(%{} = ast) do
    case goal_errors(ast) ++ source_errors(ast) do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  def validate(_), do: :ok

  defp goal_errors(ast) do
    case Map.get(ast, "goal_target") do
      nil ->
        []

      t when is_binary(t) ->
        case check(String.trim(t), ast) do
          :ok -> []
          {:error, errs} -> errs
        end

      other ->
        [~s|goal_target: must be the bare name of a seeded number, like "goal" — got #{inspect(other)}|]
    end
  end

  # `outcome_source` is the mirror image, and the difference decides what it
  # may name: the platform WRITES goal_target (so that key must be a seeded
  # state key a recompute cannot clobber) and only READS this one. A DERIVED
  # key is therefore legal here and was refused for a year of nothing: the
  # reader is `EventBrief.assemble/7` doing `Map.get(state, key)` over the
  # RUNTIME store, and `Builds.run_on_mount` persists `recompute_derived/2`
  # output into exactly that store — so an `array_sum` over the page's own
  # pledges is present under its own name. Refusing it pushed every fundraiser
  # whose total is a sum (i.e. all of them) back onto the pulse-text scrape
  # this declaration exists to remove, and cost one route-test build a whole
  # fix_code pass.
  #
  # The one derivation that is still refused is a VIEWER-derived key: a `mine`
  # root and anything chained off it are stripped by
  # `StateProjection.drop_viewer_derived/2` before the mount is persisted, so
  # that key really would read nil forever.
  defp source_errors(ast) do
    case Map.get(ast, "outcome_source") do
      nil ->
        []

      t when is_binary(t) ->
        key = t |> String.trim() |> String.replace_prefix("$state.", "")

        state =
          case Map.get(ast, "state") do
            %{} = st -> st
            _ -> %{}
          end

        cond do
          key == "" or String.contains?(key, ".") ->
            [
              ~s|outcome_source: "#{t}" is not a key — name ONE bare top-level state | <>
                "key holding the running number (the same spelling goal_target uses), not a path"
            ]

          viewer_derived?(ast, key) ->
            [
              ~s|outcome_source: "#{key}" is computed PER VIEWER (it derives from a "mine" | <>
                "key), and a per-viewer number is dropped before the page's state is stored — " <>
                "so the platform would read nothing. Name the page's own total instead"
            ]

          not (Map.has_key?(state, key) or derived?(ast, key)) ->
            [
              ~s|outcome_source: "#{key}" is neither a seeded state key nor a derived key — | <>
                "the platform would read a number that is not there and fall back to parsing " <>
                "the pulse text. Seed it as a number (usually 0), or declare it in " <>
                "\"derived_keys\" as the sum the page already shows"
            ]

          true ->
            []
        end

      other ->
        [
          ~s|outcome_source: must be the bare name of the state key holding the running | <>
            "number — got #{inspect(other)}"
        ]
    end
  end

  defp derived?(ast, key) do
    case Map.get(ast, "derived_keys") do
      %{} = d -> Map.has_key?(d, key)
      _ -> false
    end
  end

  # Rescued rather than trusted: this validator runs on trees that have not been
  # through repair yet, and a malformed derived_keys map must fail the tree on
  # its OWN error rather than on an exception raised in here.
  defp viewer_derived?(ast, key) do
    Autogenesis.StateProjection.viewer_derived(ast) |> Map.has_key?(key)
  rescue
    _ -> false
  end

  defp check("", _ast),
    do:
      {:error,
       [
         "goal_target: empty string — name the seeded number the host's target " <>
           "should land in, or remove the key"
       ]}

  defp check(t, ast) do
    key = String.replace_prefix(t, "$state.", "")

    state =
      case Map.get(ast, "state") do
        %{} = st -> st
        _ -> %{}
      end

    cond do
      key == "" or String.contains?(key, ".") ->
        [
          "goal_target: \"#{t}\" is not a key — name ONE bare top-level state key " <>
            "(the same spelling headcount_target and date_target use), not a path"
        ]

      not Map.has_key?(state, key) ->
        [
          "goal_target: \"#{key}\" is not a seeded state key — the platform would write " <>
            "the host's target into a page that never reads it. Seed it (\"#{key}\": 0) " <>
            "and bind the progress against it."
        ]

      not is_number(Map.get(state, key)) ->
        [
          "goal_target: \"#{key}\" is seeded as #{inspect(Map.get(state, key))} — the " <>
            "platform writes a NUMBER there, so seed a number (0, or a sensible default " <>
            "for an event whose host named no target)."
        ]

      true ->
        []
    end
    |> case do
      [] -> :ok
      errors -> {:error, errors}
    end
  end
end
