defmodule Autogenesis.RoundOff do
  @moduledoc """
  ROUND-DAY-PLAN §1 — ONE ROUND OF A SERIES IS OFF, WHICHEVER DOOR ASKED.

  Calling off the whole event existed; calling off one Thursday did not. A
  host who could not do karaoke this week could only move "the next one" two
  weeks out – which told nobody there was no karaoke this week – and a night
  rained out on the day had nothing to tap at all, so the nightly rollover
  closed it as an ordinary round and the record said "12 came" for a night
  that never happened.

  TWO DOORS, ONE WRITE (`call_off/5`): the "Call off this one" button in Event
  details, and Ask Mimi's card on the desk ("no karaoke Thursday"). Both show
  the host the words guests will get before the tap (`preview/3`), and the tap
  sends exactly those. Mimi never offers this unasked – no watcher raises it,
  no digest mentions it – and nothing does it automatically, whatever "let
  Mimi act" says: whether a night happens is the host's call.

  WHICH ROUNDS (`target/3`):

    * the next one, or any later day the series has (a fixed cadence's day; a
      floating series' open round) – guests are told, the day leaves the
      projection (`skipped_dates`), and if it was the CURRENT round it closes
      as called off (`Epochs.close_off/4`), so the answers clear for the next;
    * the most recent round that already closed, up to 7 days back – the
      host who forgot. Nobody is sent anything; the record is corrected
      (`Epochs.mark_off/3`), which is the fix for "12 came".
  """

  require Logger

  alias Autogenesis.{Announce, Cadence, Epochs, Occurrence, Repo}
  alias Autogenesis.Sandbox.Build

  @retro_days 7

  @doc "How far back a closed round may still be called off."
  def retro_days, do: @retro_days

  @doc """
  Which round a call-off is about: `{:ahead, day, current?}` for one still to
  come (`current?` – it is the round the event is on now), `{:after, day}` for
  the latest closed round, or `{:error, words}`. `date` nil means the next
  round. Pure apart from reading the rounds index for `:after`.
  """
  def target(build, date \\ nil, today \\ nil)

  def target(%{} = build, date, today) do
    today = today || Occurrence.event_today(build)

    cond do
      Map.get(build, :lifecycle) != "recurring" ->
        {:error, "Only a repeating event has one of them to call off – to call the whole thing off, use Call it off."}

      Announce.cancelled?(build) ->
        {:error, "The whole event is called off already."}

      true ->
        current = current_round(build, today)

        case parse(date) do
          nil when is_nil(date) or date == "" ->
            if current, do: {:ahead, current, true}, else: {:error, "There isn't a next one to call off."}

          nil ->
            {:error, "That isn't a date."}

          %Date{} = d ->
            cond do
              Occurrence.off?(build, d) ->
                {:error, "That one is already off."}

              Date.compare(d, today) != :lt ->
                cond do
                  current && d == current -> {:ahead, d, true}
                  Occurrence.floating?(build) and in_open_round?(build, d, today) -> {:ahead, current || d, true}
                  scheduled?(build, d) -> {:ahead, d, false}
                  true -> {:error, "#{Announce.long_date(d)} isn't one of its days."}
                end

              Date.diff(today, d) > @retro_days ->
                {:error, "That was more than a week ago – the record stays as it is."}

              Epochs.last_closed_date(build.id) == Date.to_iso8601(d) ->
                {:after, d}

              true ->
                {:error, "Only the last one can be called off after the day."}
            end
        end
    end
  end

  def target(_, _, _), do: {:error, "Nothing to call off."}

  # The round the event is on now: its next day, or – on a floating series
  # whose day is not set – the first day of the open round, which is the day
  # the record keeps for "no karaoke this week".
  defp current_round(build, today) do
    case Occurrence.next(build, today) do
      %Date{} = d ->
        d

      nil ->
        case Occurrence.tba_window(build, today) do
          {first, _} -> first
          _ -> nil
        end
    end
  end

  defp in_open_round?(build, d, today) do
    case Occurrence.tba_window(build, today) do
      {first, last} -> Date.compare(d, first) != :lt and Date.compare(d, last) != :gt
      _ -> false
    end
  end

  # A later day this series actually has: a fixed cadence's own day within
  # the year, inside the declared end.
  defp scheduled?(build, d) do
    param = Map.get(build, :lifecycle_param)

    not Cadence.floating?(param) and Cadence.next_occurrence(param, d) == d and Date.diff(d, Date.utc_today()) <= 366 and
      case Occurrence.ends_on(build) do
        %Date{} = last -> Date.compare(d, last) != :gt
        nil -> true
      end
  end

  defp parse(%Date{} = d), do: d
  defp parse(v) when is_binary(v), do: Occurrence.date_of(String.trim(v))
  defp parse(_), do: nil

  @doc """
  What the host sees before the tap: `%{"day", "when", "text", "confirm"}` –
  the words guests will get, or, for a round already past, that nobody is
  told. `{:error, words}` when there is nothing to call off.
  """
  def preview(build, date \\ nil, note \\ nil) do
    case target(build, date) do
      {:ahead, d, _current?} ->
        text = Announce.round_off_draft(build, d, note)

        {:ok,
         %{
           "day" => Date.to_iso8601(d),
           "when" => "ahead",
           "text" => text,
           "confirm" => %{
             "title" => "Call off #{Announce.long_date(d)}?",
             "body" => "Everyone on it is told: “#{text}”",
             "ok" => "Call it off",
             "lines" => [%{"key" => "round", "label" => Announce.long_date(d), "from" => "On", "to" => "Off"}]
           }
         }}

      {:after, d} ->
        {:ok,
         %{
           "day" => Date.to_iso8601(d),
           "when" => "after",
           "text" => nil,
           "confirm" => %{
             "title" => "Mark #{Announce.long_date(d)} as called off?",
             "body" => "Nobody is sent anything – it was already. The record shows it didn't happen, and it doesn't count as a round.",
             "ok" => "Mark it off",
             "lines" => [%{"key" => "round", "label" => Announce.long_date(d), "from" => "Happened", "to" => "Called off"}]
           }
         }}

      {:error, _} = e ->
        e
    end
  end

  @doc """
  CALL IT OFF. `text` is the words the host saw and kept (their edit wins;
  nil takes the draft); `note` is their reason, kept on the record. `door` is
  "details" | "ask_mimi" for the funnel. Returns `{:ok, info}` or
  `{:error, words}`.
  """
  def call_off(%Build{} = build, date, note, user_id, opts \\ []) do
    door = Keyword.get(opts, :door, "details")
    note = clean_note(note)

    case target(build, date) do
      {:ahead, d, current?} ->
        iso = Date.to_iso8601(d)

        with {:ok, updated} <- skip(build, iso) do
          if current?, do: Epochs.close_off(build.id, iso, "called_off", note)

          text =
            case Keyword.get(opts, :text) do
              t when is_binary(t) and t != "" -> String.slice(String.trim(t), 0, 600)
              _ -> Announce.round_off_draft(updated, d, note)
            end

          told = Announce.send_round_off(updated, d, text)
          broadcast(updated)
          track(updated, user_id, door, "ahead", current?)
          # WALK (Sep 23 2026): how many it went to, so the host is never told
          # "everyone on it has been told" of an event nobody is on yet.
          {:ok, %{"day" => iso, "when" => "ahead", "told" => match?({:ok, _}, told), "reached" => Announce.audience_size(updated)}}
        end

      {:after, d} ->
        iso = Date.to_iso8601(d)

        with :ok <- Epochs.mark_off(build.id, iso, note),
             {:ok, updated} <- skip(build, iso) do
          broadcast(updated)
          track(updated, user_id, door, "after", false)
          {:ok, %{"day" => iso, "when" => "after", "told" => false}}
        else
          {:error, :no_round} -> {:error, "That one isn't on the record to call off."}
          {:error, _} = e -> e
        end

      {:error, _} = e ->
        e
    end
  rescue
    e ->
      Logger.warning("RoundOff.call_off failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "Couldn't call it off – try again."}
  end

  # The day leaves the projection; a host's moved day that WAS this one goes
  # with it. The calendar entry is wrong from here, so its SEQUENCE rises.
  defp skip(build, iso) do
    days = Enum.uniq([iso | List.wrap(Map.get(build, :skipped_dates))])
    next_date = if Map.get(build, :next_date) == iso, do: nil, else: Map.get(build, :next_date)

    with {:ok, updated} <-
           build
           |> Build.lifecycle_changeset(%{
             lifecycle: build.lifecycle,
             lifecycle_param: build.lifecycle_param,
             skipped_dates: days,
             next_date: next_date
           })
           |> Repo.update(),
         {:ok, updated} <-
           updated
           |> Build.announce_changeset(%{revision: (Map.get(updated, :revision) || 0) + 1})
           |> Repo.update() do
      {:ok, updated}
    else
      {:error, _} -> {:error, "Couldn't call it off – try again."}
    end
  end

  defp clean_note(note) when is_binary(note) do
    case note |> String.trim() |> String.slice(0, 300) do
      "" -> nil
      n -> n
    end
  end

  defp clean_note(_), do: nil

  defp broadcast(updated) do
    AutogenesisWeb.BuildChannel.Components.broadcast_build(updated.id, {:lifecycle_changed, updated})
  rescue
    _ -> :ok
  end

  defp track(build, user_id, door, when_, current?) do
    Autogenesis.Funnel.track("round_called_off", %{
      user_id: user_id,
      build_id: build.id,
      props: %{
        "door" => door,
        "when" => when_,
        "current" => current?,
        "floating" => Occurrence.floating?(build)
      }
    })
  rescue
    _ -> :ok
  end

  @doc """
  ROUND-DAY-PLAN §5: a round's day was set – by the host (`"host"`) or by the
  host locking in the guests' vote (`"vote"`) – and how many days into its
  round, which says whether hosts set the day early or scramble on the day.
  Only on a floating series; a moved day on a fixed one is `fact_change_applied`.
  """
  def track_day_set(build, %Date{} = day, by, user_id) do
    if Occurrence.floating?(build) do
      {first, _} = Cadence.window(build.lifecycle_param, day)

      Autogenesis.Funnel.track("round_day_set", %{
        user_id: user_id,
        build_id: build.id,
        props: %{
          "by" => by,
          "cadence" => build.lifecycle_param,
          "into_round" => Date.diff(Occurrence.event_today(build), first),
          "ahead" => Date.diff(day, Occurrence.event_today(build))
        }
      })
    end

    :ok
  rescue
    _ -> :ok
  end
end
