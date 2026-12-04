defmodule Autogenesis.DayMove do
  @moduledoc """
  UX-AUDIT-5 M2 — A MOVED DAY ASKS AGAIN.

  The host moves dinner from Friday to Saturday and tells everyone. Until this
  module, every guest read "…your answer still stands", and everyone who had
  said Going to Friday stayed Going to Saturday. A yes to Friday is not a yes
  to Saturday: the headcount the host plans by became a mix of real answers and
  assumptions, and stayed that way until each guest who could not make the new
  day happened to think of changing their answer.

  THE SHAPE, and why it is two timestamps rather than a rewrite:

    * `builds.day_moved_at` – when the DAY last moved. Stamped by
      `Announce.record_change/2`, which every date write already passes through
      (Settings, Ask Mimi's `set_when`, a DatePoll re-lock), in the same UPDATE
      as the change-notice watermark. One column, one write, whatever the size
      of the guest list.
    * `rsvps.status_at` – when that person last set their status. Stamped by
      `Rsvps.set/4` whenever a status is sent: the guest re-answering (any
      answer, from any door) or a host answering for them.

  A going or maybe whose `status_at` is before `day_moved_at` was SAID BEFORE
  THE MOVE. Nothing is rewritten and nobody is dropped: the answer still counts
  in the headcount, labelled on the host's list, and the mark clears itself the
  moment the person answers again.

  WHAT COUNTS AS A MOVE. The day, not the clock: 7 PM → 7:30 PM on the same
  Friday is a time tweak and asks nobody anything. On a several-day event the
  first day OR the span (a weekend that now runs to Monday is a different
  commitment). On a series, the next meeting's day. A first lock-in of a
  date-to-be-picked event is not a move – nobody was holding a day.

  ROUND-DAY-PLAN: but the day ARRIVING asks too, where it was announced
  rather than voted – a date the host announces, and each round's day on a
  series whose day changes. A yes given before there was a day was a yes to
  "whenever it is", and the notice that names the day asks whether it still
  stands.

  MEASURED AGAINST WHAT THEY WERE TOLD, not against the previous edit – the
  change notice's watermark (`builds.announced`). A host who moves Friday to
  Saturday and back to Friday within the afternoon has moved nothing as far as
  any guest knows, and the mark goes back to what it was (the watermark keeps
  that value beside the old facts). Without this, the round trip would label
  every yes "said before the move" on an event whose day never changed for
  anyone.
  """

  require Logger
  import Ecto.Query, warn: false

  alias Autogenesis.{Occurrence, Repo}
  alias Autogenesis.Sandbox.{Build, Rsvp}

  @coming ~w(going maybe)
  @words_id "announce.change.still_coming"

  @doc "The Words entry the question lives in (host-editable)."
  def words_id, do: @words_id

  # ── the day ────────────────────────────────────────────────────────────────

  @doc """
  The day an event is on, as a comparable key – `{first day, last day | nil}` –
  or nil when it has none (a date still to be picked, an ongoing page, a goal).
  The clock is deliberately not in it.
  """
  def day_key(build, today \\ nil)

  def day_key(%{} = build, today) do
    today = today || Date.utc_today()

    if Map.get(build, :lifecycle) in ["dated", "recurring"] do
      case Occurrence.next(build, today) do
        %Date{} = d -> {d, Occurrence.last_day(build)}
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  def day_key(_, _), do: nil

  @doc """
  The event as the audience was last told it, rebuilt from the watermark's
  snapshot (`Announce.snapshot/1`) – enough of a build for `day_key/2`.
  """
  def as_told(%{} = build, %{} = snap) do
    %{
      lifecycle: Map.get(build, :lifecycle),
      lifecycle_param: snap["param"],
      next_date: snap["next_date"],
      lifecycle_end: snap["ends_on"]
    }
  end

  @doc """
  Did the day move between what the audience was told (`snap`) and the event
  now? The change notice asks its question on exactly this. Pure.
  """
  def moved_from?(%{} = build, %{} = snap, today \\ nil) do
    today = today || Date.utc_today()

    case day_key(as_told(build, snap), today) do
      nil -> false
      told -> day_key(build, today) != told
    end
  end

  # ── the write (called by Announce.record_change/2) ─────────────────────────

  @doc """
  What rides the watermark's UPDATE: `%{day_moved_at: now}` when this edit
  moved the day away from what the audience was told, `%{day_moved_at: t}`
  (the value from before) when it moved it BACK, `%{}` otherwise. `watermark`
  is the `announced` map in force after this change – nil means nobody was
  told anything, so nobody holds a day. Pure apart from the clock.
  """
  def on_change(before, now, watermark, at \\ nil) do
    today = Date.utc_today()

    with %{"snapshot" => %{} = snap} <- watermark do
      told = day_key(as_told(now, snap), today)
      now_key = day_key(now, today)

      cond do
        # ROUND-DAY-PLAN §2: THE DAY ARRIVES on an event where the day was
        # the host's to announce, or this round's to set. Somebody who said
        # yes before there was a day said yes to "whenever it is" – the notice
        # asks them, exactly as a moved day does. A one-off's date poll locking
        # in is different: the voters chose that day, and nobody is asked
        # again. A series' round is not – a regular's "every week" was a yes
        # to the week, not to Wednesday.
        is_nil(told) ->
          if now_key != nil and day_key(before, today) == nil and asks_when_day_arrives?(before, now),
            do: %{day_moved_at: at || now_utc()},
            else: %{}

        now_key == day_key(before, today) ->
          %{}

        now_key != told ->
          %{day_moved_at: at || now_utc()}

        true ->
          %{day_moved_at: restored(watermark)}
      end
    else
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # A date the host announces, or a round's day on a series whose day
  # changes – set by the host, or by the host locking in the guests' vote.
  defp asks_when_day_arrives?(before, now) do
    (Map.get(before, :lifecycle) == "tbd" and Autogenesis.Sandbox.Build.host_announces?(before)) or
      Occurrence.floating?(now)
  end

  @doc """
  The mark as it stood when a watermark is taken, kept in the watermark so a
  day moved and moved back can put it back (`on_change/4`).
  """
  def watermark_extra(%{} = build) do
    case Map.get(build, :day_moved_at) do
      %DateTime{} = t -> %{"day_moved_at" => DateTime.to_iso8601(t)}
      _ -> %{}
    end
  end

  def watermark_extra(_), do: %{}

  defp restored(%{"day_moved_at" => iso}) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, t, _} -> DateTime.truncate(t, :second)
      _ -> nil
    end
  end

  defp restored(_), do: nil

  defp now_utc, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # ── the reads ──────────────────────────────────────────────────────────────

  @doc """
  When the day moved, while that still matters – nil on an event that never
  moved, one called off, or one whose (new) day is behind it.
  """
  def moved_at(build, today \\ nil)

  def moved_at(%{} = build, today) do
    today = today || Date.utc_today()

    with %DateTime{} = at <- Map.get(build, :day_moved_at),
         nil <- Map.get(build, :cancelled_at),
         {first, last} <- day_key(build, today),
         false <- Date.compare(last || first, today) == :lt do
      at
    else
      _ -> nil
    end
  end

  def moved_at(_, _), do: nil

  @doc """
  Is this answer a going or maybe given before `moved_at`? Pure.

  A STANDING YES IS AN ANSWER (walk, Journey 16). Kwame said yes to every
  month; when November's day was set he was asked "Still coming on Sat,
  Nov 7? The day changed after you answered" by email and on the page. A
  yes to every round is a yes to this one whatever its day – the regular
  says no if they can't, like anyone told the day. The platform's own carried
  row (`set_by: "standing"`) is never asked again.
  """
  def before_move?(%{} = row, %DateTime{} = moved_at) do
    Map.get(row, :status) in @coming and (Map.get(row, :item_key) || "") == "" and admitted?(row) and
      Map.get(row, :set_by) != "standing" and
      case Map.get(row, :status_at) do
        %DateTime{} = t -> DateTime.compare(t, moved_at) == :lt
        # Never stamped: older than any move this column can record.
        _ -> true
      end
  end

  def before_move?(_, _), do: false

  defp admitted?(row), do: Map.get(row, :approval) in [nil, "approved"]

  @doc """
  Where the event stands since the move, from rows already in hand – nil when
  the day has not moved or everybody has answered since. Pure.

      %{at: ~U[…], keys: ["12", "tok"], unconfirmed: 4, still: 8, day: "Sat, Oct 12"}

  `still` is the people going who said so since the move.
  """
  def summary(build, rows, today \\ nil) when is_list(rows) do
    with %DateTime{} = at <- moved_at(build, today) do
      rows = Enum.filter(rows, &((Map.get(&1, :item_key) || "") == ""))

      case Enum.filter(rows, &before_move?(&1, at)) do
        [] ->
          nil

        before ->
          %{
            at: at,
            keys: Enum.map(before, &Map.get(&1, :member_key)),
            unconfirmed: length(before),
            still: Enum.count(rows, &(Map.get(&1, :status) == "going" and admitted?(&1) and not before_move?(&1, at))),
            day: day_words(build, today)
          }
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  The member keys of the `unconfirmed` audience – going or maybe, admitted,
  answered before the day moved. ONE query for the whole event, never one per
  member.
  """
  def unconfirmed_keys(build_id) when is_integer(build_id) do
    from(r in Rsvp,
      join: b in Build,
      on: b.id == r.build_id,
      where:
        r.build_id == ^build_id and r.item_key == "" and r.status in ^@coming and
          (is_nil(r.approval) or r.approval == "approved") and not is_nil(b.day_moved_at) and
          (is_nil(r.set_by) or r.set_by != "standing") and
          is_nil(b.cancelled_at) and (is_nil(r.status_at) or r.status_at < b.day_moved_at),
      select: r.member_key
    )
    |> Repo.all()
  end

  def unconfirmed_keys(_), do: []

  @doc "How many regulars' carried yeses stand on the current round (one count query)."
  def standing_count(build_id) when is_integer(build_id) do
    from(r in Rsvp,
      where: r.build_id == ^build_id and r.item_key == "" and r.status == "going" and r.set_by == "standing",
      select: count(r.id)
    )
    |> Repo.one()
  end

  def standing_count(_), do: 0

  @doc "How many answers are unconfirmed right now (one count query)."
  def unconfirmed_count(build_id) when is_integer(build_id), do: length(unconfirmed_keys(build_id))
  def unconfirmed_count(_), do: 0

  # ── the words ──────────────────────────────────────────────────────────────

  @doc """
  "Sat, Oct 12" – or the new range on a several-day event ("Fri, Oct 3 –
  Sun, Oct 5"). nil with no day.
  """
  def day_words(build, today \\ nil) do
    Occurrence.range_words(build, today) ||
      case Occurrence.next(build, today) do
        %Date{} = d -> Autogenesis.Announce.long_date(d)
        _ -> nil
      end
  rescue
    _ -> nil
  end

  @doc """
  "Still coming on Sat, Oct 12?" – in the host's words (`#{@words_id}`), the
  new day as the slot. The change notice ends with it, and the RSVP card asks
  it of anyone whose yes came before the move. nil with no day to name.
  """
  def question(build) do
    case day_words(build) do
      nil -> nil
      day -> Autogenesis.Words.text(build, @words_id, %{"date" => day})
    end
  rescue
    _ -> nil
  end

  # ── telemetry ──────────────────────────────────────────────────────────────

  @doc """
  An answer given by somebody whose yes predated the move – the re-confirmation
  the notice asks for. By answer, by door, and whether a host gave it for them.
  `current` is the row as it was BEFORE this write.
  """
  def track_reconfirm(build, current, status, by_host?, door) do
    with %DateTime{} = at <- moved_at(build),
         true <- before_move?(current || %{}, at) do
      Autogenesis.Funnel.track("day_move_reconfirmed", %{
        build_id: Map.get(build, :id),
        props: %{
          "answer" => to_string(status),
          "was" => to_string(Map.get(current, :status)),
          "by_host" => by_host? == true,
          "door" => to_string(door || if(by_host?, do: "host", else: "page"))
        }
      })
    end

    :ok
  rescue
    _ -> :ok
  end
end
