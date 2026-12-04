defmodule Autogenesis.TemplateMechanics do
  @moduledoc """
  GAP-PLAN E1 — the MECHANICS FLOOR for exemplars. Apple Invites makes a
  pretty RSVP free at OS distribution; a Mimi event has to DO something an
  Invite can't. Every routable template (a prompt exemplar the generator
  imitates near-verbatim, a gallery card, a clone target) must carry at
  least one WORKING mechanic beyond "I'm coming" — claim, split, score,
  poll, progress, waitlist, order, schedule, collect. This module names
  them structurally (a component or an action shape that IS the mechanic)
  so the corpus test can enforce the floor instead of a reviewer's eye.

  A mechanic is detected by ONE of:
    * a component whose whole job is the mechanic (DatePoll, Poll,
      Settlement, Cart, SlotBoard, Waitlist, Leaderboard, Scoreboard, Kanban,
      Bracket, Quiz, Checklist, AvailabilityGrid, Guestbook, PhotoGallery,
      Reviews, StatusFlow, SpinWheel, the bound games …);
    * an action shape that IS the mechanic: a claim (`unique_by`), an
      assignment (an upsert matched on caller × thing), a
      `checkout`/`void_order`, a `transfer`, `pick_winner`, `secret_assign`,
      `spend`, `react`, a numeric increment on a row (scoring), a collection
      insert (collecting records), a scheduled action (the page acts on its
      own);
    * a progress shape: a ProgressBar/Gauge/CounterRing bound to `$state`
      (a goal the page moves toward).

  Plain RSVP shapes — an `array_push`/`array_upsert`/`collection_upsert` of
  a yes/no answer, a MemberPicker, a headcount derived key, a Chart of it —
  are deliberately NOT mechanics: they are the floor Apple already owns.
  """

  @mechanic_components ~w(
    DatePoll Poll Settlement Cart SlotBoard SlotPicker Waitlist Leaderboard
    Scoreboard Kanban Bracket Quiz Checklist AvailabilityGrid Guestbook
    PhotoGallery Reviews StatusFlow StatusButton SpinWheel WordGuess
    MemoryGrid DiceRoller CardDeck TicTacToe ConnectFour Minesweeper
    SlidingPuzzle SlideMergeGrid Timer IntervalTimer Calendar Agenda
    Matrix Rating Steps Wizard Calculator QABox StickerWall Currently
    CommentThread ChatThread ReactionBar BarcodeScanner SignaturePad
  )

  @mechanic_actions ~w(
    checkout void_order transfer pick_winner secret_assign secret_reveal spend
    react array_increment_field array_decrement_field collection_increment_field
    collection_decrement_field collection_insert
    array_toggle_field collection_toggle_field
    array_shuffle random_pick array_move_item array_reorder cooldown_gate
    array_sum_product schedule_once
  )

  @progress_components ~w(ProgressBar Gauge CounterRing ActivityRings)

  @doc "The mechanics an AST demonstrates, as a sorted list of labels."
  def detect(ast) when is_map(ast) do
    nodes = ast |> ui_nodes() |> Enum.to_list()
    actions = flat_actions(ast)

    comps =
      for %{"type" => t} <- nodes, t in @mechanic_components, uniq: true, do: "component:" <> t

    progress =
      for %{"type" => t} = n <- nodes,
          t in @progress_components,
          bound_to_state?(n),
          uniq: true,
          do: "progress:" <> t

    acts =
      for %{"type" => t} <- actions, t in @mechanic_actions, uniq: true, do: "action:" <> t

    claims =
      for %{"type" => t, "unique_by" => u} <- actions,
          t in ["array_push", "collection_insert", "array_add"],
          is_binary(u),
          uniq: true,
          do: "claim:" <> t

    # A person × a thing: an upsert matched on TWO keys (caller + shift /
    # slot / item) is a claim or an assignment — "I'll take this one" —
    # where a single-key upsert on the caller is just their RSVP row.
    assigns =
      for %{"type" => t, "match" => %{} = match} <- actions,
          t in ["collection_upsert", "array_upsert"],
          map_size(match) >= 2,
          uniq: true,
          do: "assign:" <> t

    schedules =
      case ast["scheduled_actions"] do
        [_ | _] -> ["schedule"]
        _ -> []
      end

    (comps ++ progress ++ acts ++ claims ++ assigns ++ schedules) |> Enum.uniq() |> Enum.sort()
  end

  def detect(_), do: []

  @doc "Does the AST carry at least one mechanic beyond RSVP?"
  def present?(ast), do: detect(ast) != []

  # ── walkers ───────────────────────────────────────────────────────────────

  # Every map with a "type" under screens/ui (any nesting: children, tabs,
  # template, columns, items …).
  defp ui_nodes(ast) do
    roots = [ast["screens"], ast["ui"]] |> Enum.reject(&is_nil/1)
    Stream.flat_map(roots, &walk/1)
  end

  defp walk(%{} = m) do
    here = if is_binary(m["type"]), do: [m], else: []
    Stream.concat(here, Stream.flat_map(Map.values(m), &walk/1))
  end

  defp walk(list) when is_list(list), do: Stream.flat_map(list, &walk/1)
  defp walk(_), do: []

  # Actions, flattened through sequence/conditional/dispatch branches.
  defp flat_actions(ast) do
    (ast["actions"] || %{})
    |> Map.values()
    |> Enum.flat_map(&flatten_action/1)
  end

  defp flatten_action(%{} = a) do
    nested =
      [a["steps"], a["then"], a["else"], a["actions"], a["do"]]
      |> Enum.flat_map(fn
        list when is_list(list) -> Enum.flat_map(list, &flatten_action/1)
        %{} = m -> flatten_action(m)
        _ -> []
      end)

    branches =
      case a["branches"] do
        %{} = b -> b |> Map.values() |> Enum.flat_map(&flatten_action/1)
        list when is_list(list) -> Enum.flat_map(list, &flatten_action/1)
        _ -> []
      end

    [a | nested ++ branches]
  end

  defp flatten_action(list) when is_list(list), do: Enum.flat_map(list, &flatten_action/1)
  defp flatten_action(_), do: []

  defp bound_to_state?(node) do
    [node["value"], node["bind"], node["current"], node["progress"], node["max"], node["target"]]
    |> Enum.any?(fn v -> is_binary(v) and String.starts_with?(v, "$state.") end)
  end
end
