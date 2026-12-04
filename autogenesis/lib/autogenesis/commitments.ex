defmodule Autogenesis.Commitments do
  @moduledoc """
  GOOD-CASE §2 — what ONE person said they would do, and the words that
  remind them of it.

  THE GAP THIS FILLS. Every message the platform drafts today is addressed to
  a group: a blast to everyone, a chase to whoever has not answered, the
  day-before roundup to the people coming. But the thing that actually sinks
  an event is one person forgetting the one thing they took on — the lift
  nobody else knows was promised, the dessert that was the only dessert. That
  is not a broadcast; it is a sentence to one person about themselves.

  ## The boundary, which is the whole design

  A per-person reader must be able to say "you are driving" and must never be
  able to say "and Priya needs a lift". So:

    * every function here returns a LIST OF PEOPLE, and each person's entry
      contains only that person's own commitments;
    * `message/2` composes from that entry plus facts that are already public
      on the page — when it is, where it is. Nothing else may enter it;
    * this is deliberately NOT a function on `EventBrief`. That module is full
      of host-only facts (who needs what, who has not answered, names against
      needs) and one careless call there would put the roster in a guest's
      inbox. Same argument as `GuestPrivacy`.

  ## Who can be addressed at all

  Only somebody the platform can name AND key. Two sources qualify today:

    * TRANSPORT — `transport_people` derives from RSVP rows, and an RSVP row
      is a person, so it has carried `%{key:, name:}` from the start;
    * CLAIMS — a claim row carries a key when it was stamped (`claim_assign`)
      or when the page DECLARES its identity field (`holder_key` /
      `via.who_key`, GOOD-CASE §0). A bring list whose holder is a typed-in
      name has no key, gets no nudge, and is still perfectly well served by
      the roundup, which names people in text without addressing them.

  Matching a holder's name back to the guest list to manufacture a key is
  forbidden. It is the inference the platform refuses everywhere else, and it
  is wrong the first time two guests are both called Sam — where the cost is
  not a missing message but a message about somebody else's promise.

  ## When (DAYS-AND-SLOTS-PLAN §B)

  A list that says WHEN each item happens (the claims pointer's `at`, an
  appointment board's `at_key`) makes a commitment a time as well as a thing:
  the line says it ("you're on Greeter at 2 PM"), a reminder about ONE day
  names only that day's items (`people/2`), and `due_soon/3` is each person's
  own reminder shortly before their own time – the sweep sends it
  (`LifecycleSweeper`, "arc.soon").

  ## What is deliberately NOT here

    * an unanswered required ASK. That is something WRONG, `Watchers.asks/3`
      already fires about it by name, and `chase` is already the family that
      exists to collect an answer the host asked for. A second row about the
      same fact is not more helpful, it is two rows;
    * whose TURN it is in a round. No platform fact names that — `epochs`
      names a round, it does not hold a rota. Where a rotation is real it is
      on the claim list, and this reads that.
  """

  # No more than this many items named in one person's line; beyond it the
  # sentence stops being a reminder and becomes a list to audit.
  @max_items 3

  @doc """
  Everybody with a commitment coming due: `[%{key:, name:, lines: [...]}]`,
  one entry per person, sorted by name so the draft is stable.

  Pure over `EventBrief.assemble/7` output.
  """
  def people(facts, day \\ nil)

  def people(facts, day) when is_map(facts) do
    (driving(facts) ++ claimed(facts, day))
    |> Enum.group_by(& &1.key, & &1)
    |> Enum.map(fn {key, entries} ->
      %{
        key: key,
        name: entries |> Enum.map(& &1.name) |> Enum.find("Guest", &(&1 not in [nil, "", "Guest"])),
        lines: entries |> Enum.flat_map(& &1.lines) |> Enum.uniq()
      }
    end)
    |> Enum.reject(&(&1.lines == []))
    |> Enum.sort_by(&{&1.name, &1.key})
  end

  def people(_, _), do: []

  @doc """
  The reminder for one person: their own commitments, then when and where.

  Composed here rather than by a model on purpose — every clause is a fact
  the platform already holds, so there is nothing in it for anyone to have to
  check. The host still reads it before it goes.
  """
  # IN THE HOST'S WORDS since Sep 17 2026 ("nudge.reminder"), from the brief's
  # `:words` fact. The commitments, the when and the where are the slots.
  def message(%{lines: lines}, facts) when is_list(lines) and lines != [] do
    blank = fn v -> if v in [nil, ""], do: nil, else: v end

    Autogenesis.Words.render(Map.get(facts, :words) || %{}, "nudge.reminder", %{
      "commitments" => sentence_join(lines),
      "when" => blank.(sentence(Map.get(facts, :when_line))),
      "details" => blank.(sentence(Map.get(facts, :details_line)))
    })
  end

  def message(_, _), do: nil

  @doc """
  Just this person's own commitments, as one sentence and nothing else.

  ALERTS-PLAN §3.2 uses it to finish a line the platform is ALREADY sending —
  the day-before countdown, which every guest gets — rather than sending a
  second message beside it. `message/2` is the standalone version and opens
  with this, so the two cannot drift into two different ways of saying the
  same thing.
  """
  def own_line(person), do: own_line(person, nil)

  @doc """
  `own_line/1` in THIS event's words — WORDS-PLAN: the host can change the
  sentence around the commitments ("arc.commitments"); the commitments
  themselves are facts and stay the platform's.
  """
  def own_line(%{lines: lines}, build) when is_list(lines) and lines != [],
    do: Autogenesis.Words.text(build, "arc.commitments", %{"commitments" => sentence_join(lines)})

  def own_line(_, _), do: nil

  @doc """
  What ONE person has taken on, as a sentence of fact – "You're on Wed, Oct 7
  at 6 PM." – or nil. For their own confirmation email (walk, Journey 36: a
  neighbour took a night on the meal train and her email said only "your
  link back"). Their own items only, read off the claims pointer by key,
  the boundary this module keeps.
  """
  def taken_line(build, key) when is_binary(key) and key != "" do
    things =
      build
      |> Autogenesis.Claims.items()
      |> Enum.filter(fn i -> i[:item] not in [nil, ""] and Enum.any?(Map.get(i, :people, []), &(&1[:key] == key)) end)
      |> Enum.map(&phrase/1)
      |> Enum.uniq()

    case things do
      [] -> nil
      _ -> "You" <> String.replace_prefix(items_line(things), "you", "") <> "."
    end
  rescue
    _ -> nil
  end

  def taken_line(_, _), do: nil

  @doc """
  For the HOST's guest list: member key -> what they took on, "Wed, Oct 7 at
  6 PM" (several joined, at most three named). One claims read for the list.
  Hosts only – the caller gates it.
  """
  def taken_by_key(build) do
    build
    |> Autogenesis.Claims.items()
    |> Enum.flat_map(fn i ->
      for p <- Map.get(i, :people, []), keyed?(p[:key]), i[:item] not in [nil, ""], do: {p.key, phrase(i)}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {key, things} ->
      things = Enum.uniq(things)

      {key,
       case Enum.split(things, @max_items) do
         {named, []} -> sentence_join(named)
         {named, rest} -> "#{sentence_join(named)} and #{length(rest)} more"
       end}
    end)
  rescue
    _ -> %{}
  end

  @doc "The people from `people/1`, each with the words they would receive."
  def drafts(facts) do
    facts
    |> people()
    |> Enum.map(fn p -> Map.put(p, :text, message(p, facts)) end)
    |> Enum.reject(&(&1.text in [nil, ""]))
  end

  @doc """
  The desk's one-line summary of who would be reminded of what — the host
  reads this before anything is sent, so it names each person and their own
  commitment and nothing else.
  """
  def summary(drafts) when is_list(drafts) do
    drafts
    |> Enum.map(fn p -> "#{p.name}: #{sentence_join(p.lines)}" end)
    |> Enum.join("\n")
  end

  # ── the two sources ────────────────────────────────────────────────────────

  # PHASE-PLAN §2: they said they are driving. `need_ride` is not a
  # commitment — it is a request, and matching it is the transport watcher's
  # job, which proposes words to the whole group rather than to one person.
  defp driving(facts) do
    facts
    |> Map.get(:transport_people, [])
    |> Enum.filter(&(is_map(&1) and &1[:mode] == "driving" and keyed?(&1[:key])))
    |> Enum.map(fn p ->
      seats = p[:seats] || 0

      line =
        if seats > 0,
          do: "you're driving, with #{seats} spare seat#{if seats == 1, do: "", else: "s"}",
          else: "you're driving"

      %{key: p.key, name: p[:name] || "Guest", lines: [line]}
    end)
  end

  # SKELETON §1 + GOOD-CASE §0: they took something off the bring list, and
  # the row can say who they are.
  # A day given: only that day's timed items (an untimed one is every day's).
  defp claimed(facts, day) do
    facts
    |> Map.get(:claims, [])
    |> Enum.filter(&is_map/1)
    |> Enum.filter(&on_day?(&1, day))
    |> Enum.flat_map(fn item ->
      for p <- Map.get(item, :people, []), keyed?(p[:key]), item[:item] not in [nil, ""] do
        %{key: p.key, name: p[:name] || "Guest", items: [phrase(item)]}
      end
    end)
    |> Enum.group_by(& &1.key)
    |> Enum.map(fn {key, rows} ->
      items = rows |> Enum.flat_map(& &1.items) |> Enum.uniq()
      %{key: key, name: rows |> hd() |> Map.get(:name), lines: [items_line(items)]}
    end)
  end

  @doc """
  One item as a reminder says it: "Greeter at 2 PM" when it has a time, else
  just its name.
  """
  def phrase(%{at: %NaiveDateTime{} = at, item: item}), do: "#{item} at #{clock(at)}"
  def phrase(%{item: item}), do: item

  @doc "Is this item on `day`? An item with no time is on every day; no day given, every item."
  def on_day?(_item, nil), do: true
  def on_day?(%{at: %NaiveDateTime{} = at}, %Date{} = day), do: NaiveDateTime.to_date(at) == day
  def on_day?(%{at: %Date{} = d}, %Date{} = day), do: d == day
  def on_day?(_item, _day), do: true

  @doc """
  EACH PERSON'S OWN REMINDER, SHORTLY BEFORE THEIR OWN TIME (§B9): the keyed
  people whose timed items start after `now` and within `lead` minutes, one
  entry per person and time – `%{key, name, at, lines}`. Pure over the claim
  items (`Claims.items/1`); `now` is the event's wall clock. Only what they
  took on themselves, the boundary this whole module keeps.
  """
  def due_soon(items, %NaiveDateTime{} = now, lead) when is_list(items) and is_integer(lead) do
    horizon = NaiveDateTime.add(now, lead * 60, :second)

    items
    |> Enum.filter(fn
      %{at: %NaiveDateTime{} = at} -> NaiveDateTime.compare(at, now) == :gt and NaiveDateTime.compare(at, horizon) != :gt
      _ -> false
    end)
    |> Enum.flat_map(fn item ->
      for p <- Map.get(item, :people, []), keyed?(p[:key]), item[:item] not in [nil, ""] do
        {p.key, p[:name] || "Guest", item.at, item.item}
      end
    end)
    |> Enum.group_by(fn {key, _name, at, _item} -> {key, at} end)
    |> Enum.map(fn {{key, at}, rows} ->
      things = rows |> Enum.map(&elem(&1, 3)) |> Enum.uniq()
      %{key: key, name: rows |> hd() |> elem(1), at: at, lines: [items_line(things)]}
    end)
    |> Enum.sort_by(&{NaiveDateTime.to_iso8601(&1.at), &1.name})
  end

  def due_soon(_, _, _), do: []

  @doc "The words one person gets before their own time (\"arc.soon\")."
  def soon_message(build, %{at: at, lines: lines}) do
    Autogenesis.Words.text(build, "arc.soon", %{
      "title" => Map.get(build, :title) || "Your event",
      "time" => clock(at),
      "commitments" => sentence_join(lines)
    })
  end

  defp clock(%NaiveDateTime{} = at), do: Autogenesis.ShareCopy.time_phrase(Calendar.strftime(at, "%H:%M"), nil)

  defp items_line(items) do
    case Enum.split(items, @max_items) do
      {named, []} -> "you're on #{sentence_join(named)}"
      {named, rest} -> "you're on #{sentence_join(named)} and #{length(rest)} more"
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  # A key is a member key or it is nothing. Blank, nil and the placeholder a
  # missing lookup leaves behind are all "the platform cannot address this".
  defp keyed?(k), do: is_binary(k) and String.trim(k) != ""

  defp sentence_join([one]), do: one
  defp sentence_join([a, b]), do: "#{a} and #{b}"

  defp sentence_join(list) when is_list(list) do
    {front, [last]} = Enum.split(list, length(list) - 1)
    "#{Enum.join(front, ", ")} and #{last}"
  end

  defp sentence_join(_), do: ""

  # `details_line` arrives unpunctuated and `when_line` sometimes does — the
  # roundup shipped "Maya's place, 14 Elm St Still to sort" the first time,
  # which only printing the sentence caught.
  defp sentence(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> if String.last(t) in [".", "!", "?"], do: t, else: t <> "."
    end
  end

  defp sentence(_), do: nil
end
