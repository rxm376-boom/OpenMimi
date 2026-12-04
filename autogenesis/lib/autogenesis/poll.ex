defmodule Autogenesis.Poll do
  @moduledoc """
  SKELETON §4: the declared vote pointer — READ ONLY, and deliberately narrow.

  WHY NARROW. An audit of the corpus found FIVE incompatible ways a page can
  store a vote: reaction rows keyed by post (book club), scoped upserts
  against an options collection (group vote), category-keyed upserts against
  the member roster with no options rows at all (secret ballot), a plain
  state-array upsert (tonight's watch pick), and rows the PLATFORM owns and
  writes server-side with no AST action anywhere (DatePoll). One pointer
  cannot name all five, and trying would produce a declaration that is wrong
  more often than it is right.

  So this covers exactly one shape — a list of options and a collection of
  vote rows pointing back at them — and it READS:

      "poll": [{"source": "suggestions", "votes": "votes",
                "vote_key": "post_id", "label": "title"}]

  SEVERAL VOTES ON ONE EVENT (COMPONENT-CONTRACT-PLAN §3b, owner, Sep 24
  2026). The pointer is a LIST, one entry per vote: a place vote and a poll on
  the film, or two polls, live on one page and the platform reads each. It
  was one map per event, so the add palette hid a second vote and a model
  that wanted two had nowhere to declare the other. An entry's `source` names
  it – two entries over one options list would be one vote counted twice, so
  sources are unique – and at most ONE entry settles the place, because the
  event has one place. (The date vote is not here: DatePoll is its own part
  and stays one per event.)

  Each entry:

    * `source`   the options list (bare name, never a `$state.` binding);
    * `votes`    the list of vote rows;
    * `vote_key` the field on a VOTE row naming the option it is for;
    * `label`    the option row's display field — default "label";
    * `match`    the option row's own key field — default "id".

  THERE IS STILL NO `winner_target`, and that is not an oversight. Promoting a
  winner INSIDE THE PAGE is a WRITE, and writes on this platform go through the
  host's own actions (book club's `advance_book` already does exactly this, as
  an owner-only sequence wired to the epoch rollover). A pointer that promised
  the platform would reorder your list and clear your votes would be writing a
  cheque the action layer does not cash.

  ONE THING CROSSES OVER, and only when the page says so: `"settles": "place"`.
  A vote whose options are PLACES is deciding a fact the platform owns — the
  event's venue — and until this existed the page could decide it and the
  platform could not see it: the map, the address gate, the `.ics`, the
  day-before push and the calendar all read `$context.event`, so the page said
  "we're going to Brighton" while the event still had no venue and the host
  retyped it in Event details. That is the double-entry the doctrine bans
  everywhere else.

  This is the THIRD bridge from page interaction to a platform field, after
  DatePoll's `date_target` (the date) and AvailabilityGrid's `slot_target` (the
  cadence), and it is deliberately the same shape: the host taps, the platform
  writes, the page never writes the fact itself. It differs from those two in
  one way — the venue IS readable from the page as `$context.event.venue`, so
  there is no mirror key to declare. One fact, one route: a declaration lives
  on `$context.event`, and a page gates its "it's settled" UI on that.

  `"place_field"` names the option row's field holding the place, defaulting to
  the display `label`. Hold a whole PlaceInput MAP there ({name, address,
  formatted, lat, lon}) and all of it travels; hold a plain NAME and the street
  and coordinates are read from the row's own `address` / `lat` / `lon` fields,
  which is the shape PlaceInput's recipe writes and the corpus stores.

  DATEPOLL IS NOT THIS. The platform owns DatePoll's rows
  (`build_channel.ex` writes them), fixes their shape, and already declares
  its winner through `date_target`; its own component doc forbids wiring AST
  vote logic to it. Never declare `poll` over a DatePoll's collection.
  """

  alias Autogenesis.{Collections, Sandbox}

  @doc """
  Every vote the page declares, normalized, in the order it lists them. An
  entry missing its source, votes or vote_key is skipped (the validator says
  why); anything but a list declares nothing.
  """
  def specs(%{"poll" => entries}) when is_list(entries), do: Enum.flat_map(entries, &List.wrap(entry_spec(&1)))
  def specs(_), do: []

  @doc """
  The FIRST declared vote, or nil – for a reader that only ever asks about one
  (it predates several votes). A reader that can hold more asks `specs/1`.
  """
  def spec(ast) do
    case specs(ast) do
      [first | _] -> first
      [] -> nil
    end
  end

  @doc "The declared vote whose options list is `source`, or nil."
  def find(ast, source) when is_binary(source), do: Enum.find(specs(ast), &(&1.source == source))
  def find(_ast, _source), do: nil

  @doc "The one vote that settles the event's place, or nil."
  def place_spec(ast), do: Enum.find(specs(ast), &(&1.settles == :place))

  @doc "One entry of the list, normalized; nil when it lacks source, votes or vote_key."
  def entry_spec(%{"source" => source, "votes" => votes, "vote_key" => key} = p)
      when is_binary(source) and source != "" and is_binary(votes) and votes != "" and is_binary(key) and key != "" do
    label = field(p["label"], "label")

    %{
      source: source,
      votes: votes,
      vote_key: key,
      label: label,
      match: field(p["match"], "id"),
      settles: settles(p["settles"]),
      place_field: field(p["place_field"], label)
    }
  end

  def entry_spec(_), do: nil

  @doc """
  REPAIR, at the build's repair pass: the two slips a model makes writing the
  list shape, each with exactly one right answer.

    * the old single-vote spelling – a MAP – becomes a one-entry list;
    * a `__poll_lock__` fire that does not say which vote it settles names
      the one entry that settles the place, when there is exactly one.

  Anything else is left for `PollValidator` to explain.
  """
  def repair(%{"poll" => %{} = one} = ast), do: repair(Map.put(ast, "poll", [one]))

  def repair(%{"poll" => entries} = ast) when is_list(entries) do
    case Enum.filter(entries, &match?(%{"settles" => "place", "source" => s} when is_binary(s), &1)) do
      [%{"source" => source}] -> name_locks(ast, source)
      _ -> ast
    end
  end

  def repair(ast), do: ast

  defp name_locks(%{"action_id" => "__poll_lock__", "action_payload" => %{} = payload} = node, source) do
    node = if Map.has_key?(payload, "poll"), do: node, else: put_in(node, ["action_payload", "poll"], source)
    Map.new(node, fn {k, v} -> {k, name_locks(v, source)} end)
  end

  # The bare option id ("$item.id") is the other half of the same slip: the
  # lock reads a map, so a bare id is wrapped with the vote it belongs to.
  defp name_locks(%{"action_id" => "__poll_lock__", "action_payload" => option} = node, source)
       when is_binary(option) and option != "" do
    node |> Map.put("action_payload", %{"option" => option, "poll" => source}) |> name_locks(source)
  end

  defp name_locks(%{} = node, source), do: Map.new(node, fn {k, v} -> {k, name_locks(v, source)} end)
  defp name_locks(list, source) when is_list(list), do: Enum.map(list, &name_locks(&1, source))
  defp name_locks(other, _source), do: other

  @doc """
  TELEMETRY (COMPONENT-CONTRACT-PLAN §3b): `vote_added` when a page gains a
  vote, from whichever door added it – "host" (the add palette), "mimi" (an
  edit Mimi made), "platform" (the group picks the place) or "create" (the
  page as first written). `votes` is how many the page carries now, so a
  second vote on one event is a row with votes >= 2; `settles` says whether
  the new one decides the place. Takes the trees before and after, so a door
  that added nothing fires nothing. Never raises into the write it follows.
  """
  def track_added(build_id, user_id, before, after_ast, door) do
    old = before |> as_ast() |> specs() |> Enum.map(& &1.source)
    now = after_ast |> as_ast() |> specs()
    added = Enum.reject(now, &(&1.source in old))

    if added != [] do
      Autogenesis.Funnel.track("vote_added", %{
        user_id: user_id,
        build_id: build_id,
        props: %{
          "door" => door,
          "votes" => length(now),
          "settles" => if(Enum.any?(added, &(&1.settles == :place)), do: "place", else: "")
        }
      })
    end

    :ok
  rescue
    _ -> :ok
  end

  defp as_ast(%{} = ast), do: ast
  defp as_ast(raw) when is_binary(raw), do: decode(raw)
  defp as_ast(_), do: %{}

  defp field(v, _default) when is_binary(v) and v != "", do: v
  defp field(_, default), do: default

  # A closed vocabulary of one. It is a vocabulary rather than a boolean
  # because the next thing a page might settle (a time, a menu) is a different
  # platform field with a different writer, and "settles": true would have to
  # be guessed at.
  defp settles("place"), do: :place
  defp settles(_), do: nil

  @doc "True when the page declares at least one vote."
  def declared?(ast), do: specs(ast) != []

  @doc """
  The ranked options of EVERY declared vote, in the page's order:

      [%{source, settles, options: [%{id, label, count}],
         leader: option | nil, tie?: boolean, total: integer}]

  Ties are reported rather than broken — "two of them level on 4" is a
  better thing for the manager to say than a coin flip. `[]` on a page with
  no vote.
  """
  def standings(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)
    state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})
    standings_from(ast, state, build.id)
  rescue
    _ -> []
  end

  def standings(build_id) when is_integer(build_id), do: standings(Sandbox.get_build!(build_id))
  def standings(_), do: []

  @doc "The same read for a caller already holding the AST and state."
  def standings_from(ast, state, build_id) do
    for spec <- specs(ast) do
      options = rows_for(build_id, ast, state, spec.source)
      votes = rows_for(build_id, ast, state, spec.votes)
      Map.merge(tally(options, votes, spec), %{source: spec.source, settles: spec.settles})
    end
  rescue
    _ -> []
  end

  @doc """
  The vote the event's OUTCOME is read from, out of `standings_from/3`'s list:
  the one deciding the place when there is one (it is the decision the
  platform acts on), else the first with votes in, else the first. nil when
  there is no vote.
  """
  def lead([_ | _] = all) do
    Enum.find(all, &(Map.get(&1, :settles) == :place)) ||
      Enum.find(all, &(Map.get(&1, :total, 0) > 0)) ||
      hd(all)
  end

  def lead(_), do: nil

  @doc "Pure: option rows + vote rows → standings."
  def tally(options, votes, spec) when is_list(options) and is_list(votes) do
    counts =
      votes
      |> Enum.filter(&is_map/1)
      |> Enum.map(&to_text(Map.get(&1, spec.vote_key)))
      |> Enum.reject(&(&1 == ""))
      |> Enum.frequencies()

    ranked =
      options
      |> Enum.filter(&is_map/1)
      |> Enum.flat_map(fn row ->
        id = to_text(Map.get(row, spec.match))
        label = to_text(Map.get(row, spec.label))

        if label == "", do: [], else: [%{id: id, label: label, count: Map.get(counts, id, 0)}]
      end)
      |> Enum.sort_by(& &1.count, :desc)

    {leader, tie?} =
      case ranked do
        [] -> {nil, false}
        [%{count: 0} | _] -> {nil, false}
        [top | rest] -> {top, Enum.any?(rest, &(&1.count == top.count))}
      end

    %{options: ranked, leader: leader, tie?: tie?, total: Enum.sum(Enum.map(ranked, & &1.count))}
  end

  def tally(_, _, _), do: empty()

  @doc """
  The brief's line for one vote: "Vote: Piranesi leads 5–3", or "Place vote:
  The Anchor leads 3–1" for the vote deciding where; nil when there is
  nothing to say.
  """
  def line(%{leader: nil}), do: nil

  def line(%{leader: leader, tie?: true, options: options} = st) do
    level = options |> Enum.filter(&(&1.count == leader.count)) |> length()
    "#{prefix(st)}: #{level} level on #{leader.count}"
  end

  def line(%{leader: leader, options: options} = st) do
    case Enum.find(options, &(&1.count < leader.count)) do
      nil -> "#{prefix(st)}: #{leader.label} leads on #{leader.count}"
      runner -> "#{prefix(st)}: #{leader.label} leads #{leader.count}–#{runner.count}"
    end
  end

  def line(_), do: nil

  @doc "One line per vote with something to say, in the page's order."
  def lines(all) when is_list(all), do: all |> Enum.map(&line/1) |> Enum.filter(&is_binary/1)
  def lines(_), do: []

  defp prefix(%{settles: :place}), do: "Place vote"
  defp prefix(_), do: "Vote"

  @doc """
  True when one of this page's votes settles the event's PLACE.
  """
  def settles_place?(ast), do: place_spec(ast) != nil

  @doc """
  Resolve one option id to the place it names, SERVER-SIDE, from the rows the
  pointer declares — never from anything the client sent. Same rule as
  `claim_assign`: the tap names a row, the server reads what is in it.

  `source` names the vote the tap came from (the lock says which, now that a
  page can carry several), and it must be the one that settles the place.

  Returns `{:ok, %{venue: .., address: .., lat: .., lon: ..}}` with everything
  but `venue` optional, or `:error` when the vote does not settle the place or
  the option is unknown or nameless.
  """
  def place_for(%Sandbox.Build{} = build, source, option_id) do
    ast = decode(build.raw_code)
    state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})

    with %{settles: :place} = spec <- find(ast, source),
         id when id != "" <- to_text(option_id),
         rows <- rows_for(build.id, ast, state, spec.source),
         %{} = row <- Enum.find(rows, &(is_map(&1) and to_text(Map.get(&1, spec.match)) == id)) do
      place_from_row(row, spec)
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def place_for(_, _, _), do: :error

  @doc "Pure half of `place_for/2`, so a test needs no build."
  def place_from_row(row, spec) when is_map(row) do
    raw = Map.get(row, spec.place_field)

    place =
      case raw do
        # What a PlaceInput writes. Its keys are the platform's own, so reading
        # them is not inference about a shape somebody invented.
        %{} = m ->
          %{
            venue: first_text(m, ["name", "label", "title", "formatted"]),
            address: first_text(m, ["address", "formatted"]),
            lat: num(Map.get(m, "lat")),
            lon: num(Map.get(m, "lon"))
          }

        # A plain name, with the rest of the place spread across SIBLING
        # fields — which is what PlaceInput's own recipe writes ("an
        # array_push over $local adds the row"), so the corpus stores places
        # this way. Reading four conventional keys off the row the pointer
        # named is bounded; it is not inference about a shape somebody
        # invented.
        other ->
          %{
            venue: to_text(other),
            address: first_text(row, ["address", "formatted"]),
            lat: num(Map.get(row, "lat")),
            lon: num(Map.get(row, "lon"))
          }
      end

    # Fall back to the display label, so a hand-typed option row still settles.
    venue = if place.venue == "", do: to_text(Map.get(row, spec.label)), else: place.venue

    if venue == "", do: :error, else: {:ok, %{place | venue: venue}}
  end

  def place_from_row(_, _), do: :error

  defp first_text(m, keys) do
    Enum.find_value(keys, "", fn k ->
      case to_text(Map.get(m, k)) do
        "" -> nil
        v -> v
      end
    end)
  end

  defp num(v) when is_number(v), do: v

  defp num(v) when is_binary(v) do
    case Float.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp num(_), do: nil

  defp empty, do: %{options: [], leader: nil, tie?: false, total: 0}

  defp rows_for(build_id, ast, state, source) do
    case Map.get(state, source) do
      [_ | _] = rows -> rows
      _ -> if collection?(ast, source), do: Collections.list(build_id, source), else: []
    end
  end

  defp collection?(ast, name) do
    Map.has_key?(Map.get(ast, "collections") || %{}, name) or
      Map.has_key?(Map.get(ast, "schemas") || %{}, name)
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp to_text(nil), do: ""
  defp to_text(s) when is_binary(s), do: String.trim(s)
  defp to_text(other), do: to_string(other)
end
