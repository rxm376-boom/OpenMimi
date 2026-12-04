defmodule Autogenesis.PageDays do
  @moduledoc """
  THE DAY THE PAGE'S OWN WORDS NAME (walk, Sep 28 2026).

  The line that says when is bound (`$context.event.when`) and follows the
  host. The words the model wrote around it at creation – an overline "Every
  Thursday", a pitch "Runs every Thursday" – do not. The day moved to Tuesday
  and the page went on saying Thursday under a correct "Every Tuesday · 7 PM".

  This reads which weekday the page's words tie the event to, and which day
  the event is really on, so a watcher (`Watchers.page_day/3`) can tell the
  host. It never rewrites anything: the words are the host's.

  ONLY SCHEDULE PHRASES COUNT – "every Thursday", "every other Thursday",
  "Thursdays", "this Thursday", "next Thursday". A bare weekday is usually
  something else ("RSVP by Friday" on a Saturday party), and a desk row that
  can never be right trains hosts to ignore the desk.
  """

  @days ~w(monday tuesday wednesday thursday friday saturday sunday)
  @short %{
    "mon" => "monday",
    "tue" => "tuesday",
    "wed" => "wednesday",
    "thu" => "thursday",
    "fri" => "friday",
    "sat" => "saturday",
    "sun" => "sunday"
  }

  @alt Enum.join(@days, "|")
  @phrase Regex.compile!("\\b(?:(?:every\\s+(?:other\\s+)?|this\\s+|next\\s+)(#{@alt})s?|(#{@alt})s)\\b", "iu")

  @doc """
  The weekdays (lower-case, full) that the page's words name in a schedule
  phrase: the tree's own text, and the event's current state (where a pitch
  the host can edit lives). The tree's seed `state` is skipped – the current
  state stands in for it. Pure bindings (`$context.event.when`) are skipped.
  """
  def scheduled(ast, state) do
    tree = if is_map(ast), do: Map.delete(ast, "state"), else: ast

    (strings(tree) ++ strings(state))
    |> Enum.flat_map(&days_in/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "The weekdays a string names in a schedule phrase."
  def days_in(text) when is_binary(text) do
    @phrase
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.map(fn groups -> groups |> Enum.reject(&(&1 == "")) |> List.first() end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.downcase/1)
  end

  def days_in(_), do: []

  @doc """
  The weekday the event is on, or nil when it has no single one: a dated
  one-day event's day, or a weekly / every-other-week series' day. Several
  days, a monthly or daily rhythm, a day still being picked – nil.
  """
  def expected(build) do
    param = to_string(Map.get(build, :lifecycle_param) || "")

    case Map.get(build, :lifecycle) do
      "recurring" ->
        case Regex.run(~r/^(?:bi)?weekly:(mon|tue|wed|thu|fri|sat|sun)\b/, param) do
          [_, dow] -> @short[dow]
          _ -> nil
        end

      "dated" ->
        case Date.from_iso8601(param) do
          {:ok, d} -> Enum.at(@days, Date.day_of_week(d) - 1)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp strings(v) when is_binary(v) do
    if String.starts_with?(v, "$") and not String.contains?(v, " "), do: [], else: [v]
  end

  defp strings(v) when is_map(v), do: v |> Map.values() |> Enum.flat_map(&strings/1)
  defp strings(v) when is_list(v), do: Enum.flat_map(v, &strings/1)
  defp strings(_), do: []
end
