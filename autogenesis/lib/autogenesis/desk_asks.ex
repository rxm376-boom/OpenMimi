defmodule Autogenesis.DeskAsks do
  @moduledoc """
  The examples that rotate through the desk's ask box (RUN-IT-PLAN §2).

  A blank box taught nothing, and a row of chips over it (the first cut)
  spent the desk's height and the host's attention on buttons. So the box's
  own placeholder does the teaching, one example at a time — and every
  example is THIS event's: "Tell me if nobody claims turkey by Friday" names
  the item that is actually unclaimed and the day before the event, "Tell me
  when 20 people RSVP" is the next round number above today's count.

  Two kinds, interleaved so the host learns the box does both:

    * watch — something to be told about ("Tell me when…"), which the
      assistant turns into a `[[remind: …]]` row the host confirms.
    * ask   — a question the desk's own rows justify ("Who hasn't answered?"
      only while somebody hasn't).

  Pure over the facts (`EventBrief.build/2`), the desk map and the event's
  `AutomationSuggestions`; no LLM. Never raises.
  """

  @max 5

  # Signals the desk already carries → the question that goes with them. A
  # signal is a row id, a row id prefix ("unclaimed:…"), or a watcher family
  # among the desk's concerns. Order is precedence.
  @signals [
    {["chase"], "Who hasn't answered yet?"},
    {["unclaimed:", "coverage"], "What's still unclaimed?"},
    {["waitlist"], "Who's on the waitlist?"},
    {["questions"], "What are guests asking?"},
    {["shortfall", "headcount"], "Will we have enough people?"},
    {["needs"], "Any dietary needs I should plan for?"},
    {["transport"], "Who needs a ride?"},
    {["split"], "Who still owes money?"}
  ]

  # EVENT-ALERTS-PLAN §3.5: an example in the box is a PROMISE that the desk
  # can watch it. Only suggestions whose shape `EventAlert` can compile are
  # offered, and `desk_asks_test.exs` runs each of these through
  # `EventAlert.preview/2`. "Tell me when everyone has voted on a date" and
  # "Tell me every time someone pledges" are not event facts, so they stay
  # suggestions elsewhere and never rotate through this box.
  @watchable %{
    "Tell me when the bring list is full" => %{"kind" => "count", "fact" => "open_claims", "op" => "eq", "value" => 0},
    "Tell me who hasn't responded by the night before" => %{
      "kind" => "still",
      "by" => %{"days_before" => 1},
      "at" => "18:00",
      "condition" => %{"kind" => "count", "fact" => "not_responded", "op" => "gt", "value" => 0}
    }
  }

  @doc "The examples for a build's desk."
  def for_build(build, desk, facts) do
    for_facts(facts, desk, suggestions(build))
  rescue
    _ -> []
  end

  @doc """
  Pure: examples from the facts, the desk map and the event's automation
  suggestions. A called-off event gets none.
  """
  def for_facts(facts, desk, suggestions \\ [])

  def for_facts(_facts, %{"phase" => "cancelled"}, _suggestions), do: []

  def for_facts(facts, desk, suggestions) when is_map(facts) and is_map(desk) do
    watches =
      [unclaimed_watch(facts), headcount_watch(facts), bring_full_do(facts), close_do(facts) | tell_me(suggestions)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    asks =
      @signals
      |> Enum.filter(fn {keys, _} -> Enum.any?(keys, &signalled?(&1, signals(desk))) end)
      |> Enum.map(fn {_, q} -> q end)

    watches
    |> interleave(asks)
    |> Enum.take(@max)
  end

  def for_facts(_facts, _desk, _suggestions), do: []

  # "Tell me if nobody claims turkey by Friday" — the first open item, by the
  # day before the event when that day is still ahead.
  defp unclaimed_watch(facts) do
    case Map.get(facts, :unclaimed) do
      [{_list, [item | _]} | _] when is_binary(item) ->
        # With no day to hold it to, "if nobody claims it" is not something
        # that can ever be true at a moment — so the example is the half that
        # can be watched (EVENT-ALERTS-PLAN §3.5).
        # Quoted, as the alert's own title quotes it (EventAlert.q/1): an
        # item is named as the host wrote it – "A taco topping" – and
        # re-casing it would change their words.
        case day_before(facts) do
          nil -> "Tell me when someone takes “#{item}”"
          day -> "Tell me if nobody claims “#{item}” by #{day}"
        end

      _ ->
        nil
    end
  end

  defp day_before(facts) do
    with %Date{} = next <- Map.get(facts, :next_date),
         days when is_integer(days) and days >= 2 <- Map.get(facts, :days_to_go) do
      next |> Date.add(-1) |> Calendar.strftime("%A")
    else
      _ -> nil
    end
  end

  # A capped event: when it is nearly full. Otherwise the next round number
  # above today's count.
  defp headcount_watch(facts) do
    left = Map.get(facts, :spots_left)
    going = get_in(facts, [:counts, :going]) || 0

    cond do
      # Nobody RSVPs to an event with no RSVP – a bake sale was offered
      # "Tell me when 10 people RSVP" (WALK-LOG Journey 40, Found broken 6).
      Map.get(facts, :asks_rsvp) == false -> nil
      is_integer(left) and left > 3 -> "Tell me when only 3 spots are left"
      is_integer(left) -> nil
      true -> "Tell me when #{round_up(going)} people RSVP"
    end
  end

  defp round_up(going) when going < 8, do: 10
  defp round_up(going), do: div(going + 5, 5) * 5

  # AUTOMATIONS (owner, Sep 25 2026): the box also teaches that Mimi can DO
  # something when something happens, not only tell. Each is this event's –
  # a bring list it has, a number above today's – and each is a shape the
  # alert reader compiles (`intended_shapes/1`, held by desk_asks_test).
  defp bring_full_do(facts) do
    case Map.get(facts, :unclaimed) do
      [{_list, [_ | _]} | _] -> "When the bring list is full, hide it"
      _ -> nil
    end
  end

  # A limit without setting a capacity: an event that has one already turns
  # people away by itself, so this is only offered where it has none.
  defp close_do(facts) do
    if is_nil(Map.get(facts, :spots_left)) and Map.get(facts, :asks_rsvp) != false,
      do: "When #{close_at(facts)} people are going, close RSVPs",
      else: nil
  end

  defp close_at(facts), do: round_up(round_up(get_in(facts, [:counts, :going]) || 0) + 5)

  defp tell_me(suggestions) do
    suggestions
    |> List.wrap()
    |> Enum.filter(&Map.has_key?(@watchable, &1))
    |> Enum.take(1)
  end

  @doc """
  Every watch example this module can put in the box, with the shape it
  promises (for the test that holds each one to `EventAlert.preview/2`).
  """
  def intended_shapes(facts) do
    unclaimed =
      case {unclaimed_watch(facts), Map.get(facts, :unclaimed)} do
        {text, [{_list, [item | _]} | _]} when is_binary(text) ->
          case day_before(facts) do
            nil ->
              [{text, %{"kind" => "named", "list" => "claimed_item_names", "value" => item}}]

            _ ->
              by = %{"date" => facts |> Map.get(:next_date) |> Date.add(-1) |> Date.to_iso8601()}
              [{text, %{"kind" => "still", "by" => by, "condition" => %{"kind" => "named", "list" => "open_item_names", "value" => item}}}]
          end

        _ ->
          []
      end

    headcount =
      case headcount_watch(facts) do
        "Tell me when only 3 spots are left" = t -> [{t, %{"kind" => "count", "fact" => "spots_left", "op" => "lte", "value" => 3}}]
        "Tell me when " <> rest = t -> [{t, %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => rest |> Integer.parse() |> elem(0)}}]
        _ -> []
      end

    doing =
      Enum.reject(
        [
          bring_full_do(facts) && {bring_full_do(facts), %{"kind" => "count", "fact" => "open_claims", "op" => "eq", "value" => 0, "edit" => "hide the bring list"}},
          close_do(facts) && {close_do(facts), %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => close_at(facts), "then" => "rsvp_close"}}
        ],
        &(&1 in [nil, false])
      )

    unclaimed ++ headcount ++ doing ++ Enum.map(@watchable, fn {t, s} -> {t, s} end)
  end

  defp interleave([w | ws], [a | as]), do: [w, a | interleave(ws, as)]
  defp interleave(ws, as), do: ws ++ as

  defp signals(desk) do
    row_ids = for %{"id" => id} <- List.wrap(desk["rows"]), is_binary(id), do: id
    families = for %{"family" => f} <- List.wrap(desk["concerns"]), is_binary(f), do: f
    row_ids ++ families
  end

  # A key ending in ":" is a prefix ("unclaimed:dessert").
  defp signalled?(key, signals) do
    if String.ends_with?(key, ":"),
      do: Enum.any?(signals, &String.starts_with?(&1, key)),
      else: key in signals
  end

  defp suggestions(build), do: Autogenesis.AutomationSuggestions.for_build(build)
end
