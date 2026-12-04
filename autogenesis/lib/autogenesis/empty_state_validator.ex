defmodule Autogenesis.EmptyStateValidator do
  @moduledoc """
  Mechanical repair: every PRIMARY data view that can render empty gets an empty
  state. The generation doctrine asks builds to put an inline `empty` prop on each
  List/Table/Chart; this repair is the SAFETY NET for when the model forgets.

  If a covered data view bound to a top-level $state/$local source has neither an
  inline `empty` nor a standalone EmptyState covering that same source, we inject a
  sensible default `empty` so a freshly-empty or filtered view never renders a
  confusing blank surface. Purely additive — never overwrites an author's `empty`.

  COVERAGE is `@data_components`, and it is deliberately narrower than the set of
  types that *could* take an empty. The renderer honours an inline `empty` on 30
  builders; this net long covered 8 of them, which meant a Cart, Agenda, Carousel,
  StandingsTable or Waitlist could open as a blank rectangle with nothing to catch
  it. It now covers 23. The remaining seven are abstentions, not oversights: the
  game boards own their empties in the renderer (theirs are about setup, not data),
  and Matrix/Bracket/Settlement resolve their rows through helpers whose source prop
  could not be confirmed — a net that guesses the wrong prop injects an empty state
  that never renders, or worse, one that renders over live content.

  Only $state/$local bindings qualify — nested iterator lists ($item./$cat. ...) are
  skipped, since they almost never need an empty card. Runs inside
  AstRepair.repair_all, wrapped in `safe`.

  ## Why the default is a GLYPH NAME, not an emoji

  The renderer's `_emptyStateView` paints an 84px badge whose gradient, border and
  halo are all derived from `accent`/`accentSecondary` over `surface`, dark-mode
  aware. Inside it, a glyph name renders as `Icon(..., color: tok.accent)` and a
  non-name renders as literal text. So a glyph INHERITS the app's accent, its
  surface family and its light/dark inversion; an emoji bakes its own palette and
  sits inside an accent disc wearing whatever colors Unicode gave it.

  This repair authors the badge on the PLATFORM's behalf — nobody chose it — so it
  must be token-native. Author-chosen emoji are a different question and are left
  alone (see ThemeTokenValidator's expressive-slot carve-out): an emoji someone
  picked is a decision, an emoji we injected is a default we never re-derived.

  Every name emitted here must exist in `ComponentReference.@icon_names`, or
  ThemeTokenValidator's `repair_icon/1` will drop it right back out — the platform
  deleting its own default, with no error anywhere. `emitted_glyphs/0` exposes the
  whole set so EmptyStateIconTest can assert that parity on every run.
  """

  # type => the prop naming its data. The renderer honours an inline `empty` on
  # 30 builders; this net used to cover 8 of them, so the other 22 rendered a
  # blank rectangle on first open with nothing to catch it. Games are excluded
  # (their empties are renderer-owned and about setup, not data), as are Matrix,
  # Bracket and Settlement, whose source prop could not be confirmed in the
  # renderer — a net that guesses wrong is worse than one that abstains.
  @data_components %{
    "List" => "data_source",
    "Table" => "data_source",
    "Chart" => "data_source",
    "Leaderboard" => "data_source",
    "Poll" => "data_source",
    "Funnel" => "data_source",
    "Scoreboard" => "data_source",
    "Timeline" => "data_source",
    "Grid" => "data_source",
    "Cart" => "data_source",
    "Carousel" => "data_source",
    "Agenda" => "data_source",
    "SlotBoard" => "data_source",
    "AvailabilityGrid" => "data_source",
    "StatusFlow" => "data_source",
    "StandingsTable" => "data_source",
    "AttachmentList" => "data_source",
    "AsyncContent" => "data_source",
    "Guestbook" => "data_source",
    "Reviews" => "data_source",
    "Waitlist" => "data_source",
    "QABox" => "data_source"
  }

  # STRONG identity: the component outranks its source key. A StandingsTable of
  # "teams" is a standings table — keying off "team" would badge it `people` and
  # lose the one thing the component is for. Only types whose whole purpose is
  # fixed belong here; a List of teams really is a list of people.
  @strong_type_glyphs %{
    "Cart" => "cart",
    "StandingsTable" => "trophy",
    "Leaderboard" => "trophy",
    "Scoreboard" => "trophy",
    "Reviews" => "star",
    "QABox" => "question",
    "Waitlist" => "people",
    "Guestbook" => "note",
    "AttachmentList" => "folder"
  }

  # WEAK identity: consulted only when the source key says nothing useful
  # ("items", "rows", "entries").
  @type_glyphs %{
    "Cart" => "cart",
    "Agenda" => "calendar",
    "SlotBoard" => "calendar",
    "AvailabilityGrid" => "calendar",
    "StandingsTable" => "trophy",
    "Leaderboard" => "trophy",
    "Scoreboard" => "trophy",
    "AttachmentList" => "folder",
    "Reviews" => "star",
    "Waitlist" => "people",
    "QABox" => "question",
    "Guestbook" => "note",
    "Timeline" => "history",
    "Chart" => "chart",
    "Funnel" => "chart",
    "Poll" => "chart",
    "Table" => "list"
  }

  @default_glyph "inbox"
  @default_title "Nothing here yet"

  # Source-key → glyph inference. The injected badge should look like it was
  # chosen for THIS view, not stamped on it: a bookings table gets a calendar, a
  # leaderboard gets a trophy. Matched as substrings against the source key,
  # FIRST WIN — so order is specificity, not alphabet. Every glyph is a name from
  # ComponentReference.@icon_names.
  @source_glyphs [
    {~w(booking reservation appointment shift slot), "calendar"},
    {~w(schedule agenda calendar), "calendar"},
    {~w(event), "event"},
    {~w(task todo chore assignment), "check_circle"},
    {~w(checklist step), "list"},
    {~w(message chat thread dm inbox), "chat"},
    {~w(comment reply), "comment"},
    {~w(note journal entry log diary), "note"},
    {~w(photo image gallery picture), "image"},
    {~w(expense payment invoice bill transaction spend cost), "receipt"},
    {~w(budget saving income revenue earning salary fund money), "dollar"},
    {~w(order cart purchase checkout), "cart"},
    {~w(product inventory stock supply), "inventory"},
    {~w(member player guest attendee roster team people person friend contact), "people"},
    {~w(score leaderboard rank standing result win), "trophy"},
    {~w(review rating feedback testimonial), "star"},
    {~w(recipe meal menu dish food restaurant), "restaurant"},
    {~w(book read library reading), "book"},
    {~w(class course lesson study school student grade), "book"},
    {~w(goal target habit streak milestone), "target"},
    {~w(workout exercise run fitness training), "fitness"},
    {~w(trip travel flight destination itinerary), "travel"},
    {~w(pet dog cat animal), "pets"},
    {~w(med dose prescription pill medication), "medication"},
    {~w(plant garden seed), "plant"},
    {~w(song track music playlist album), "music"},
    {~w(video movie film show episode), "movie"},
    {~w(doc file document attachment), "folder"},
    {~w(link bookmark url), "bookmark"},
    {~w(vote poll ballot pick), "chart"},
    {~w(stat metric report analytic chart data trend), "chart"},
    {~w(location place address venue spot), "place"},
    {~w(gift wishlist present), "gift"},
    {~w(idea suggestion tip), "bulb"},
    {~w(alert notification reminder), "bell"},
    {~w(history past archive recent), "history"},
    {~w(ticket pass admission), "ticket"},
    {~w(water hydration), "water"},
    {~w(coffee cafe drink), "coffee"},
    {~w(sleep rest bed nap), "bed"},
    {~w(weather forecast), "weather"},
    {~w(work job project client portfolio), "briefcase"},
    {~w(game match tournament round), "game"},
    {~w(car vehicle drive mileage), "car"}
  ]

  @doc "The glyph injected when the source key suggests nothing more specific."
  def default_glyph, do: @default_glyph

  @doc """
  Every glyph this module can emit. Used by the parity test to assert the whole
  inference table stays inside ComponentReference.@icon_names — the drift that
  would otherwise make repair_icon/1 delete our own default.
  """
  def emitted_glyphs do
    [@default_glyph]
    |> Enum.concat(Enum.map(@source_glyphs, fn {_words, glyph} -> glyph end))
    |> Enum.concat(Map.values(@type_glyphs))
    |> Enum.concat(Map.values(@strong_type_glyphs))
    |> Enum.uniq()
  end

  def repair(ast) when is_map(ast) do
    covered = collect_covered(ast, MapSet.new())
    do_repair(ast, covered)
  end

  def repair(other), do: other

  # Sources already handled by a standalone EmptyState (its empty_when value).
  defp collect_covered(node, acc) when is_map(node) do
    acc =
      case node do
        %{"type" => "EmptyState", "empty_when" => w} when is_binary(w) -> MapSet.put(acc, w)
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_covered/2)
  end

  defp collect_covered(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_covered/2)

  defp collect_covered(_other, acc), do: acc

  defp do_repair(node, covered) when is_map(node) do
    node =
      if needs_empty?(node, covered),
        do: Map.put(node, "empty", default_empty_for(source_of(node), node["type"])),
        else: node

    Map.new(node, fn {k, v} -> {k, do_repair(v, covered)} end)
  end

  defp do_repair(list, covered) when is_list(list),
    do: Enum.map(list, &do_repair(&1, covered))

  defp do_repair(other, _covered), do: other

  # The prop this component names its data with — nil when the node is not a
  # data view at all (a Grid with children and no data_source is a layout box).
  defp source_of(node) do
    case Map.get(@data_components, Map.get(node, "type")) do
      nil -> nil
      prop -> Map.get(node, prop)
    end
  end

  defp needs_empty?(node, covered) do
    src = source_of(node)

    is_binary(src) and
      (String.starts_with?(src, "$state.") or String.starts_with?(src, "$local.")) and
      not Map.has_key?(node, "empty") and
      not MapSet.member?(covered, src)
  end

  # DEFINED BEFORE default_empty_for/2 READS IT. A module attribute referenced
  # above its own definition inlines as nil — the same trap already recorded on
  # @formatter_names in component_reference.ex and @emoji_icons in
  # theme_token_validator.ex. Here it surfaced immediately as a BadMapError;
  # in a Map.get/3 with a default it would have failed silently instead.
  #
  # "No cart yet" is not a sentence anyone would write.
  @type_titles %{
    "Cart" => "Your cart is empty",
    "QABox" => "No questions yet",
    "Guestbook" => "No one has signed yet"
  }

  # ==========================================================================
  # DEFAULT SYNTHESIS
  # ==========================================================================

  @doc false
  def default_empty_for(src, type \\ nil) do
    key = source_key(src)
    title = Map.get(@type_titles, type) || title_for(key)
    %{"icon" => glyph_for(key, type), "title" => title}
  end


  # "$state.upcoming_bookings" -> "upcoming_bookings". Only the LAST segment is
  # meaningful; "$state.trip.legs" is a legs list, not a trip list.
  defp source_key(src) when is_binary(src) do
    src
    |> String.split(".")
    |> List.last()
    |> to_string()
    |> String.downcase()
  end

  defp source_key(_), do: ""

  # Strong component identity, then the source key, then weak identity, then
  # the fallback.
  defp glyph_for(key, type) do
    Map.get(@strong_type_glyphs, type) ||
      Enum.find_value(@source_glyphs, fn {words, glyph} ->
        if Enum.any?(words, &String.contains?(key, &1)), do: glyph
      end) ||
      Map.get(@type_glyphs, type) ||
      @default_glyph
  end

  # "No bookings yet" reads like someone wrote it; "Nothing here yet" reads like
  # a fallback. Use the key when it humanizes cleanly, and bail to the generic
  # title for machine keys (_c3, hoisted copy slots) and anything too short to be
  # a noun.
  defp title_for(key) do
    words =
      key
      |> String.replace(~r/[^a-z0-9]+/, " ")
      |> String.trim()

    cond do
      String.starts_with?(key, "_") -> @default_title
      String.length(words) < 3 -> @default_title
      not Regex.match?(~r/^[a-z][a-z0-9 ]*$/, words) -> @default_title
      true -> "No " <> words <> " yet"
    end
  end
end
