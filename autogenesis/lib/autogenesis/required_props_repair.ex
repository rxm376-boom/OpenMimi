defmodule Autogenesis.RequiredPropsRepair do
  @moduledoc """
  A node missing a required prop gets the prop, or gets removed. It never
  reaches the validator.

  WHY THIS EXISTS. `RequiredPropsValidator` has no `repair/1`, so every miss —
  including one on a purely decorative node — costs a fix_code round trip, and
  if fix_code can't land it, the whole build dies. That is not hypothetical:

      first_pass_validator_failures=["state_binding", "required_props"]
      Retry 1: ... 'AvatarGroup' is missing the required property: 'avatars'
      Retry 2: ... 'AvatarGroup' is missing the required property: 'avatars'
      Cerebras returned an EMPTY turn ... second empty turn, giving up.
      LLM Network Error during fix: :empty_completion

  A finished neighborhood-run-club app became a "that's a complex idea" card
  because one avatar cluster had no `avatars`. And the renderer never cared:
  `_avatarGroup` calls `StateResolver.resolveList(node['avatars'], state)`,
  which returns `[]` for null by design, so the node was ALREADY a silent no-op
  on screen. A validator with no repair killed an app over a node Flutter
  renders as nothing.

  `@shippable_categories` in ai.ex is the other half of that story — it lets a
  fix-lane transport failure ship anyway when every remaining category is a
  quality class, and `required_props` is not on it. Correctly so: a `List` with
  no `data_source` IS structural. The answer is not to widen that allowlist but
  to make sure the decorative misses never get that far.

  TWO OUTCOMES, and the split is the whole design.

    SYNTHESIZE when the AST already contains the answer. A `Button` with an
    `action_id` and no `label` wants the action's name; a `Tile` that navigates
    to "roster" wants "Roster". Humanized copy is a placeholder the owner can
    edit in one tap — and it keeps the control, which is the point.

    PRUNE when the node is DECORATIVE and the missing prop is the entire node.
    A Gauge with no value, a Sparkline with no series, an AvatarGroup with no
    people: each already renders as blank space. Removing it is visually
    identical and structurally honest. Every type in @prunable was checked
    against the renderer for exactly this — none can crash on a null prop, and
    none carry children, so nothing is lost along with the node.

  EVERYTHING ELSE IS LEFT ALONE. A List without `data_source`, a Form without
  `fields`, a TabView without `tabs` — those are the app, not decoration.
  Guessing there would ship a confidently-wrong app, which is worse than the
  fallback card. Those still go to fix_code, and should.

  Runs LATE in `repair_all` — after `managed_list_repair` and
  `collection_hydration_repair`, both of which legitimately synthesize a
  `data_source` — so this only ever sees props nothing else was going to fill.
  """

  # ------------------------------------------------------------------
  # PRUNABLE: decorative, childless, and a confirmed renderer no-op without the
  # prop. Adding a type here is a claim about the Dart renderer — verify it
  # null-guards before you do.
  #
  # A value may be a LIST of prop names, meaning "prunable only when ALL of them
  # are blank". Sparkline and Funnel need that: they now take EITHER a
  # pre-aggregated `data_source` or an inline `source` they aggregate
  # themselves, and checking only `data_source` would have silently DELETED
  # every inline-aggregating one. A repair pass quietly removing a correct,
  # load-bearing node is the worst failure this module can have — it looks like
  # the model forgot the chart.
  # ------------------------------------------------------------------
  @prunable %{
    "AvatarGroup" => "avatars",
    "StatRow" => "items",
    "StatCluster" => "stats",
    "Sparkline" => ["data_source", "source"],
    "TickerStrip" => "data_source",
    "Heatmap" => "data_source",
    "Funnel" => ["data_source", "source"],
    "Gauge" => "value",
    "ActivityRings" => "rings",
    "DayStrip" => "days",
    "Countdown" => "to",
    "ImageViewer" => "src",
    "PdfViewer" => "src",
    "Menu" => "items",
    "FilterBar" => "filters"
  }

  # State/derived keys that hold PEOPLE. An AvatarGroup is a people cluster, so
  # if the app has exactly one such collection the binding is not a guess.
  @people_key ~r/^(members?|people|players?|runners?|attendees?|roster|crew|teams?|participants?|guests?|staff|contacts?|users?|volunteers?|riders?|buddies|friends|subscribers?|signups?|rsvps?)$/i

  def repair(ast) when is_map(ast) do
    people = people_source(ast)

    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", Map.new(screens, fn {k, r} -> {k, keep(walk(r, people))} end))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", keep(walk(ui, people)))
          _ -> ast
        end
    end
  end

  def repair(ast), do: ast

  # A screen ROOT is a Page/Container and can never be prunable, but refusing to
  # return :prune from the top is cheaper than trusting that.
  defp keep(:prune), do: %{"type" => "Container", "children" => []}
  defp keep(node), do: node

  # ------------------------------------------------------------------
  # WALK — bottom-up, so a parent's fill/2 sees its children's verdicts.
  # ------------------------------------------------------------------

  defp walk(node, people) when is_map(node) do
    node
    |> Map.new(fn {k, v} -> {k, walk(v, people)} end)
    |> fill(people)
  end

  defp walk(list, people) when is_list(list) do
    list
    |> Enum.map(&walk(&1, people))
    |> Enum.reject(&(&1 == :prune))
  end

  defp walk(other, _people), do: other

  # A prune verdict travels UP to the enclosing list, which is the only place a
  # node can actually be removed. A prunable node held as a bare map VALUE (an
  # "empty" or "leading" slot) is dropped by its parent instead.
  defp fill(%{"type" => type} = node, people) when is_binary(type) do
    node = drop_pruned(node)

    case Map.fetch(@prunable, type) do
      {:ok, prop_or_props} ->
        # ALL of the listed props must be blank before a node is decoration.
        if Enum.all?(List.wrap(prop_or_props), &blank?(Map.get(node, &1))),
          do: coalesce(synthesize(type, node, people), :prune),
          else: node

      :error ->
        coalesce(synthesize(type, node, people), node)
    end
  end

  defp fill(node, _people), do: node

  defp coalesce(nil, fallback), do: fallback
  defp coalesce(value, _fallback), do: value

  defp drop_pruned(node),
    do: node |> Enum.reject(fn {_k, v} -> v == :prune end) |> Map.new()

  # ------------------------------------------------------------------
  # SYNTHESIS — a filled node, :prune, or nil for "no opinion".
  # ------------------------------------------------------------------

  # An AvatarGroup is a cluster of PEOPLE. One people collection in the app
  # means one correct binding; zero or several means a guess, and a guessed
  # avatar row showing the wrong faces is worse than no avatar row.
  defp synthesize("AvatarGroup", node, people) when is_binary(people),
    do: Map.put(node, "avatars", people)

  # A label-less Button still WORKS — it fires its action — so it is worth
  # keeping and worth naming. The action id is the model's own description of
  # what the button does, which makes it the best label available.
  defp synthesize("Button", node, _people) do
    if blank?(node["label"]) do
      case humanize(node["action_id"]) || humanize(node["opens_modal"]) do
        # No label AND no action AND no modal: this button does nothing and
        # says nothing. Decoration shaped like a control is the worst thing a
        # button can be, so it goes.
        nil -> :prune
        label -> Map.put(node, "label", label)
      end
    end
  end

  # Same for a Tile, which additionally knows where it navigates. A Tile with
  # no destination AND no action is likewise dead.
  defp synthesize("Tile", node, _people) do
    if blank?(node["title"]) do
      case humanize(node["screen"]) || humanize(node["action_id"]) do
        nil -> :prune
        title -> Map.put(node, "title", title)
      end
    end
  end

  defp synthesize(_type, _node, _people), do: nil

  # "add_item" -> "Add Item". A placeholder, honestly derived, one tap to edit.
  defp humanize(id) when is_binary(id) do
    id
    |> String.replace(~r/[_\-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.map(&String.capitalize/1)
    |> case do
      [] -> nil
      words -> Enum.join(words, " ")
    end
  end

  defp humanize(_), do: nil

  # ------------------------------------------------------------------

  # The validator tests key PRESENCE only, so "avatars": null passes it and
  # then renders nothing — the same dead node, minus the error. Treating an
  # empty value as missing fixes both.
  defp blank?(nil), do: true
  defp blank?([]), do: true
  defp blank?(v) when is_binary(v), do: String.trim(v) == ""
  defp blank?(v) when is_map(v), do: map_size(v) == 0
  defp blank?(_), do: false

  # Exactly one people-shaped collection -> "$state.<key>". Anything else -> nil.
  defp people_source(ast) do
    [Map.get(ast, "state"), Map.get(ast, "derived_keys")]
    |> Enum.flat_map(fn
      m when is_map(m) -> Map.keys(m)
      _ -> []
    end)
    |> Enum.filter(&(is_binary(&1) and Regex.match?(@people_key, &1)))
    |> Enum.uniq()
    |> case do
      [one] -> "$state.#{one}"
      _ -> nil
    end
  end
end
