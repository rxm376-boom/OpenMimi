defmodule Autogenesis.Guests do
  @moduledoc """
  GUESTS §1: the people a guest is bringing, by NAME.

  WHY A DECLARED PROP AND NOT A PRIMITIVE. Every event with an RSVP already
  asks "bringing anyone?" and gets back a number. Some occasions only ever
  need the number (a park picnic, a pub quiz); some need every head named
  before the day (a seated dinner, a venue with a door list, a site with a
  waiver). That is one question with three answers, which is a declaration on
  the `Rsvp` the platform reads — the same shape as `transport`, `needs` and
  `asks` — not a second RSVP.

      "guest_names": "off"        the stepper alone (the default: an event
                                  that never declared it is unchanged)
                     "optional"   name them if you know, a number if you don't
                     "required"   every head named, and the party size IS the
                                  number of names

  WHAT HOLDS THE SEATS. `plus_ones` stays the count and stays authoritative
  for capacity in `off` and `optional` — somebody who knows they are bringing
  two but not yet who must still be able to answer, and those two seats have
  to be held meanwhile. In `required` the two facts collapse: the party size
  is derived from the names (`seats/3` is the ONE place that rule lives, so
  the write path, the mirror and the desk cannot disagree about it).

  A NAMED PLUS-ONE IS A NAME, NOT AN IDENTITY — no member key, no roster row,
  no RSVP of their own. They cannot be blasted, nudged, seated by
  `claim_assign` or counted as having answered anything. That is deliberate
  and it is the same refusal `Claims.person/3` and `Commitments` make: the
  platform never matches a typed name back to a person, because it is wrong
  the first time two guests are both called Sam. A page that needs the names
  as DATA reads them through `guests_target`, which is a list of strings.

  PRIVACY. The names ride the who's-going lists and are stripped exactly where
  those are (`GuestPrivacy.gate_rsvp/3` empties the lists for a viewer the
  guest-list gate does not admit, and the headcount survives on its own). The
  host-facing `people`/`owing` reads are hosts-only, like needs and transport
  people. `guests_target` is mirrored ONLY on an event whose guest list is
  open to everyone — see `Autogenesis.Rsvps.mirror_headcount/2`.
  """

  @modes ~w(off optional required)
  @name_max 60

  @doc "The closed vocabulary: off | optional | required."
  def modes, do: @modes

  @doc "The ceiling on one typed name."
  def name_max, do: @name_max

  @doc """
  What the page's own `Rsvp` declares in `guest_names`. A per-session Rsvp
  (`for`) never declares it — who somebody brings is a fact about coming to
  the event, not about turning up to one session of it, which is the same
  line `transport` draws.
  """
  def mode(ast) when is_map(ast) do
    case Autogenesis.Rsvps.event_rsvp_node(ast) do
      # TEAMS: a team is its people, so every teammate is named – the names
      # ARE the party, exactly as in "required".
      %{} = node -> if team_size_of(node), do: "required", else: mode_of(Map.get(node, "guest_names"))
      _ -> "off"
    end
  end

  def mode(_), do: "off"

  @team_sizes 2..6

  @doc """
  TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1, Oct 3 2026): how many play on a
  team when the event's Rsvp declares `teams` (2–6), else nil. A going answer
  is then one team: its name (`team`) and the member plus the teammates they
  name, at most `size - 1` of them.
  """
  def team_size(ast) when is_map(ast) do
    case Autogenesis.Rsvps.event_rsvp_node(ast) do
      %{} = node -> team_size_of(node)
      _ -> nil
    end
  end

  def team_size(_), do: nil

  @doc "The sizes a `teams` declaration takes."
  def team_sizes, do: Enum.to_list(@team_sizes)

  defp team_size_of(%{"teams" => n}) when is_integer(n) and n in @team_sizes, do: n

  defp team_size_of(%{"teams" => n}) when is_binary(n) do
    case Integer.parse(String.trim(n)) do
      {i, ""} when i in @team_sizes -> i
      _ -> nil
    end
  end

  defp team_size_of(_), do: nil

  @doc """
  How a team reads: the name it gave, else its people – "Mia & Kit".
  """
  def team_label(team, member_name, guest_names) do
    case is_binary(team) && String.trim(team) do
      t when is_binary(t) and t != "" -> t
      _ -> Enum.join([member_name | guest_names] |> Enum.reject(&(&1 in [nil, ""])), " & ")
    end
  end

  @doc "Read a declared value tolerantly. `true` means optional; anything unknown is off."
  def mode_of(v) when is_binary(v) do
    case String.trim(v) do
      m when m in @modes -> m
      "true" -> "optional"
      _ -> "off"
    end
  end

  def mode_of(true), do: "optional"
  def mode_of(_), do: "off"

  @doc "True when the page asks for names at all."
  def asked?(mode), do: mode in ["optional", "required"]

  @doc "True when a guest may not answer without naming everyone they bring."
  def required?(mode), do: mode == "required"

  @doc """
  Coerce whatever the client sent into `[%{"name" => "Ana"}]`, at most
  `allowed` of them. Accepts a list of strings or of maps carrying "name",
  which is the shape the renderer sends and the shape stored. Blank entries
  are dropped rather than kept as placeholders — an empty name is somebody
  the host has not been told about, and the gap is the fact worth having.

  Duplicates are NOT collapsed: two guests really can both be called Sam, and
  merging them would lose a head.
  """
  def normalize(list, allowed) when is_list(list) and is_integer(allowed) and allowed >= 0 do
    list
    |> Enum.map(&one_name/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.take(allowed)
    |> Enum.map(&%{"name" => &1})
  end

  def normalize(_, _), do: []

  defp one_name(%{"name" => n}), do: clean(n)
  defp one_name(%{name: n}), do: clean(n)
  defp one_name(n) when is_binary(n), do: clean(n)
  defp one_name(_), do: ""

  defp clean(n) when is_binary(n) do
    n
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
    |> String.trim()
    |> String.slice(0, @name_max)
  end

  defp clean(_), do: ""

  @doc """
  How many seats this answer takes BESIDES the member's own — the one place
  the `required` rule lives. In `required` the names are the party; in `off`
  and `optional` the count is, because a name may not be known yet.
  """
  def seats("required", _plus, guests) when is_list(guests), do: length(guests)
  def seats(_mode, plus, _guests) when is_integer(plus) and plus >= 0, do: plus
  def seats(_, _, _), do: 0

  @doc "The names on one row, in the order they were given."
  def names(%{guests: g}) when is_list(g), do: Enum.map(g, &one_name/1) |> Enum.reject(&(&1 == ""))
  def names(%{"guests" => g}) when is_list(g), do: Enum.map(g, &one_name/1) |> Enum.reject(&(&1 == ""))
  def names(_), do: []

  @doc "How many of this row's plus-ones are still unnamed (never negative)."
  def missing(row) do
    plus = plus_of(row)
    max(plus - length(names(row)), 0)
  end

  defp plus_of(%{plus_ones: p}) when is_integer(p), do: p
  defp plus_of(%{"plus_ones" => p}) when is_integer(p), do: p
  defp plus_of(_), do: 0

  @doc """
  Names against the people who brought them, for the HOST:
  `[%{key:, name:, plus_ones:, guests: ["Ana"], missing:}]`. Only rows
  bringing somebody. `rows` are already filtered to the answers that count
  (admitted, coming, on the event row) — this module does not know about
  approval, exactly like `Transport.people/2`.

  HOSTS ONLY. `GuestPrivacy.gate_rsvp/3` strips it for everyone else.
  """
  def people(rows, name_of) when is_list(rows) and is_map(name_of) do
    rows
    |> Enum.filter(&(plus_of(&1) > 0 or names(&1) != []))
    |> Enum.map(fn r ->
      key = to_string(Map.get(r, :member_key))

      %{
        key: key,
        name: Map.get(name_of, key, "Guest"),
        plus_ones: plus_of(r),
        guests: names(r),
        missing: missing(r)
      }
    end)
  end

  def people(_, _), do: []

  @doc """
  The people who owe the host a name — those bringing more heads than they
  have named. Only meaningful where the page ASKS; in `off` nobody owes
  anything. Hosts only, same as `people/2`.
  """
  def owing(rows, name_of) when is_list(rows) and is_map(name_of) do
    rows
    |> people(name_of)
    |> Enum.filter(&(&1.missing > 0))
  end

  def owing(_, _), do: []

  @doc """
  Counts for the page and the desk:

      %{named:, expected:, owing:, parties:, complete?:}

  `expected` is how many plus-ones there are altogether, `named` how many of
  them have a name, `owing` the difference, `parties` how many people are
  bringing somebody. Safe to publish — it is arithmetic over the headcount
  the page already shows, with no name in it.
  """
  def summary(rows, mode \\ "off")

  def summary(rows, mode) when is_list(rows) do
    expected = rows |> Enum.map(&plus_of/1) |> Enum.sum()
    named = rows |> Enum.map(&length(names(&1))) |> Enum.sum()

    %{
      named: named,
      expected: expected,
      owing: max(expected - named, 0),
      parties: Enum.count(rows, &(plus_of(&1) > 0)),
      complete?: expected == 0 or named >= expected,
      asked?: asked?(mode)
    }
  end

  def summary(_, mode),
    do: %{named: 0, expected: 0, owing: 0, parties: 0, complete?: true, asked?: asked?(mode)}

  @doc """
  The host-facing line: `"6 guests named · 2 still to name"`. nil when
  nobody is bringing anybody, so the desk shows no row rather than an empty
  one.
  """
  def line(%{expected: 0}), do: nil

  def line(%{named: named, owing: owing}) do
    [
      named > 0 && "#{named} guest#{if named == 1, do: "", else: "s"} named",
      owing > 0 && "#{owing} still to name"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
    |> case do
      "" -> nil
      s -> s
    end
  end

  def line(_), do: nil

  @doc """
  The list a page reads through `guests_target`: EVERYONE ATTENDING by name,
  the members who said yes and the people they are bringing, in one flat
  list a name badge, a door list or a seating source can walk.

      [%{"name" => "Priya", "key" => "42",  "with" => ""},
       %{"name" => "Ana",   "key" => "",    "with" => "Priya"}]

  A plus-one carries an EMPTY key on purpose — `key` is the platform's member
  id, and giving a typed name a synthetic one is the inference this module
  refuses. `with` names who brought them, which is what a door list needs.

  Going only: a maybe is not attending yet, and a page drawing badges for
  maybes prints badges for people who never come.
  """
  def roster(rows, name_of) when is_list(rows) and is_map(name_of) do
    rows
    |> Enum.filter(&(to_string(Map.get(&1, :status)) == "going"))
    |> Enum.flat_map(fn r ->
      key = to_string(Map.get(r, :member_key))
      host_name = Map.get(name_of, key, "Guest")

      [%{"name" => host_name, "key" => key, "with" => ""}] ++
        Enum.map(names(r), &%{"name" => &1, "key" => "", "with" => host_name})
    end)
  end

  def roster(_, _), do: []
end
