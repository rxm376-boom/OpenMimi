defmodule Autogenesis.Scheduling do
  @moduledoc """
  HOW FAR ALONG A `tbd` PAGE'S OWN SCHEDULING DECISION IS — read only, and
  deliberately narrow, for the same reason `Autogenesis.Poll` is narrow.

  A `tbd` event is the one row on the home rail with an open question on it,
  and the question has a shape the platform already understands: `tbd_target`
  says whether a DAY or a repeating SLOT is being settled, `Archetype.expects`
  says which instrument settles it, and both instruments carry a host lock-in
  that writes the lifecycle. What nothing could say was HOW IT WAS GOING —
  so the rail could report the state ("picking a day") and never the progress,
  which is the half a host actually acts on. "Ready to pick" is the sentence
  this module exists to be able to say.

  ## The two shapes, and only the two

  `Poll`'s moduledoc lists five incompatible ways a page can store a vote and
  covers exactly one. Same discipline here. This reads the two PLATFORM
  instruments and nothing else:

    * **DatePoll** — rows the platform itself writes (`date_poll_vote`), in
      the collection the node names (`"date_votes"` by default). One row per
      (person, date), so the rows are NOT the answer count: `voter_key` is
      `"<member>:<date>"` and the member half is the person.
    * **AvailabilityGrid** — rows `{id, slot, name, member}` in the array its
      `data_source` binds, which may be a `$state` key (every corpus grid
      today) or a collection. One row per (person, slot), so again the people
      are the distinct `member_field`, never the row count.

  A page that votes on a day some third way is not read here. It gets the
  shape line it always got, which is the same answer this module gives for a
  page carrying no instrument at all — and that is a real state worth saying,
  because it is the one where nobody CAN answer.

  ## Why it is safe on the rail

  `Rsvps.outstanding/2`'s argument, unchanged: this is an aggregate over two
  numbers anyone who can open the page can already count off it. No name, no
  key and no per-person fact reaches the payload. Contrast `EventBrief`,
  which is full of host-only facts and must never grow a guest-facing reader.

  ## Why it scales

  Bounded by the number of `tbd` events on one rail, which is small by
  construction — an event leaves the set the moment it has a date, and that
  is the whole point of the instrument. `progress_for_builds/1` takes the
  list, does the AST walks in memory (`raw_code` is already loaded by
  `Sandbox.list_builds`, so finding the instrument costs no query at all),
  and then spends AT MOST TWO batched reads for the whole list however long
  it is: one grouped query over `collection_records`, one `get_raw_many` over
  `app_state`. A per-row read here is the count flood coming back wearing a
  new noun — `ChannelSerializer` says so about its own payload, and this
  obeys it.
  """

  import Ecto.Query

  alias Autogenesis.Repo
  alias Autogenesis.AstWalker
  alias Autogenesis.Sandbox.CollectionRecord
  alias Autogenesis.Sandbox.Store

  @date_poll_default "date_votes"
  @member_field_default "member"

  @doc """
  Progress for every `tbd` build in the list, as
  `%{build_id => %{instrument: :date_poll | :slot_grid | nil, answered: n}}`.

  Builds that are not `tbd` are absent rather than zeroed: nothing is being
  decided on them, and a `0` would be a claim about a question nobody asked.
  Same reasoning as `outstanding`'s nil.

  HOW MANY PEOPLE HAVE ANSWERED, AND NOTHING ABOUT HOW MANY THERE ARE. The
  roster is `Rsvps.roster_sizes/1`'s and every card surface already has it
  batched — asking for it again here would spend a second query for a number
  the caller is holding, which is the shape of `spam_guard/3` being called
  twice. One fact, one owner.
  """
  def progress_for_builds(builds) when is_list(builds) do
    deciding =
      Enum.filter(builds, fn b ->
        Map.get(b, :lifecycle) == "tbd" and is_binary(Map.get(b, :raw_code))
      end)

    case deciding do
      [] ->
        %{}

      _ ->
        # ONE walk per build, in memory. `sources_for/1` returns everything
        # this build's instrument could be reading from; the reads below are
        # batched across all of them at once.
        found =
          Map.new(deciding, fn b -> {Map.get(b, :id), sources_for(decode(b))} end)

        rows = collection_rows(found)
        state = state_rows(found)

        Map.new(found, fn {id, spec} ->
          {id,
           %{
             instrument: spec && spec.instrument,
             answered: count_answered(spec, Map.get(rows, id, []), Map.get(state, id, %{}))
           }}
        end)
    end
  rescue
    # A count is never worth failing a rail payload over — the card falls back
    # to the shape line it drew before this existed.
    _ -> %{}
  end

  def progress_for_builds(_), do: %{}

  @doc """
  UX-AUDIT-5 M3 – WHO has answered one `tbd` event's decision: `{instrument,
  MapSet of member keys}`, or `{nil, empty}` when the page carries neither
  instrument (or is not `tbd`). The same two reads as `progress_for_builds/1`,
  for one build, and the same counting – so the desk's "5 have picked days"
  and the home screen's number can never disagree. Its keys are what the
  `not_voted` audience subtracts from the guest list.
  """
  def voters(build) do
    spec = if Map.get(build, :lifecycle) == "tbd", do: sources_for(decode(build))

    case spec do
      nil ->
        {nil, MapSet.new()}

      spec ->
        found = %{Map.get(build, :id) => spec}
        rows = collection_rows(found) |> Map.get(build.id, [])
        state = state_rows(found) |> Map.get(build.id, %{})
        {spec.instrument, answered_keys(spec, rows, state)}
    end
  rescue
    _ -> {nil, MapSet.new()}
  end

  @doc """
  EVERY VOTE THE PLATFORM IS RUNNING ON THIS EVENT RIGHT NOW, as one MapSet of
  voters' member keys each (MESSAGES-PLAN, owner Sep 25 2026: "haven't voted"
  is an audience while a vote is open – the date, the place, "whatever the
  poll is"). `[]` when nothing is being voted on. Three votes, because these
  are the three the platform owns and can say who took part in:

    * the date on a `tbd` event (DatePoll or availability grid, `voters/1`);
    * this round's day on a series whose guests pick it (the day poll's rows
      for the days still ahead in the round);
    * the place, while the group picks it (`GroupPicks.place_vote?/1`) on
      its `PlaceVote` – rows the platform wrote, each naming its voter.

  A vote a page built for itself is not here: `Poll` counts its options but
  five storage shapes cannot all say WHO voted, and an audience that guessed
  would message people who did vote.
  """
  def open_votes_voters(build, today \\ nil) do
    ast = decode(build)
    today = today || Autogenesis.Occurrence.event_today(build)

    [date_voters(build), round_voters(build, ast, today), place_voters(build, ast)]
    |> Enum.reject(&is_nil/1)
  rescue
    _ -> []
  end

  @doc """
  The DAY votes only – the date on a `tbd` event and this round's day –
  as `open_votes_voters/2` has them. The date vote's asks go to the people
  who haven't voted in THESE (owner, Sep 25 2026: the place vote has asks of
  its own now, so somebody who picked a day but not a place is not asked to
  pick a day again).
  """
  def day_votes_voters(build, today \\ nil) do
    ast = decode(build)
    today = today || Autogenesis.Occurrence.event_today(build)
    [date_voters(build), round_voters(build, ast, today)] |> Enum.reject(&is_nil/1)
  rescue
    _ -> []
  end

  @doc "Who has voted on the place while the group picks it, or nil when no place vote is open."
  def place_vote_voters(build) do
    place_voters(build, decode(build))
  rescue
    _ -> nil
  end

  defp date_voters(build) do
    case voters(build) do
      {nil, _} -> nil
      {_instrument, v} -> v
    end
  end

  defp round_voters(build, ast, today) do
    with true <- Autogenesis.GroupPicks.round_vote?(build),
         {_first, _last} <- Autogenesis.Occurrence.tba_window(build, today),
         %{collections: [collection | _]} <- sources_for(ast),
         rows when is_list(rows) <- Autogenesis.Collections.list(build.id, collection) do
      rows
      |> Enum.filter(fn r ->
        case Autogenesis.Occurrence.date_of(to_string(r["date"] || "")) do
          %Date{} = d -> Date.compare(d, today) != :lt
          _ -> false
        end
      end)
      |> Enum.map(&voter/1)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()
    else
      _ -> nil
    end
  end

  # THE PLACE VOTE IS A PRIMITIVE (owner, Sep 25 2026): who voted is read off
  # rows the PLATFORM wrote (`PlaceVote.voters/1`), never off a page's own –
  # which is the whole reason it moved. A page whose place vote predates it
  # (a pointer vote, written by the page) is not counted: an audience built
  # from rows the page wrote could message people who did vote.
  defp place_voters(build, ast) do
    if Autogenesis.PlaceVote.present?(ast) and Autogenesis.PlaceVote.open?(build),
      do: Autogenesis.PlaceVote.voters(build),
      else: nil
  end

  defp answered_keys(%{instrument: :date_poll}, rows, _state),
    do: rows |> Enum.map(&voter/1) |> Enum.reject(&is_nil/1) |> MapSet.new()

  defp answered_keys(%{instrument: :slot_grid} = spec, rows, state) do
    from_state =
      for key <- spec.state_keys,
          row <- List.wrap(Map.get(state || %{}, key)),
          is_map(row),
          do: row

    (rows ++ from_state) |> Enum.map(&marker(&1, spec.member_fields)) |> Enum.reject(&is_nil/1) |> MapSet.new()
  end

  @doc """
  What this page's scheduling decision runs on, or nil.

  `%{instrument: :date_poll | :slot_grid, collections: [name], state_keys:
  [key], member_fields: [field]}` — plural throughout because an audience fork
  can carry the same node twice and a page may legitimately hold more than
  one. The counts union them: a person who answered either has answered.
  """
  def sources_for(ast) when is_map(ast) do
    polls = nodes_of_type(ast, "DatePoll")
    grids = nodes_of_type(ast, "AvailabilityGrid")

    cond do
      polls != [] ->
        %{
          instrument: :date_poll,
          collections: Enum.uniq(Enum.map(polls, &to_string(&1["collection"] || @date_poll_default))),
          state_keys: [],
          member_fields: []
        }

      grids != [] ->
        sources = Enum.map(grids, &binding_of/1)

        %{
          instrument: :slot_grid,
          collections: for({:collection, c} <- sources, do: c) |> Enum.uniq(),
          state_keys: for({:state, k} <- sources, do: k) |> Enum.uniq(),
          member_fields:
            grids
            |> Enum.map(&to_string(&1["member_field"] || @member_field_default))
            |> Enum.uniq()
        }

      true ->
        nil
    end
  end

  def sources_for(_), do: nil

  # ── the two batched reads ────────────────────────────────────────────────

  # ONE grouped query for every collection every instrument on the list names.
  # Legacy pre-migration blobs (`build_stores` "collection:<name>") are NOT
  # read: lifting one is a WRITE, and a serializer that migrates data as a
  # side effect of drawing a card is a worse bug than a missing count. The
  # failure direction is safe — no rows found reads as nobody answered yet,
  # and the card falls back to its shape line.
  defp collection_rows(found) do
    pairs =
      for {id, %{collections: cs}} <- found, c <- cs, do: {id, c}

    case pairs do
      [] ->
        %{}

      _ ->
        ids = pairs |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
        names = pairs |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

        from(r in CollectionRecord,
          where:
            r.build_id in ^ids and r.surface == "internal" and
              r.collection in ^names,
          select: {r.build_id, r.data}
        )
        |> Repo.all()
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    end
  end

  # And one for the pages whose grid binds a $state array. "app_state" is a
  # single key across every build, which is what makes it one read.
  defp state_rows(found) do
    ids = for {id, %{state_keys: [_ | _]}} <- found, do: id

    case ids do
      [] -> %{}
      _ -> Store.get_raw_many(ids, "app_state")
    end
  end

  # ── counting ─────────────────────────────────────────────────────────────

  defp count_answered(nil, _rows, _state), do: 0

  defp count_answered(%{instrument: :date_poll}, rows, _state) do
    rows |> Enum.map(&voter/1) |> distinct_count()
  end

  defp count_answered(%{instrument: :slot_grid} = spec, rows, state) do
    from_state =
      for key <- spec.state_keys,
          row <- List.wrap(Map.get(state || %{}, key)),
          is_map(row),
          do: row

    (rows ++ from_state)
    |> Enum.map(&marker(&1, spec.member_fields))
    |> distinct_count()
  end

  # THE PEOPLE, NOT THE ROWS. A DatePoll holds one row per (person, date), so
  # one person voting for three dates is three rows — reading the row count as
  # "3 answered" was the obvious mistake and it is wrong in the flattering
  # direction, which is the kind that ships.
  defp voter(row), do: voter_of(row)

  @doc """
  WHO CAST A DATE VOTE: the member in its `voter_key`, `"<member>:<day>"`.
  The day is the part after the LAST colon, because a guest on the link is
  `guest:<id>` – cutting at the first colon made every link guest the one
  voter "guest", so none of them ever counted as having voted and "haven't
  voted" asked them again (found Sep 25 2026). A day, or a first/last range,
  holds no colon. A key with no colon at all is the member itself.
  """
  def voter_of(%{"voter_key" => key}) when is_binary(key) and key != "" do
    member =
      case String.split(key, ":") do
        [whole] -> whole
        parts -> parts |> Enum.drop(-1) |> Enum.join(":")
      end

    if member == "", do: nil, else: member
  end

  def voter_of(%{"created_by" => id}) when not is_nil(id), do: to_string(id)
  def voter_of(_), do: nil

  defp marker(row, fields) when is_map(row) do
    Enum.find_value(fields ++ [@member_field_default, "created_by"], fn f ->
      case Map.get(row, f) do
        v when is_binary(v) and v != "" -> v
        v when is_integer(v) -> to_string(v)
        _ -> nil
      end
    end)
  end

  defp marker(_, _), do: nil

  defp distinct_count(values) do
    values |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
  end

  # ── ast ──────────────────────────────────────────────────────────────────

  # `AstWalker.reduce_nodes/3` is the shared walk — every screen, every slot,
  # every audience fork, depth-capped. Deliberately not a fourth hand-rolled
  # recursion: `Questions.collections/1`'s moduledoc gives the reason two
  # walks over the same question is a bug waiting to happen.
  defp nodes_of_type(ast, type) do
    AstWalker.reduce_nodes(ast, [], fn node, acc ->
      if is_map(node) and node["type"] == type, do: [node | acc], else: acc
    end)
  end

  # A grid binds its marks with `data_source`. Every corpus grid today uses a
  # bare top-level `$state` key; a collection name is the other legal form.
  # A nested path ("$state.a.b") is neither, and reads as nothing rather than
  # being guessed at.
  defp binding_of(node) do
    case to_string(node["data_source"] || "") do
      "$state." <> rest ->
        if String.contains?(rest, "."), do: nil, else: {:state, rest}

      "" ->
        nil

      "$" <> _ ->
        nil

      name ->
        {:collection, name}
    end
  end

  defp decode(build) do
    case Jason.decode(Map.get(build, :raw_code) || "") do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end
end
