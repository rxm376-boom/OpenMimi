defmodule Autogenesis.EpochValidator do
  @moduledoc """
  Checks the optional top-level `"epochs"` block — the per-occurrence state
  declaration recurring pages use (see `Autogenesis.Epochs` for the contract
  and the rollover operation it drives).

  WHY A VALIDATOR. The block is a DECLARATION the platform acts on: rollover
  resets exactly the named keys and clears exactly the named collections. A
  typo'd name is therefore worse than a missing one — the owner taps "start
  next round" and last week's votes survive while nothing looks wrong. Names
  must resolve at build time, the same reasoning as AstIntegrityValidator's
  action-id checks.

  WHAT IS CHECKED (base tree and each audiences fork, independently — a fork
  without its own block inherits the base's at runtime, so only declared
  blocks are checked):

    * shape: `"epochs"` is a map with optional `"state"` / `"collections"`
      string lists (a bare list is the accepted state-keys shorthand);
    * every `"state"` entry names a SEEDED top-level state key — rollover
      resets to the seed, so an unseeded key has no value to reset to;
    * a `"state"` entry must not name a derived key (derived keys recompute
      from their sources; resetting the projection instead of the source is
      the shadowing bug in a new costume);
    * every `"collections"` entry names a collection the AST actually uses
      (a declared schema, or any collection op naming it).

  …and that it never names the HOST'S PLAN (`Epochs.host_plan/1`: a schedule, a claim list).
  Beyond that, which keys SHOULD be per-occurrence is design judgment the
  doctrine teaches.
  """

  def validate(%{} = ast) do
    errors =
      trees(ast)
      |> Enum.flat_map(fn {label, tree} -> tree_errors(label, tree) end)

    if errors == [], do: :ok, else: {:error, errors}
  end

  def validate(_), do: :ok

  # ---- internals -----------------------------------------------------------

  defp trees(ast) do
    forks =
      case Map.get(ast, "audiences") do
        %{} = a ->
          for {name, tree} <- a, is_map(tree), do: {"audiences.#{name}", tree}

        _ ->
          []
      end

    [{"base", Map.delete(ast, "audiences")} | forks]
  end

  defp tree_errors(label, tree) do
    case Map.get(tree, "epochs") do
      nil ->
        []

      block when is_list(block) ->
        block_errors(label, %{"state" => block}, tree)

      %{} = block ->
        block_errors(label, block, tree)

      other ->
        [
          "epochs (#{label}): must be a map like " <>
            ~s({"state": ["key", ...], "collections": ["name", ...]}) <>
            ", got #{inspect(other)}"
        ]
    end
  end

  defp block_errors(label, block, tree) do
    state_keys = list_of_strings(block, "state", label)
    coll_names = list_of_strings(block, "collections", label)

    case {state_keys, coll_names} do
      {{:error, e1}, _} ->
        [e1]

      {_, {:error, e2}} ->
        [e2]

      {{:ok, state_keys}, {:ok, coll_names}} ->
        seeds = map_keys(tree, "state")
        derived = map_keys(tree, "derived_keys")
        known_colls = known_collections(tree)

        # A block that names only the round's own word ("week", "meeting")
        # declares something: what the platform calls each round. F78
        # (Journey 63): a run club resets none of its own state – its runs
        # are the host's plan – and still says "Week 2 · past weeks".
        labelled? = is_binary(Map.get(block, "label")) and Map.get(block, "label") != ""

        empty_error =
          if state_keys == [] and coll_names == [] and not is_binary(Map.get(block, "on_rollover")) and not labelled?,
            do: ["epochs (#{label}): declares nothing — remove the block, name the per-occurrence keys, name an on_rollover action, or name the round's word"],
            else: []

        state_errors =
          Enum.flat_map(state_keys, fn key ->
            cond do
              key in derived ->
                [
                  "epochs (#{label}): \"#{key}\" is a derived key — declare its SOURCE state key instead; derived keys recompute on their own"
                ]

              key not in seeds ->
                [
                  "epochs (#{label}): \"#{key}\" is not a seeded state key — rollover resets to the seed, so seed it in \"state\" (or fix the name)"
                ]

              true ->
                []
            end
          end)

        coll_errors =
          Enum.flat_map(coll_names, fn name ->
            if name in known_colls do
              []
            else
              [
                "epochs (#{label}): \"#{name}\" names no collection this app uses — declare its schema or fix the name"
              ]
            end
          end)

        # THE MEMORIES SOURCE IS NEVER EPOCHAL. Rollover archives the declared
        # keys and then CLEARS them, which on a photo surface deletes exactly
        # what an archive is for — and silently, every round, on the shape most
        # likely to have one. Per-round views of media come from slicing on the
        # pointer's own "at" at read time; the rows stay durable.
        memories_errors =
          case get_in(tree, ["memories", "source"]) do
            source when is_binary(source) and source != "" ->
              if source in state_keys or source in coll_names do
                [
                  "epochs (#{label}): \"#{source}\" is this event's \"memories\" source, so it must not be per-round — rollover CLEARS what it declares, and that is the photos. Slice them by the pointer's \"at\" instead."
                ]
              else
                []
              end

            _ ->
              []
          end

        # WHAT THE HOST WROTE IS NEVER PER-ROUND (owner, Oct 2 2026; walk
        # Journey 16): a series declared its jobs list as per-round and Start
        # next month put the template's jobs back over the coordinator's. The
        # rollover already leaves these alone (`Epochs.platform_rounds/2`);
        # this says so where the declaration is made.
        host = Autogenesis.Epochs.host_plan(tree)

        host_errors =
          (state_keys ++ coll_names)
          |> Enum.filter(&(&1 in host))
          |> Enum.map(fn key ->
            "epochs (#{label}): \"#{key}\" is the host's plan (a schedule, the list people take things from) – a new round never resets it. Declare what GUESTS add each round instead (the sign-ups, the claims, the votes)."
          end)

        empty_error ++ state_errors ++ coll_errors ++ memories_errors ++ host_errors ++ on_rollover_errors(label, block, tree, state_keys, coll_names)
    end
  end

  # ROUNDS-PLAN §2: "on_rollover" names a page action the platform runs as
  # the round ends (before the reset, so it can read the round). It must
  # exist, must do something to shared state (a navigation or a toast has no
  # meaning with nobody in the room), and must not write a key the same
  # rollover resets right after — that is a seed wearing a costume; seed
  # the value instead.
  @effect_only ~w(navigate show_toast trigger_haptic scroll_to_top scroll_to open_url copy_to_clipboard
                  share_sheet celebrate set_local_fields start_timer stop_timer export_data)

  defp on_rollover_errors(label, block, tree, state_keys, coll_names) do
    case Map.get(block, "on_rollover") do
      nil ->
        []

      id when is_binary(id) and id != "" ->
        case get_in(tree, ["actions", id]) do
          %{} = action ->
            types = action_types(action)
            writes = written_keys(action)

            cond do
              types != [] and Enum.all?(types, &(&1 in @effect_only)) ->
                ["epochs (#{label}): on_rollover \"#{id}\" only has client-side effects — it must change shared state (nobody is on the page when a round rolls over)"]

              Enum.any?(writes, &(&1 in state_keys or &1 in coll_names)) ->
                hit = Enum.find(writes, &(&1 in state_keys or &1 in coll_names))
                ["epochs (#{label}): on_rollover \"#{id}\" writes \"#{hit}\", which the rollover resets right after — seed the value instead, or take the key out of epochs"]

              true ->
                []
            end

          _ ->
            ["epochs (#{label}): on_rollover names action \"#{id}\", which does not exist in \"actions\""]
        end

      other ->
        ["epochs (#{label}): on_rollover must be an action id string, got #{inspect(other)}"]
    end
  end

  defp action_types(%{} = a) do
    own = case Map.get(a, "type") do
      t when is_binary(t) -> [t]
      _ -> []
    end

    own ++ Enum.flat_map(Map.values(a), &action_types/1)
  end

  defp action_types(list) when is_list(list), do: Enum.flat_map(list, &action_types/1)
  defp action_types(_), do: []

  # Top-level state keys / collections an action step writes to, by the
  # executor's common target props. A "$state.x.y" target counts as "x".
  @target_props ~w(target collection)

  defp written_keys(%{} = a) do
    own =
      Enum.flat_map(@target_props, fn prop ->
        case Map.get(a, prop) do
          v when is_binary(v) ->
            v
            |> String.replace_prefix("$state.", "")
            |> String.split(".")
            |> List.first()
            |> List.wrap()

          _ ->
            []
        end
      end)

    (own ++ Enum.flat_map(Map.values(a), &written_keys/1)) |> Enum.uniq()
  end

  defp written_keys(list) when is_list(list), do: Enum.flat_map(list, &written_keys/1)
  defp written_keys(_), do: []

  defp list_of_strings(block, key, label) do
    case Map.get(block, key, []) do
      list when is_list(list) ->
        if Enum.all?(list, &is_binary/1),
          do: {:ok, Enum.uniq(list)},
          else: {:error, "epochs (#{label}): \"#{key}\" must be a list of strings"}

      _ ->
        {:error, "epochs (#{label}): \"#{key}\" must be a list of strings"}
    end
  end

  defp map_keys(tree, key) do
    case Map.get(tree, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end

  # Every collection name the tree actually touches: declared schemas plus any
  # "collection" named by an action step (walked recursively — steps nest in
  # sequence/conditional/dispatch), plus due-trigger collections.
  defp known_collections(tree) do
    from_schemas = map_keys(tree, "schemas")

    from_ops =
      collect_collection_refs(Map.get(tree, "actions")) ++
        collect_collection_refs(Map.get(tree, "triggers")) ++
        collect_collection_refs(Map.get(tree, "on_mount")) ++
        collect_collection_refs(Map.get(tree, "scheduled_actions"))

    Enum.uniq(from_schemas ++ from_ops)
  end

  defp collect_collection_refs(%{} = m) do
    own =
      case Map.get(m, "collection") do
        c when is_binary(c) -> [c]
        _ -> []
      end

    own ++ Enum.flat_map(Map.values(m), &collect_collection_refs/1)
  end

  defp collect_collection_refs(list) when is_list(list),
    do: Enum.flat_map(list, &collect_collection_refs/1)

  defp collect_collection_refs(_), do: []
end
