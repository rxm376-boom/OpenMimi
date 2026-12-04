defmodule Autogenesis.PlaceVote do
  @moduledoc """
  THE PLACE VOTE – a PRIMITIVE (owner, Sep 25 2026: "yes a place vote should
  be a platform primitive (including having a watcher over it)").

  ## Why it moved

  The place vote was built as a POINTER: a page's own options list and vote
  rows, written by the page's own actions, which the platform only READ
  (`Autogenesis.Poll`, `"settles": "place"`), plus a host tap that wrote the
  venue (`__poll_lock__`). That was right while the platform only needed to
  read the standings. Two rulings of the same day made it wrong: "Haven't
  voted" became an AUDIENCE – the platform decided who got a message from
  rows the page wrote – and a vote began to ask a guest on the link for a name
  and an email, a gate an ordinary page write has no door to hang on. By the
  component axis (`ComponentReference`'s moduledoc: "the SERVER must own the
  write → a PRIMITIVE"), both are the server's. So the vote is now ONE node,
  `PlaceVote`, like `DatePoll`: the platform draws it, writes every row
  through reserved channel events, and reads WHO voted off rows it wrote.

  ## The rows (one collection, the node's `collection`, default "place_votes")

      %{"kind" => "option", "place" => "Blue Bottle", "address" => …,
        "lat" => …, "lon" => …, "voter_key" => "<member>:suggest:<slug>",
        "name" => <who suggested it>}
      %{"kind" => "vote", "option" => <option row id>,
        "voter_key" => "<member>:vote", "name" => <who voted>}

  One vote per person (the vote row is keyed `<member>:vote`, so a new pick
  replaces the old). The `voter_key` always starts `<member>:` – the shape
  `GuestNames` reads to mark a viewer's own rows (`mine`) and to cut everyone
  else's names by the node's `identity`, as a DatePoll's are.

  ## What reads it

  The platform, never the page: `standings/1` (the desk, the brief, the
  watcher `Watchers.place_vote/3`), `voters/1` ("haven't voted",
  `Scheduling.open_votes_voters/2`), `place_for/2` (the host's lock-in,
  `place_vote_lock`, which writes the venue through `Sandbox.set_event_details/2`
  – the details sheet's own writer, so the change notice, the calendar
  revision and the day-before push follow). A page DECLARES the collection
  (`[]` in state, a `collection_query` on mount) exactly as it does a
  DatePoll's, so its rows reach the page through ordinary state sync.

  Pages from before keep their pointer vote: it still renders, still locks
  in (`poll_lock`), and `GroupPicks` still counts it as the page's place vote
  so a second one is never added. It no longer counts toward "haven't voted",
  because who voted in it was written by the page.
  """

  alias Autogenesis.Collections

  @default "place_votes"
  @max_options 30

  def default_collection, do: @default
  def max_options, do: @max_options

  # ── the tree ──────────────────────────────────────────────────────────────

  @doc "Every collection a PlaceVote on this page writes into (base tree and forks)."
  def collections(ast) when is_map(ast), do: ast |> collect([]) |> Enum.reverse() |> Enum.uniq()
  def collections(_), do: []

  defp collect(%{"type" => "PlaceVote"} = node, acc),
    do: node |> Map.delete("type") |> Map.values() |> Enum.reduce([to_string(node["collection"] || @default) | acc], &collect/2)

  defp collect(%{} = node, acc), do: node |> Map.values() |> Enum.reduce(acc, &collect/2)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_, acc), do: acc

  @doc "Does the page carry a PlaceVote?"
  def present?(ast), do: collections(ast) != []

  @doc """
  The screen holding the page's PlaceVote, for "See votes" – `%{screen: id}`
  (nil for a single-root page), or nil when there is no PlaceVote.
  """
  def location(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Enum.find_value(screens, fn {id, tree} -> if collections(tree) != [], do: %{screen: id} end)

      _ ->
        if collections(ast["ui"]) != [], do: %{screen: nil}
    end
  end

  def location(_), do: nil

  # ── the rows ──────────────────────────────────────────────────────────────

  @doc """
  The member key a row belongs to, or nil: the key less its known ending
  (`:vote`, `:suggest:<slug>`). Never cut at the first colon – a guest on the
  link is `guest:<id>`, and doing so made every link guest the one member
  "guest", so none of them counted as having voted (found Sep 25 2026).
  """
  def member_of(%{"voter_key" => key}) when is_binary(key) do
    member =
      cond do
        String.ends_with?(key, ":vote") -> String.replace_suffix(key, ":vote", "")
        String.contains?(key, ":suggest:") -> key |> String.split(":suggest:") |> Enum.drop(-1) |> Enum.join(":suggest:")
        true -> nil
      end

    if member in [nil, ""], do: nil, else: member
  end

  def member_of(_), do: nil

  @doc "The key a member's vote row carries."
  def vote_key(member), do: "#{member}:vote"

  @doc "The key a member's suggestion carries (one per place per person)."
  def suggest_key(member, place), do: "#{member}:suggest:#{slug(place)}"

  @doc "A place's name, compared the way two suggestions are judged the same."
  def slug(place), do: place |> to_string() |> String.downcase() |> String.replace(~r/[^a-z0-9]+/u, "-") |> String.trim("-")

  @doc "The options and the votes of one collection: `{options, votes}`."
  def split(rows) when is_list(rows) do
    {Enum.filter(rows, &match?(%{"kind" => "option"}, &1)), Enum.filter(rows, &match?(%{"kind" => "vote"}, &1))}
  end

  @doc """
  HOW THE VOTE STANDS on this event, or nil when the page has no PlaceVote:
  `%{collection:, options: [%{id, place, address, votes}] (most votes first),
  voted: n, voters: MapSet, leader: option | nil, next: n, screen:}`.
  """
  def standings(%{id: id, raw_code: raw}) when is_integer(id) and is_binary(raw) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw),
         [collection | _] <- collections(ast) do
      standings_of(Collections.list(id, collection), collection, location(ast))
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def standings(_), do: nil

  @doc false
  # Pure over the rows, for the tests and the watcher's synthetic paths.
  def standings_of(rows, collection, location \\ nil) do
    {options, votes} = split(List.wrap(rows))
    by_option = Enum.frequencies_by(votes, &to_string(&1["option"]))

    ranked =
      options
      |> Enum.map(fn o ->
        id = to_string(o["id"])
        %{id: id, place: o["place"], address: o["address"], votes: Map.get(by_option, id, 0)}
      end)
      # Most votes first; a tie keeps the order the places were put up.
      |> Enum.with_index()
      |> Enum.sort_by(fn {o, i} -> {-o.votes, i} end)
      |> Enum.map(&elem(&1, 0))

    live = MapSet.new(ranked, & &1.id)
    voters = votes |> Enum.filter(&MapSet.member?(live, to_string(&1["option"]))) |> Enum.map(&member_of/1) |> Enum.reject(&is_nil/1) |> MapSet.new()

    {leader, next} =
      case ranked do
        [%{votes: v} = top | rest] when v > 0 -> {top, (List.first(rest) || %{votes: 0}).votes}
        _ -> {nil, 0}
      end

    %{
      collection: collection,
      options: ranked,
      voted: MapSet.size(voters),
      voters: voters,
      leader: leader,
      next: next,
      screen: location && location[:screen]
    }
  end

  @doc "WHO HAS VOTED, as member keys – rows the platform wrote. Empty with no PlaceVote."
  def voters(build) do
    case standings(build) do
      %{voters: v} -> v
      _ -> MapSet.new()
    end
  end

  @doc """
  The option row a host is locking in, as the place it names:
  `{:ok, %{venue:, address:, lat:, lon:}}` or `:error`. The id is all the
  client sends; the place is read off the row the platform wrote.
  """
  def place_for(build, collection, option_id) do
    case Enum.find(Collections.list(build.id, collection), &(match?(%{"kind" => "option"}, &1) and to_string(&1["id"]) == to_string(option_id))) do
      %{"place" => place} = row when is_binary(place) and place != "" ->
        {:ok, %{venue: place, address: row["address"], lat: row["lat"], lon: row["lon"]}}

      _ ->
        :error
    end
  rescue
    _ -> :error
  end

  @doc """
  A suggestion as the channel will write it, or `{:error, words}`. `place` is
  the picked place map (`name`, `formatted`/`address`, `lat`, `lon`) or a bare
  name typed by hand. Refuses a place already on the list (by name) and a
  list that is full.
  """
  def suggestion(existing, member, name, place) do
    title =
      case place do
        %{} = p -> p["name"] || p["formatted"] || p["address"]
        s when is_binary(s) -> s
        _ -> nil
      end
      |> to_string()
      |> String.trim()
      |> String.slice(0, 120)

    {options, _} = split(existing)

    cond do
      title == "" ->
        {:error, "Which place? Type a name or pick one."}

      Enum.any?(options, &(slug(&1["place"]) == slug(title))) ->
        {:error, "Someone already put that one up – vote for it."}

      length(options) >= @max_options ->
        {:error, "That's plenty of places – vote for one of them."}

      true ->
        p = if is_map(place), do: place, else: %{}

        {:ok,
         %{
           "kind" => "option",
           "place" => title,
           "address" => String.slice(to_string(p["formatted"] || p["address"] || ""), 0, 240),
           "lat" => number(p["lat"]),
           "lon" => number(p["lon"]),
           "voter_key" => suggest_key(member, title),
           "name" => name || "Guest"
         }}
    end
  end

  defp number(n) when is_number(n), do: n

  defp number(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> f
      :error -> nil
    end
  end

  defp number(_), do: nil

  @doc """
  Is the place still the group's to pick on this event? Not while the event
  has a venue (locked in or typed). Otherwise yes when the host said the group
  picks it, or when the page carries a PlaceVote anyway (a template or a page
  built with one – the block on the page is the declaration).
  """
  def open?(build) do
    not venue_set?(build) and (Map.get(build, :place_vote) == true or page_has?(build))
  end

  defp venue_set?(build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" -> true
      _ -> false
    end
  end

  defp page_has?(%{raw_code: raw}) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> present?(ast)
      _ -> false
    end
  end

  defp page_has?(_), do: false
end
