defmodule Autogenesis.AutomationSuggestions do
  @moduledoc """
  Deterministic suggestion chips for the Automations & Notifications box —
  the same cure applied to the same disease as build suggestions: the
  capability exists (free-text → AutomationRouter), but a blank prompt box
  teaches nobody what to ask.

  Each suggestion is computed from the event's time shape and what the page ACTUALLY contains (its live
  topics, collections, date/status fields), phrased as a complete request the
  router's classifier parses well. Tapping a chip FILLS the box — the user
  edits and sends, learning the vocabulary in the process.

  Rules over the decoded AST only — no LLM. Never raises.

  ## What Mimi already watches is subtracted (RUNNING-PLAN)

  Four of these chips offered to build something the platform already does for
  every event: "remind everyone the day before" IS `Watchers.roundup/3`, "the
  morning of each one" IS the countdown, "who hasn't responded" IS the
  countdown's asks (ASKING-PLAN – the desk names who, and Mimi asks them), and
  "if it's going to rain" IS `weather`. Offering them taught a host that Mimi
  does not already do it, and a host who accepted got the message twice.

  So each suggestion may name the family that covers it, and one Store read
  (`Running.already_watched/1`) drops it when that family is live on this
  event. If the host has PAUSED the family the chip comes back, which is the
  behaviour you want: turn Mimi's roundup off and it should offer to help you
  write your own.
  """

  require Logger

  @max_suggestions 5

  # Chip → the watcher family that already does it. A chip with no entry here
  # is something the platform does NOT do, which is most of them: "tell me when
  # the bring list is full" is the complement of `coverage` (which reports what
  # is missing, never that nothing is), and "when everyone has voted" has no
  # family at all.
  @covered_by %{
    "Remind everyone the day before" => "roundup",
    "Remind everyone the morning of each one" => "arc",
    "Tell me who hasn't responded by the night before" => "arc",
    "Tell me each morning if it's going to rain today" => "weather"
  }

  @doc "Suggested automation prompts for a build. Returns a list of strings."
  def for_build(build) do
    ast =
      case Jason.decode(build.raw_code || "") do
        {:ok, ast} when is_map(ast) -> ast
        _ -> nil
      end

    if ast == nil do
      []
    else
      json = Jason.encode!(ast)
      topics = fetch_topics(ast)
      covered = covered_families(build)

      []
      |> lifecycle_suggestions(build, json)
      |> data_suggestions(ast, json)
      |> topic_suggestions(topics)
      |> Enum.reject(fn phrase -> Map.get(@covered_by, phrase) in covered end)
      |> Enum.uniq()
      |> Enum.take(@max_suggestions)
    end
  rescue
    e ->
      Logger.warning("AutomationSuggestions failed: #{inspect(e)}")
      []
  end

  # ====================================================================
  # THE EVENT'S ARC — first, because post-pivot the notification surface IS
  # the countdown + blasts + custom reminders. Shaped by the build row's
  # lifecycle (platform-owned), phrased the way the router parses best.
  # ====================================================================
  defp lifecycle_suggestions(acc, build, json) do
    case Map.get(build, :lifecycle) do
      "dated" ->
        acc
        |> maybe(true, "Remind everyone the day before")
        |> maybe(String.contains?(json, "unique_by"), "Tell me when the bring list is full")
        |> maybe(true, "Remind me to settle up the day after")

      "recurring" ->
        acc
        |> maybe(true, "Remind everyone the morning of each one")
        |> maybe(true, "Tell me who hasn't responded by the night before")

      # A `goal` CLAUSE WAS HERE and went with the shape (UX-AUDIT-9, Sep 20
      # 2026). Worth recording one of the two it offered — "Tell me every time
      # someone pledges" — because a per-contribution activity feed is what a
      # shape with no last day turns a manager into, and it is the thing the
      # removal is FOR. "Blast the group when we hit the goal" is the good
      # half and it is not lost: it is the `met/3` watcher, which reads the
      # OUTCOME and so reaches every event with a target, not only one shape.

      "tbd" ->
        acc
        |> maybe(true, "Tell me when everyone has voted on a date")

      _ ->
        acc
    end
  end

  # ====================================================================
  # LIVE TOPICS — the event already watches this data; alerting on it is the
  # natural next step.
  # ====================================================================
  defp topic_suggestions(acc, topics) do
    [
      {"weather", "Tell me each morning if it's going to rain today"},
      {"air_quality", "Warn me when the air quality gets bad"},
      {"sports", "Notify me when my team's game goes final"},
      {"markets", "Alert me if the price drops more than 5%"},
      {"news", "Notify me when there's a new headline about this"},
      {"feed", "Tell me when something new is posted"},
      {"web_extract", "Alert me when this list changes"}
    ]
    |> Enum.reduce(acc, fn {topic, phrase}, acc ->
      if topic in topics, do: acc ++ [phrase], else: acc
    end)
  end

  # ====================================================================
  # THE EVENT'S OWN DATA — collections, dates, statuses, the guestbook.
  # ====================================================================
  defp data_suggestions(acc, ast, json) do
    has_collections? = String.contains?(json, "collection_query")

    acc
    |> maybe(
      String.contains?(json, "\"Guestbook\""),
      "Notify me when someone signs my guestbook"
    )
    |> maybe(
      has_collections? and
        (String.contains?(json, "due_date") or String.contains?(json, "\"due\"") or
           String.contains?(json, "deadline")),
      "Remind me the day before anything is due"
    )
    |> maybe(
      has_collections? and String.contains?(json, "\"status\""),
      "Notify me when a status changes"
    )
    |> maybe(
      has_collections? and not String.contains?(json, "\"Guestbook\""),
      "Tell me when someone adds a new entry"
    )
    |> maybe(
      has_collections? and String.contains?(json, "\"done\"") and
        not Map.has_key?(ast, "scheduled_actions"),
      "Every Sunday night, reset everything to not done"
    )
  end

  defp maybe(list, true, phrase), do: list ++ [phrase]
  defp maybe(list, _cond, _phrase), do: list

  # What is live on THIS event: the watcher families the host has not paused
  # and that are relevant to its shape, plus the countdown when it is on. The
  # arc is not a watcher family, so it is added by name.
  defp covered_families(build) do
    families = Autogenesis.Running.already_watched(build) |> Enum.map(& &1["family"])

    if Autogenesis.Running.arc_on?(Map.get(build, :id)),
      do: ["arc" | families],
      else: families
  rescue
    # A suggestion box that fails closed shows nothing; failing OPEN shows a
    # chip Mimi may already cover, which is the smaller harm.
    _ -> []
  end

  # Every fetch_data topic in the AST's actions, including nested steps.
  defp fetch_topics(ast) do
    ast
    |> Map.get("actions", %{})
    |> collect_topics()
    |> Enum.uniq()
  end

  defp collect_topics(%{"type" => "fetch_data", "topic" => t} = node) when is_binary(t) do
    [t] ++ collect_children_topics(node)
  end

  defp collect_topics(node) when is_map(node), do: collect_children_topics(node)
  defp collect_topics(list) when is_list(list), do: Enum.flat_map(list, &collect_topics/1)
  defp collect_topics(_), do: []

  defp collect_children_topics(node) do
    Enum.flat_map(node, fn {_k, v} -> collect_topics(v) end)
  end
end
