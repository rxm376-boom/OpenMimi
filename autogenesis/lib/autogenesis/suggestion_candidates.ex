defmodule Autogenesis.SuggestionCandidates do
  @moduledoc """
  Deterministic, data-grounded CANDIDATES for the model's "suggestions" chips.

  The suggestions field used to be pure free-association — the model guessing
  what a user might want next. But the PLATFORM knows things the model
  doesn't: the EVENT's time shape and audience (the platform-owned facts),
  and which capabilities this build hasn't used yet. This module turns that
  ground truth into candidate phrases; the generation prompt tells the model
  to PREFER selecting from them (dropping the irrelevant) over inventing.

  Everything here is rules over real data — no LLM, no I/O. Never raises: a
  candidate computation failure just means fewer candidates.
  """

  require Logger

  @max_candidates 6

  @doc """
  Candidates for a generation.

    opts:
      existing_ast:  decoded AST map (evolve) | nil (fresh build)
      lifecycle:     {lifecycle, param} | nil   (the event's time shape)
      subject_model: "solo" | "shared_device" | "own_devices" |
                     "open_guests" | "roster_managed" | nil
  """
  def for_generation(opts) do
    ast =Keyword.get(opts, :existing_ast)
    lifecycle = Keyword.get(opts, :lifecycle)
    subject_model = Keyword.get(opts, :subject_model)

    tagged(lifecycle, subject_model, ast)
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.take(@max_candidates)
  rescue
    e ->
      Logger.warning("SuggestionCandidates failed: #{inspect(e)}")
      []
  end

  @doc """
  AI-DOOR-PLAN — THE HINTS FOLLOW THE TAB. The same candidates, grouped by the
  phase each one is about: `%{"before" => [..], "during" => [..], "after" =>
  [..]}`. A phrase about no phase in particular – a comments thread – is
  offered in every one. The edit box cycles these as its placeholder, so a
  host on the Afterwards tab is prompted with things for afterwards.
  """
  def by_phase(opts) do
    all =
      tagged(Keyword.get(opts, :lifecycle), Keyword.get(opts, :subject_model), Keyword.get(opts, :existing_ast))
      |> Enum.uniq_by(&elem(&1, 0))

    Map.new(Autogenesis.PagePhase.phases(), fn phase ->
      {phase,
       all
       |> Enum.filter(fn {_phrase, p} -> p in [phase, nil] end)
       |> Enum.map(&elem(&1, 0))
       |> Enum.take(@max_candidates)}
    end)
  rescue
    e ->
      Logger.warning("SuggestionCandidates.by_phase failed: #{inspect(e)}")
      %{}
  end

  # {phrase, phase | nil} – phase is the tab the idea belongs on.
  defp tagged(lifecycle, subject_model, ast), do: event_candidates(lifecycle, subject_model, ast)

  # ====================================================================
  # EVENTS — next steps shaped by the time shape and the audience, then by
  # what the page already contains. Post-pivot the chips are event chips:
  # the day-of, the night-before nudge, the bring list, the settle-up — never
  # "add a dashboard" / "export to a spreadsheet" / "give customers their own
  # view" (those pre-pivot candidates are gone; the code path stays).
  # ====================================================================
  @doc false
  def event_candidates(lifecycle, subject_model, ast) do
    json = if is_map(ast), do: ast_json(ast), else: ""
    has? = fn needle -> json != "" and String.contains?(json, needle) end
    fresh? = not is_map(ast)

    by_lifecycle =
      case lifecycle do
        {"dated", _} ->
          []
          |> maybe(not has?.("\"Agenda\"") and not has?.("\"Timeline\"") and not has?.("day_of"), "Add a day-of schedule", "during")
          |> maybe(not has?.("scheduled_actions") and not has?.("subscribe_notification"), "Remind everyone the night before", "before")
          |> maybe(not has?.("unique_by") and not has?.("bring"), "Add a bring list guests can claim", "before")
          |> maybe(not has?.("\"PhotoGallery\"") and not has?.("\"PhotoWall\""), "Add a photo wall for after", "after")
          |> maybe(not has?.("\"Settlement\""), "Add a settle-up for what people paid", "after")

        {"recurring", _} ->
          []
          |> maybe(not has?.("host"), "Rotate who hosts each time", "before")
          |> maybe(not has?.("array_streak") and not has?.("streak"), "Track everyone's streak", "after")
          |> maybe(not has?.("epochs"), "Keep a history of past rounds", "after")
          |> maybe(not has?.("\"Poll\"") and not has?.("vote"), "Vote on what's next", "before")

        {"tbd", _} ->
          []
          |> maybe(not has?.("venue") and not has?.("\"Map\""), "Add a venue vote", "before")
          |> maybe(not has?.("unique_by") and not has?.("bring"), "Add a bring list for once it's set", "before")
          |> maybe(not has?.("headcount") and not has?.("rsvp"), "Ask who's in before the date", "before")

        _ ->
          []
      end

    by_audience =
      case subject_model do
        "open_guests" ->
          []
          |> maybe(not has?.("plus_one") and not has?.("plus-one"), "Let guests bring a plus-one", "before")
          |> maybe(not has?.("\"Waitlist\"") and not has?.("spots"), "Cap the headcount with a waitlist", "before")

        "own_devices" ->
          [] |> maybe(not has?.("\"ChatThread\"") and not has?.("\"CommentThread\""), "Add a comments thread", nil)

        "shared_device" ->
          [] |> maybe(not has?.("\"Leaderboard\"") and not has?.("\"Scoreboard\""), "Keep a running scoreboard", "during")

        _ ->
          []
      end

    # Fresh builds only get the time-shape and audience ideas – the exemplar
    # drives structure, and there is no page to be "missing" something yet.
    if fresh?, do: by_lifecycle ++ by_audience, else: by_lifecycle ++ by_audience ++ data_gaps(json)
  end

  # Content-driven gaps that survive the pivot (an event with due dates but no
  # reminders is still worth a chip).
  defp data_gaps(json) do
    []
    |> maybe(date_fields?(json) and not String.contains?(json, "subscribe_notification"), "Remind me before anything here is due", "before")
  end

  @doc """
  WALK-LOG journey 7 — THE HINTS SKIP WHAT THE EVENT ALREADY HAS. The edit
  box offered "Add a photo wall for after" and "Add a photo gallery" on an
  event whose page already takes photos: the candidate rules looked for a
  gallery COMPONENT and missed the platform's own photo drop, and the
  model-written chips stored at the last generation are never re-checked at
  all. This runs over every hint, whoever wrote it, and drops a phrase that
  proposes a thing the event has.

  `photo_drop`: the build's `photo_drop` (the platform draws its photo drop on
  every page where it is on, unless the page declares its own `memories`).
  """
  def drop_covered(phrases, ast, opts \\ []) when is_list(phrases) do
    json = if is_map(ast), do: ast_json(ast), else: ""
    types = if is_map(ast), do: types_in(ast), else: MapSet.new()
    # The one-line pointers (claims, agenda, memories) sit at the tree's top.
    pointers = if is_map(ast), do: ast, else: %{}
    type? = fn names -> Enum.any?(names, &MapSet.member?(types, &1)) end

    has = [
      {~r/\b(photo|photos|picture|pictures|gallery|snaps)\b/i,
       Keyword.get(opts, :photo_drop, true) != false or type?.(~w(PhotoGallery PhotoWall Collage)) or
         Map.has_key?(pointers, "memories")},
      {~r/\b(schedule|agenda|run of show|itinerary|timeline)\b/i,
       type?.(~w(Agenda Timeline)) or Map.has_key?(pointers, "agenda")},
      # Not a bare "bring": "Let guests bring a plus-one" is not a bring list.
      {~r/\b(bring list|who's bringing)\b/i,
       Autogenesis.Claims.declared?(pointers) or String.contains?(json, "unique_by")},
      {~r/\bguestbook\b/i, type?.(~w(Guestbook))},
      {~r/\b(comments?|chat)\b/i, type?.(~w(CommentThread ChatThread))},
      {~r/\b(scoreboard|leaderboard)\b/i, type?.(~w(Scoreboard Leaderboard))},
      {~r/\bwaitlist\b/i, type?.(~w(Waitlist))},
      {~r/\bplaylist\b/i, type?.(~w(Playlist SpotifyEmbed))}
    ]

    Enum.reject(phrases, fn phrase ->
      is_binary(phrase) and Enum.any?(has, fn {re, covered?} -> covered? and Regex.match?(re, phrase) end)
    end)
  rescue
    _ -> phrases
  end

  defp types_in(ast), do: ast |> Autogenesis.AstRoots.roots() |> collect_types() |> MapSet.new()

  defp collect_types(%{"type" => t} = m) when is_binary(t), do: [t | Enum.flat_map(Map.values(m), &collect_types/1)]
  defp collect_types(%{} = m), do: Enum.flat_map(Map.values(m), &collect_types/1)
  defp collect_types(l) when is_list(l), do: Enum.flat_map(l, &collect_types/1)
  defp collect_types(_), do: []

  defp maybe(list, true, phrase, phase), do: list ++ [{phrase, phase}]
  defp maybe(list, _cond, _phrase, _phase), do: list

  defp date_fields?(json),
    do: String.contains?(json, "due_date") or String.contains?(json, "\"date\"")


  defp ast_json(ast) do
    Jason.encode!(ast)
  rescue
    _ -> ""
  end
end
