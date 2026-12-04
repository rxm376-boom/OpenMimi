defmodule Autogenesis.Place do
  @moduledoc """
  WHERE, IN ONE LINE — the card's third fact.

  SHELL-PLAN §1 gives every card on the home rail the same four facts in the
  same order: what, when, WHERE, who. A card that drops a line is not
  comparable to the one above it, and comparing is what a rail is for. So the
  place line is never omitted for an event that has one to give — an event
  with no venue yet renders "Place not set" rather than a hole.

  ## Why this needs no viewer

  The rail has no viewer gate of its own, which is exactly why it may only
  carry facts that survive every gate. The venue NAME is one: `GuestPrivacy`
  narrows an event's location to `%{"name" => …}` for a viewer it does not
  admit (`gate_detail/3`), `$context.event` publishes `venue` outside its
  gated keys, and the calendar file keeps the name while dropping the street.
  One name, one line, the same for everybody.

  What is NOT here, and must never be: the street, the coordinates (a lat/lon
  IS the address at 2dp), the arrival note, and above all the join link, which
  carries a floor of its own — nobody who has not answered may see it, whatever
  the rung says. Nothing in this module reads `join_url`; it reads only whether
  a link-shaped event exists at all.

  ## The two halves of the question

  SHAPE says whether anybody turns up (`Archetype.gathers?/1`); CHANNEL says
  where they are when they do (`Autogenesis.Channel`). A pledge drive and a
  habit log gather nobody, so they get `nil` and their cards say nothing about
  a place — the same rule that stopped the host desk nagging them for a venue.

  There is no conferencing-platform name anywhere in the schema, so a call
  says "Online" and nothing more. Inventing "Online · Zoom" from a link's host
  would be the rail guessing at a fact the platform never took.
  """

  alias Autogenesis.{Archetype, Channel}

  @unset "Place not set"

  @doc """
  The place line for a build, or nil when the event's shape has no attendees
  to put anywhere.

      "The Bell"               a venue
      "Online"                 a call, and nobody travels
      "The Bell · and online"  both, and there are two cohorts to plan for
      "Place not set"          it gathers, it travels, and nobody has said
  """
  def line(build) when is_map(build) do
    if Archetype.gathers?(build) do
      name = venue(build)

      cond do
        Channel.online?(build) and Channel.in_person?(build) ->
          if name, do: "#{name} · and online", else: "Online"

        Channel.online?(build) ->
          "Online"

        true ->
          name || @unset
      end
    end
  rescue
    _ -> nil
  end

  def line(_), do: nil

  @doc """
  The venue NAME, or nil. The one read of `location` any surface without a
  viewer may make.

  `Build.clean_location/1` already falls the name back to the street when a
  host typed only an address, so a name here can be a street the host wrote
  as their venue. That is their own words on their own event, which is a
  different thing from the platform disclosing a gated address field.
  """
  def venue(build) when is_map(build) do
    case Map.get(build, :location) do
      %{} = loc ->
        case loc["name"] || loc[:name] do
          n when is_binary(n) -> if String.trim(n) == "", do: nil, else: String.trim(n)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def venue(_), do: nil

  @doc "The words a card shows when an event that gathers has no venue yet."
  def unset, do: @unset
end
