defmodule Autogenesis.ComponentTypeValidator do
  @moduledoc """
  Validates that every UI node uses a known component type. If a node
  has an unknown "type", we collect it as an error and route to fix_code
  with a list of valid alternatives.

  This catches LLM hallucinations like `"type": "type"`, `"type": "Box"`,
  or any other component name not in our renderer's vocabulary, when the
  fuzzy-match repair in `validate_and_repair_ast` couldn't salvage them.
  """

  @valid_components MapSet.new(~w(
    Page Band Container Section Grid Flex Card Divider Modal Spacer
    Heading Text Markdown Overline EditInline
    Image Icon Avatar
    Badge Alert ProgressBar Spinner Callout Skeleton
    Button Link PayButton Accordion
    TextInput SearchInput NumberInput TextArea
    Checkbox Toggle Select RadioGroup MultiSelect Slider CustomFields
    List ListRow Table MediaRow StatCard StatRow StatCluster Stepper Counter Matrix Chart KeyValue DetailView EmptyState Match
    Stat Timeline DefinitionList Chip ChipGroup Steps
    Breadcrumbs Sidebar NavBar Drawer Tooltip
    Tabs TabPanel TabView
    DatePicker Rating SegmentedControl Countdown
    Map MapPicker Gauge Kanban Calendar SpinWheel
    FileInput ImageViewer PdfViewer BarcodeScanner SignaturePad MemberPicker PlaceInput
    Quiz Scoreboard ReactionBar ChatThread CommentThread
    SlideMergeGrid WordGuess MemoryGrid DiceRoller CardDeck
    TicTacToe ConnectFour Minesweeper SlidingPuzzle
    Leaderboard Poll Sparkline TickerStrip Funnel WeatherCard AirQualityCard MarketCard StandingsTable LocalTime Carousel
    Form FormCard ContactCapture CollectionForm Checklist Cart Settlement Timer IntervalTimer Calculator Wizard SlotPicker AudioPlayer MediaCard VoiceRecorder VoiceNote VideoEmbed
    TagInput RangeSlider StatusToggle StatusButton StatusFlow OpenSign CategoryField SlotBoard Currently StickerWall
    AvailabilityGrid Bracket
    Reviews Waitlist DatePoll PlaceVote Rsvp NextUp SeatingChart
    TreeView Heatmap Pagination Banner DateRangePicker CodeBlock
    QRCode
    Guestbook PhotoGallery PhotoDrop ProfileHeader SocialRow AccountCard
    Collage QABox
    HeroCard DayStrip ActivityRings CounterRing StickyBar Fab
    AvatarGroup Tile Agenda PeriodSelector
    Menu Toolbar PageHeader CheckRow AsyncContent FilterBar SplitView AttachmentList
    ))

  @doc "Is `type` a known component?"
  def valid_component?(type), do: MapSet.member?(@valid_components, type)

  @doc "The full set of known component types (drives the parity test)."
  # Returns the sorted LIST (not the MapSet): callers render it into prompts and
  # error messages. There used to be a second, unreachable `def valid_components`
  # further down returning exactly this — the MapSet clause above it always won,
  # so CapabilityRegistry.components/0 and the "Valid types are: ..." error both
  # got a MapSet where a sorted list was intended.
  def valid_components, do: MapSet.to_list(@valid_components) |> Enum.sort()

  @doc """
  Walk the UI tree and collect any unknown component types.
  Returns :ok or {:error, [reasons]}.
  """
  # Derivations that produce a single number, not a list — binding a Chart to
  # one of these is a guaranteed-broken category chart.
  @scalar_derivations ~w(compute array_count array_count_where array_sum array_avg array_min array_max array_distinct_count array_median date_diff map_lookup)

  def validate(ast) when is_map(ast) do
    derived_kinds =
      ast
      |> Map.get("derived_keys", %{})
      |> Map.new(fn {k, spec} -> {k, is_map(spec) && spec["from"]} end)

    errors =
      Autogenesis.AstRoots.roots(ast)
      |> Enum.reduce([], fn root, acc -> walk(root, acc, derived_kinds) end)

    case errors do
      [] -> :ok
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # WALK
  # ====================================================================

  defp walk(node, errors, derived) when is_map(node) do
    errors = check_node(node, errors)
    errors = check_chart(node, errors, derived)

    # Descent via the SHARED slot-aware walker: children + template plus the
    # component-specific node slots (TabView tabs, SplitView panes, Match
    # branches). A hand-rolled children/template walk left those slots
    # unvalidated — errors inside them only surfaced at render time, where
    # the client error boundary quietly eats them.
    node
    |> Autogenesis.AstWalker.child_nodes()
    |> Enum.reduce(errors, fn child, acc -> walk(child, acc, derived) end)
  end

  defp walk(_, errors, _derived), do: errors

  # The four SERIES CONSUMERS all speak the same [{label, value}] shape and all
  # accept the same two spellings, so they get the same two checks.
  @series_components ~w(Chart Leaderboard Funnel Sparkline)

  # Derivations that ALREADY produce a [{label, value}] series. Perfect as a
  # `data_source`; wrong as a `source`, which takes the RAW records.
  @aggregated_derivations ~w(array_group_count array_group_agg array_time_bucket
                             array_group_argmax array_histogram array_pivot
                             array_cumulative)

  # `data_source` wants a pre-aggregated list of {label, value}. Catch the two
  # standing mistakes: binding it to a scalar derived key, or to array_group_by
  # (which yields {key, items} — array_group_count is the right one).
  defp check_chart(%{"type" => type, "data_source" => ds}, errors, derived)
       when type in @series_components and is_binary(ds) do
    case Map.get(derived, derived_root(ds)) do
      from when from in @scalar_derivations ->
        ["#{type} \"data_source\" (#{ds}) points at a scalar derived key (from: #{from}). " <>
           "#{type} needs a list of {label, value}. Aggregate on the node instead: " <>
           "\"source\":\"$state.<raw rows>\" plus \"group_by\" (and \"sum\" for a total)." | errors]

      "array_group_by" ->
        ["#{type} \"data_source\" (#{ds}) uses array_group_by, which yields {key, items}, " <>
           "not {label, value}. Aggregate on the node instead: \"source\":\"$state.<raw rows>\" " <>
           "plus \"group_by\"." | errors]

      _ ->
        errors
    end
  end

  # `source` is the INVERSE contract: it takes the raw records and does the
  # grouping itself. Pointing it at a key that is already a series double-
  # aggregates — group_by on rows whose only fields are "label"/"value" buckets
  # everything under one empty key and the node renders a single meaningless
  # bar. It looks like a working chart, which is why it needs a hard error and
  # not a repair.
  defp check_chart(%{"type" => type, "source" => src} = node, errors, derived)
       when type in @series_components and is_binary(src) do
    case Map.get(derived, derived_root(src)) do
      from when from in @aggregated_derivations ->
        ["#{type} \"source\" (#{src}) points at a derived key that is ALREADY aggregated " <>
           "(from: #{from}). \"source\" takes the RAW records and groups them itself — " <>
           "either point it at the underlying list and drop the derived key, or keep the " <>
           "derived key and bind it with \"data_source\" instead." | errors]

      from when from in @scalar_derivations ->
        ["#{type} \"source\" (#{src}) points at a scalar derived key (from: #{from}). " <>
           "\"source\" needs a LIST of records to aggregate." | errors]

      _ ->
        # `bucket` without `date_field` (or the reverse) silently degrades to
        # ungrouped rows — the node renders the raw records as a series and the
        # time axis never appears.
        cond do
          is_binary(node["bucket"]) and not is_binary(node["date_field"]) ->
            ["#{type} declares \"bucket\":\"#{node["bucket"]}\" but no \"date_field\", so there is " <>
               "nothing to bucket BY and the rows render ungrouped. Add \"date_field\":\"<the row's " <>
               "date field>\"." | errors]

          is_binary(node["date_field"]) and not is_binary(node["bucket"]) ->
            ["#{type} declares \"date_field\":\"#{node["date_field"]}\" but no \"bucket\", so no " <>
               "grouping happens. Add \"bucket\":\"day\" | \"week\" | \"month\"." | errors]

          true ->
            errors
        end
    end
  end

  defp check_chart(_node, errors, _derived), do: errors

  defp derived_root(binding) do
    binding
    |> String.replace_prefix("$state.", "")
    |> String.replace_prefix("$", "")
    |> String.split(".")
    |> List.first()
  end

  defp check_node(node, errors) do
    case Map.get(node, "type") do
      nil ->
        ["UI node is missing a `type` field: #{inspect(Map.take(node, ["children", "content"]))}" | errors]

      type when is_binary(type) ->
        if MapSet.member?(@valid_components, type) do
          errors
        else
          [
            "Unknown component type: \"#{type}\". Valid types are: #{valid_components() |> Enum.join(", ")}."
            | errors
          ]
        end

      other ->
        ["Component `type` field must be a string, got: #{inspect(other)}" | errors]
    end
  end
end
