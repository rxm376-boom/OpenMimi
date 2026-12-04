defmodule Autogenesis.Season do
  @moduledoc """
  WHAT AN EVENT IS FOR, AND WHEN – read once, for the things served with it
  that used to be fixed in the app (Journeys 13 and 21: a Friendsgiving got
  the same 36 stickers and the same business looks as a board meeting).

  Two readings, both from facts the platform already holds, never a model
  call:

    * `occasion/1` – the occasion the host's own words name ("Jess & Theo's
      Friendsgiving" → `"thanksgiving"`), title first, then the sentence they
      typed. nil when nothing matches; the event still gets its season.
    * `month/1` – the month the event happens in (its `start_time`), else
      this month for an event with no date yet.

  `Autogenesis.Stickers` and `Autogenesis.Vibes.for_event/1` read them. Adding
  an occasion is one row in `@occasions` – no app release.
  """

  # {occasion, the words that name it}. Matched as whole words, case-free,
  # in this order: the first row that matches wins, so the specific
  # (friendsgiving) sits above the general (dinner).
  @occasions [
    {"thanksgiving", ~w(thanksgiving friendsgiving turkey harvest)},
    {"halloween", ~w(halloween spooky costume trick-or-treat haunted)},
    {"christmas", ~w(christmas xmas santa holiday holidays hanukkah festive)},
    {"new_year", ~w(nye new-year countdown)},
    {"valentines", ~w(valentine valentines galentines galentine)},
    {"birthday", ~w(birthday bday birthdays turning)},
    {"wedding", ~w(wedding engagement bridal bride groom rehearsal)},
    {"baby", ~w(baby shower gender-reveal sprinkle)},
    {"graduation", ~w(graduation grad commencement)},
    {"pride", ~w(pride)},
    {"beach", ~w(beach cleanup clean-up shoreline coast ocean surf)},
    {"volunteer", ~w(volunteer volunteers volunteering charity fundraiser donation)},
    {"potluck", ~w(potluck)},
    {"picnic", ~w(picnic bbq barbecue cookout)},
    {"dinner", ~w(dinner supper restaurant brunch tasting chef kitchen grill)},
    {"drinks", ~w(drinks cocktails happy-hour wine bar)},
    {"games", ~w(game games trivia poker board-game tournament)},
    {"books", ~w(book books reading)},
    {"music", ~w(concert gig band music karaoke dj)},
    {"sports", ~w(run race match soccer football basketball league marathon)}
  ]

  @doc "The occasion the host's words name, or nil."
  def occasion(build) when is_map(build) do
    words =
      [field(build, :title), field(build, :prompt)]
      |> Enum.join(" ")
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}\-]+/u, " ")
      |> String.split(" ", trim: true)
      |> MapSet.new()

    Enum.find_value(@occasions, fn {key, names} ->
      if Enum.any?(names, &MapSet.member?(words, &1)), do: key
    end)
  end

  def occasion(_), do: nil

  @doc "Every occasion key, for tests and the tables that read them."
  def occasions, do: Enum.map(@occasions, &elem(&1, 0))

  @doc "1–12: the month the event happens in, else this month."
  def month(build, today \\ Date.utc_today())

  def month(build, today) when is_map(build) do
    case field(build, :start_time) do
      <<_::binary-size(5), m::binary-size(2), _::binary>> ->
        case Integer.parse(m) do
          {n, ""} when n in 1..12 -> n
          _ -> today.month
        end

      _ ->
        today.month
    end
  end

  def month(_, today), do: today.month

  defp field(build, key) do
    case Map.get(build, key) || Map.get(build, to_string(key)) do
      v when is_binary(v) -> v
      _ -> ""
    end
  end
end
