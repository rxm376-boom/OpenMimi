defmodule Autogenesis.NudgeDrafter do
  @moduledoc """
  HOST-PLAN "Run it" — the words a desk row's Nudge opens the composer with.

  NO MODEL (MESSAGES-PLAN, owner, Sep 25 2026: "it's dumb – a wasted call,
  and it can't match the host's tone"). This module drafted with the model
  until then; the last caller, the chase sheet's "Try another", went with
  ASKING-PLAN. What is left is `wording/3`: a row never opens an empty
  composer, and the host edits before anything is sent.

  THE EVENT'S OWN LINE WHERE THERE IS ONE (ASKING-PLAN §2). A nudge whose
  message Mimi also sends – the ask to people who haven't answered, the vote,
  the maybes, the host's own questions – opens on that message's words for
  THIS event (`Words.text/3`: the host's, else Mimi's voiced for the event,
  else the table's), so the desk and Mimi speak with one voice. The rest are
  written out here.
  """

  @doc """
  THE WRITTEN-OUT WORDING for one nudge – no model call. MESSAGES-PLAN (owner,
  Sep 25 2026): a desk row's "Nudge" opens the one composer with these words
  in it, ready to edit (`BuildChannel.Hosting`), so a row never opens empty.
  `when_line` is the brief's, passed in so a desk with several rows reads the
  brief once.
  """
  def wording(build, params, when_line) do
    t = build.title || "our event"
    when_bit = if is_binary(when_line), do: " – #{String.downcase(when_line)}", else: ""

    # A vote, not an RSVP: the chase on a date-to-be-picked event (and any
    # open vote) asks for the vote.
    topic =
      case params["audience"] do
        "not_voted" -> "vote"
        "not_voted_place" -> "place_vote"
        _ -> topic_of(params)
      end

    case own_line(build, topic, params, when_line) do
      line when is_binary(line) and line != "" -> line
      _ -> written(topic, t, when_bit, params)
    end
  rescue
    _ -> "Hey! Are you in? Tap Going or Can't so I can plan."
  end

  # The Words message a topic shares with what Mimi sends, filled for this
  # event – nil when the topic has none.
  defp own_line(build, topic, params, when_line) do
    vars = %{"title" => build.title || "our event", "when" => when_line}

    case topic do
      "vote" -> Autogenesis.Words.text(build, "ask.vote.halfway", vars)
      "place_vote" -> Autogenesis.Words.text(build, "ask.place.halfway", vars)
      "chase" -> Autogenesis.Words.text(build, "ask.halfway", vars)
      "maybes" -> Autogenesis.Words.text(build, "maybes.ask", vars)
      "asks" ->
        case items(params) do
          [q | _] -> Autogenesis.Words.text(build, "asks.ask", Map.put(vars, "question", q))
          _ -> nil
        end

      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp written(topic, t, when_bit, params) do
    case topic do
      "vote" -> "Quick one for #{t} – we're still picking. Vote on the event when you get a sec, so we can lock it in."
      "place_vote" -> "Where should we go for #{t}? Put a place up or vote for one on the event."
      "chase" -> "Quick nudge – #{t}#{when_bit}. Are you in? Tap Going or Can't so I can plan around it."
      "unclaimed" -> "Still looking for someone to cover #{items_phrase(params)} for #{t}. Can you grab one?"
      "day_of" -> "It's today! #{t}#{when_bit}. See you there."
      "thank_you" -> "Thanks for coming to #{t}! Drop your photos and settle up while it's fresh."
      "settle_up" -> "Quick one – the #{t} split is ready. Settle up when you get a sec."
      "photos" -> "Got photos from #{t}? Add them to the wall so we all have them."
      "check_in" -> "How's it going over there? #{t} has gone quiet – anything to add?"
      "weather" -> "Heads up – the forecast for #{t} isn't great. Bring a layer or an umbrella, and I'll shout if we move the time."
      "needs" -> "Quick one for #{t} – we've got a few dietary needs in the group. Label what you bring and go easy on the nuts."
      "asks" -> "Quick one for #{t} – I still need #{items_phrase(params)} from a few of you. Tap your RSVP and answer when you get a sec."
      # UX-AUDIT-2 M4: the maybes, a few days out – one question, two answers.
      "maybes" -> "Still a maybe for #{t}#{when_bit}? I'm sorting numbers now – tap Going or Can't so I can plan around it."
      # UX-AUDIT-5 M2: the people whose yes came before the day moved.
      "moved" -> "#{t} moved#{when_bit}. Can you still make it? Tap Going, Maybe or Can't so I know the numbers."
      # The guest list's own reveal (Sep 27 2026): the names just appeared.
      "list_reveal" -> "Who's coming to #{t} is up – have a look on the event."
      _ -> "Hey! #{t}#{when_bit}. Are you in?"
    end
  end

  defp topic_of(params) do
    case params["topic"] do
      t when is_binary(t) and t != "" -> t
      _ -> if params["audience"] == "not_responded", do: "chase", else: "general"
    end
  end

  defp items(params), do: List.wrap(params["items"]) |> Enum.filter(&is_binary/1)

  defp items_phrase(params) do
    case items(params) do
      [] -> "the open items"
      [a] -> a
      [a, b] -> "#{a} or #{b}"
      [a, b | rest] -> "#{a}, #{b} or #{length(rest)} more"
    end
  end
end
