defmodule Autogenesis.Transport do
  @moduledoc """
  PHASE-PLAN §2: how everyone is getting there.

  WHY A PROP AND NOT A PRIMITIVE. Almost every event has a transport
  question, and carpool-crew proves the mechanic works — but a primitive
  that is switched off on most events is a prop wearing a costume. The
  question belongs on the `Rsvp`, which is where the platform already asks
  people things, and the page declares `"transport": true` to have it asked.

  WHERE IT IS STORED, and why not the profile. On the RSVP row
  (`rsvps.transport`, `rsvps.spare_seats`) — never on the account. That is
  the owner's own rule from CARE-PLAN, in as many words: a profile primitive
  is a SLOW-CHANGING fact (diet, access needs, pronouns), and how someone is
  getting to a given event is a per-event fact that belongs on the event.
  Somebody who drove to the last three dinners may well need a lift to this
  one.

  THE VOCABULARY is closed, and deliberately three answers wide:

      driving      + "any spare seats?" — a number
      need_ride
      own_way

  Everything here READS. `summary/1` is counts (safe for the page);
  `people/2` puts names to them and is HOSTS ONLY — `GuestPrivacy.gate_rsvp`
  strips it for everyone else, exactly as it does for needs.

  DO NOT let this grow a map, a route, or a driver assignment. That is
  carpool-crew, the full-fat page for events where transport IS the event,
  and it already exists.
  """

  @modes ~w(driving need_ride own_way)
  @seats_max 8

  @labels %{
    "driving" => "Driving",
    "need_ride" => "Needs a ride",
    "own_way" => "Making their own way"
  }

  # First person, for the guest's own chips.
  @mine %{
    "driving" => "I'm driving",
    "need_ride" => "I need a ride",
    "own_way" => "Making my own way"
  }

  @doc "The closed vocabulary."
  def modes, do: @modes

  @doc "The ceiling on offered seats, regardless of what anyone types."
  def seats_max, do: @seats_max

  @doc "True when the string is one of the three."
  def valid?(m), do: m in @modes

  @doc "Third-person label (host lists, the desk)."
  def label(m), do: Map.get(@labels, to_string(m), to_string(m))

  @doc "First-person label (the guest's own chips)."
  def mine_label(m), do: Map.get(@mine, to_string(m), to_string(m))

  @doc "The vocabulary as the client renders it: [{key, label}]."
  def vocabulary, do: Enum.map(@modes, &%{"key" => &1, "label" => mine_label(&1)})

  @doc """
  True when the page ASKS. Reads the event's own `Rsvp` node — a per-session
  Rsvp (`for`) never asks: transport is a fact about getting to the event,
  not about turning up to one session of it.
  """
  def asked?(ast) when is_map(ast) do
    case Autogenesis.Rsvps.event_rsvp_node(ast) do
      %{"transport" => true} -> true
      %{"transport" => "true"} -> true
      _ -> false
    end
  end

  def asked?(_), do: false

  @doc """
  What the platform owns, as counts:

      %{need:, driving:, seats:, short:, answered:, balanced?:}

  `rows` are the RSVP rows that are actually COMING — a "no" is not a
  transport problem, and a pending approval is not in yet. Pass them
  already filtered; `summary/1` does not know about approval.
  """
  def summary(rows) when is_list(rows) do
    modes = Enum.map(rows, &to_string(Map.get(&1, :transport) || ""))
    need = Enum.count(modes, &(&1 == "need_ride"))
    driving = Enum.count(modes, &(&1 == "driving"))

    seats =
      rows
      |> Enum.filter(&(to_string(Map.get(&1, :transport) || "") == "driving"))
      |> Enum.map(&(Map.get(&1, :spare_seats) || 0))
      |> Enum.sum()

    %{
      need: need,
      driving: driving,
      seats: seats,
      short: max(need - seats, 0),
      answered: Enum.count(modes, &(&1 in @modes)),
      balanced?: need == 0 or seats >= need
    }
  end

  def summary(_), do: %{need: 0, driving: 0, seats: 0, short: 0, answered: 0, balanced?: true}

  @doc """
  Names against modes, for the host: `[%{key:, name:, mode:, seats:}]`.
  Only rows that answered. HOSTS ONLY — nothing that reaches a guest calls
  this.
  """
  def people(rows, names) when is_list(rows) and is_map(names) do
    rows
    |> Enum.filter(&valid?(to_string(Map.get(&1, :transport) || "")))
    |> Enum.map(fn r ->
      key = to_string(Map.get(r, :member_key))

      %{
        key: key,
        name: Map.get(names, key, "Guest"),
        mode: to_string(Map.get(r, :transport)),
        seats: Map.get(r, :spare_seats) || 0
      }
    end)
  end

  def people(_, _), do: []

  @doc """
  The GUEST-facing read: the others sorting lifts, for a viewer who is sorting
  one too. P2P-PLAN §2.

  `people/2` above is and stays the HOST's read — names, so the host can put two
  people together. This is the other half of that sentence, and it exists
  because the host was the only one who could: Ana said she needed a ride, Bo
  said he had two spare seats, and neither was ever told about the other.

  THREE RULES, and all three have to hold before one name crosses:

    * BOTH SIDES CONSENT. The viewer must have turned `share_transport` on, and
      so must the person named. A flag that was off when somebody answered
      cannot be turned on for them by anyone else (see `Rsvps`: the field is
      only written when the CLIENT sends it).
    * COMPLEMENTARY ONLY. Somebody needing a lift sees drivers WITH A SPARE
      SEAT; a driver with a spare seat sees the people needing one. Two riders
      are not shown each other — there is nothing for them to arrange, and the
      narrower the read the smaller the mistake.
    * NEVER YOURSELF.

  Returns the same row shape `people/2` does, so the client draws one list
  either way. STILL NO ASSIGNMENT: this hands over a name, exactly as the host
  had, and the arranging stays between the two people. The moduledoc's line
  about not growing a map, a route or a driver assignment is untouched.
  """
  def peers(rows, names, viewer_key) when is_list(rows) and is_map(names) do
    viewer = to_string(viewer_key || "")

    case Enum.find(rows, &(to_string(Map.get(&1, :member_key)) == viewer)) do
      nil ->
        []

      me ->
        if shared?(me) and valid?(to_string(Map.get(me, :transport) || "")) do
          wanted = complement(to_string(Map.get(me, :transport)))

          rows
          |> Enum.filter(fn r ->
            to_string(Map.get(r, :member_key)) != viewer and shared?(r) and
              matches?(r, wanted)
          end)
          |> people(names)
        else
          []
        end
    end
  end

  def peers(_rows, _names, _viewer), do: []

  # A rider wants drivers with room; a driver with room wants riders. Anything
  # else — own_way, a driver with no seats — has nobody to be shown.
  defp complement("need_ride"), do: :driver_with_room
  defp complement("driving"), do: :rider
  defp complement(_), do: :nobody

  defp matches?(r, :driver_with_room),
    do: to_string(Map.get(r, :transport)) == "driving" and (Map.get(r, :spare_seats) || 0) > 0

  defp matches?(r, :rider), do: to_string(Map.get(r, :transport)) == "need_ride"
  defp matches?(_r, _), do: false

  defp shared?(r), do: Map.get(r, :share_transport) == true

  @doc """
  The host-facing line: `"3 need a ride · 4 spare seats"`. nil when nobody
  has said anything, so the desk shows no row rather than an empty one.
  """
  def line(%{answered: 0}), do: nil
  def line(%{need: 0, seats: 0}), do: nil

  def line(%{need: need, seats: seats}) do
    [
      need > 0 && "#{need} need#{if need == 1, do: "s", else: ""} a ride",
      seats > 0 && "#{seats} spare seat#{if seats == 1, do: "", else: "s"}"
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
  The draft the host can post into the chat: who is driving with room, who
  needs a lift. Names only — no addresses, no times, no assignment. nil when
  there is nothing to match.
  """
  def match_text(%{} = summary, people) when is_list(people) do
    if summary.need == 0 or summary.seats == 0 do
      nil
    else
      drivers =
        people
        |> Enum.filter(&(&1.mode == "driving" and &1.seats > 0))
        |> Enum.map(&"#{&1.name} (#{&1.seats})")

      riders = people |> Enum.filter(&(&1.mode == "need_ride")) |> Enum.map(& &1.name)

      if drivers == [] or riders == [] do
        nil
      else
        "Lifts: #{Enum.join(drivers, ", ")} #{if length(drivers) == 1, do: "has", else: "have"} room. " <>
          "#{Enum.join(riders, ", ")} #{if length(riders) == 1, do: "needs", else: "need"} one – sort it between you?"
      end
    end
  end

  def match_text(_, _), do: nil

  @doc "Clamp an offered-seats value to something a car can hold."
  def clamp_seats(n) when is_integer(n), do: n |> max(0) |> min(@seats_max)

  def clamp_seats(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> clamp_seats(n)
      _ -> 0
    end
  end

  def clamp_seats(_), do: 0
end
