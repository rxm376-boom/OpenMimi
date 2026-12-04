defmodule Autogenesis.ShapeChange do
  @moduledoc """
  TIME-SHAPE-PLAN §3 — changing an event's time shape after it exists.

  The time shape (`builds.lifecycle`) is the creation contract's answer, and
  until this module it could only be given once: the app hid the shape chips
  on anything but a brand-new event, and the server took any shape from the
  owner at any time. Neither was the product. Groups change what they are
  doing in a small number of natural ways, and each has ONE honest meaning:

    * a ONE-DAY event that becomes a REGULAR THING is the same event, the
      same people and one memory that grows — the day becomes round 1 (closed
      now if it already happened, the first meeting if it has not);
    * a series that is EXTENDED or ENDED is `set_when`'s `ends_on`, not a
      shape change at all;
    * a day handed to THE GROUP TO PICK is `set_group_picks`.

  Everything else — a finished event going back to "not sure when" — is a
  different occasion, and the honest move is a copy ("Run it again") carrying
  the new shape, so the memory of the first one stays what it was.
  `classify/2` says which.

  A FRESH event (nobody told, nobody but the host has answered, no round
  closed) can still take any shape: the create contract is effectively still
  open, which is what the old client-only `allowShapeChange` meant to say.

  Every write goes through the platform's own writers (`Sandbox.set_lifecycle`,
  `set_next_date`, `set_when`, `Epochs.rollover`), so the watermark, the rail,
  the sweeper and the calendar file follow without being told.
  """

  alias Autogenesis.{Cadence, Epochs, Occurrence, Sandbox, ShareCopy}

  # THE SHAPES THAT EXIST, and nothing else. `goal` left with the `drive`
  # archetype (UX-AUDIT-9, Sep 20 2026) and `ongoing` left with `log`
  # (AFTER-PLAN, Sep 17 2026) — and `ongoing` had been sitting here since,
  # with no `check_param/4` clause of its own, so a fresh event asked to
  # become one classified `:fresh` and then raised on a missing clause. A
  # shape that is not in this list is refused in words by `check/3`'s catch-
  # all, which is what naming a shape the platform does not have should do.
  @shapes ~w(dated recurring tbd)

  @doc "The shapes a change may name."
  def shapes, do: @shapes

  @doc """
  Is this event still effectively being created? Nobody has been told
  anything, nobody but the host has answered, and no round has closed.
  """
  def fresh?(%{id: id} = build) when is_integer(id) do
    announced = Map.get(build, :announced)
    owner = to_string(Map.get(build, :owner_id))

    others_answered? =
      id
      |> Autogenesis.Rsvps.list()
      |> Enum.any?(&(to_string(&1.member_key) != owner))

    (announced in [nil, %{}]) and not others_answered? and Epochs.total(id) == 0
  rescue
    _ -> false
  end

  def fresh?(_), do: false

  @doc """
  How a move from the event's current shape to `to` happens:

    * `:same`     — nothing to change
    * `:in_place` — the natural move for this platform (one day → repeats)
    * `:fresh`    — any move, because the event is still fresh
    * `:group`    — to or from "the group picks", which `set_group_picks` owns
    * `:clone`    — a different occasion: offer "Run it again" with this shape
  """
  def classify(build, to, today \\ nil)

  def classify(build, to, today) when to in @shapes do
    from = Map.get(build, :lifecycle)
    today = today || Autogenesis.FactChange.owner_today(build)

    cond do
      from == to -> :same
      # "Let's do it again, not sure when" is a new occasion once this one is over.
      to == "tbd" and over?(build, today) -> :clone
      to == "tbd" and from in ["dated", "recurring"] -> :group
      from == "tbd" and to in ["dated", "recurring"] -> :group
      from == "dated" and to == "recurring" -> :in_place
      fresh?(build) -> :fresh
      true -> :clone
    end
  end

  def classify(_build, _to, _today), do: :clone

  @doc "Has this event already had its day (a past one-day event, a finished series)?"
  def over?(build, today) do
    case {Map.get(build, :lifecycle), day(build)} do
      # MULTIDAY-PLAN §2: over once its LAST day has passed – a trip on its
      # second day has not had its day yet.
      {"dated", %Date{}} -> Occurrence.over?(build, today)
      {"recurring", _} -> Occurrence.ended?(build, today)
      _ -> false
    end
  end

  @doc """
  Validate a shape change against the event as it is. `shape` is
  `%{"to" => shape, "cadence" => c, "ends_on" => iso, "date" => iso,
  "deadline" => iso}` with only the keys the target shape takes. Returns
  `{:ok, normalized}` or `{:error, message}` (product copy) or
  `{:clone, to}` when the honest move is a copy.
  """
  def check(build, %{"to" => to} = shape, today) when to in @shapes do
    case classify(build, to, today) do
      :same ->
        {:error, "It's already #{shape_word(to)}."}

      :clone ->
        {:clone, to}

      :group when to == "tbd" ->
        {:ok, %{"to" => "tbd"}}

      kind when kind in [:in_place, :fresh, :group] ->
        check_param(build, to, shape, today)
    end
  end

  def check(_build, _shape, _today), do: {:error, "That isn't a kind of event Mimi knows."}

  defp check_param(build, "recurring", shape, today) do
    cadence = shape["cadence"] || default_cadence(build)
    ends_on = shape["ends_on"]

    cond do
      # MULTIDAY-PLAN: repeating an event that runs several days (a yearly
      # festival weekend) is not in this pass, and folding the span into a
      # series would quietly turn its last day into the series' end.
      Occurrence.multi_day?(build) ->
        {:error, "An event that runs several days can't repeat yet – make it one day first."}

      not (is_binary(cadence) and Cadence.valid?(cadence)) ->
        {:error, "Pick how often it repeats."}

      is_binary(ends_on) and ends_on != "" and not future_or_today?(ends_on, today) ->
        {:error, "Pick a last day that hasn't passed."}

      true ->
        {:ok, Map.merge(%{"to" => "recurring", "cadence" => cadence}, Map.take(shape, ["ends_on"]))}
    end
  end

  # MULTIDAY-PLAN §1: becoming a dated event may name its LAST day too
  # ("make it a weekend, the 3rd to the 5th"), checked by the one rule every
  # door asks (`FactChange.last_day_refusal/3`). A last day on or before the
  # first is one day.
  defp check_param(build, "dated", shape, today) do
    case iso(shape["date"]) do
      nil ->
        {:error, "Pick the day."}

      d ->
        last = iso(shape["ends_on"])

        cond do
          is_nil(last) or Date.compare(Date.from_iso8601!(last), Date.from_iso8601!(d)) != :gt ->
            {:ok, %{"to" => "dated", "date" => d}}

          msg = Autogenesis.FactChange.last_day_refusal(build, %{"date" => d, "ends_on" => last}, today) ->
            {:error, msg}

          true ->
            {:ok, %{"to" => "dated", "date" => d, "ends_on" => last}}
        end
    end
  end

  # A FRESH event handing its day to the group: no parameter, the vote is the
  # answer (the dated/recurring case arrives as :group above).
  defp check_param(_build, "tbd", _shape, _today), do: {:ok, %{"to" => "tbd"}}

  @doc """
  The cadence a one-day event most naturally repeats on: the same weekday,
  weekly. The host picks another from `cadences_for/1`.
  """
  def default_cadence(build) do
    case day(build) do
      %Date{} = d -> "weekly:" <> dow(d)
      _ -> nil
    end
  end

  @doc """
  The cadences that keep an event's own day as one of its meetings, in the
  order a host would reach for them. The client's picker and the assistant's
  proposal both read this, so neither invents a schedule the day is not on.
  """
  def cadences_for(build) do
    case day(build) do
      %Date{} = d ->
        monthly = if d.day > 28, do: "monthly:last", else: "monthly:#{d.day}"
        mmdd = String.pad_leading("#{d.month}", 2, "0") <> "-" <> String.pad_leading("#{d.day}", 2, "0")

        ["weekly:" <> dow(d), "biweekly:#{dow(d)}:#{Date.to_iso8601(d)}", monthly, "yearly:" <> mmdd]
        |> Enum.map(&%{"cadence" => &1, "label" => Cadence.describe(&1), "phrase" => ShareCopy.cadence_phrase(&1)})

      _ ->
        []
    end
  end

  @doc """
  Apply a checked shape change. Returns `{:ok, updated_build, info}` where
  `info` carries `"round_closed"` (the ISO day that became round 1, or nil)
  and `"page"` (the rebuild instruction for the page, or nil), or
  `{:error, message}`.

  The page is NOT rebuilt here: the caller knows the door, and the door
  decides whether the rebuild lands live (Settings, Ask Mimi) or in the open
  draft (edit mode). See TIME-SHAPE-PLAN §1.
  """
  def apply(build, %{"to" => "recurring", "cadence" => cadence} = shape, today) do
    was = day(build)
    happened? = match?(%Date{}, was) and Date.compare(was, today) == :lt

    with {:ok, _} <- Sandbox.set_lifecycle(build.id, "recurring", cadence) do
      cond do
        # The day is still ahead and the cadence would not land on it: the
        # host's own day stays the first meeting.
        match?(%Date{}, was) and not happened? and Cadence.next_occurrence(cadence, today) != was ->
          Sandbox.set_next_date(build.id, Date.to_iso8601(was))

        true ->
          :ok
      end

      if is_binary(shape["ends_on"]) and shape["ends_on"] != "",
        do: Sandbox.set_when(build.id, %{"ends_on" => shape["ends_on"]})

      closed =
        if happened? do
          close_first_round(build.id, Date.to_iso8601(was), today)
        end

      updated = Sandbox.get_build!(build.id)
      {:ok, updated, %{"round_closed" => closed, "page" => page_instruction(build, updated)}}
    end
  end

  # THE GROUP PICKS THE DAY (or the night, for a series). The page's vote
  # follows through `GroupPicks.sync/3`, which the caller runs.
  def apply(build, %{"to" => "tbd"}, _today) do
    target = if Map.get(build, :lifecycle) == "recurring", do: "recurring", else: nil
    finish(build, Sandbox.set_lifecycle(build.id, "tbd", target))
  end

  # The last day is always written (nil = one day): the column under the old
  # shape meant something else – a series' end – and must not become the
  # dated event's last day by being left alone.
  def apply(build, %{"to" => "dated", "date" => date} = shape, _today) do
    finish(build, Sandbox.set_lifecycle(build.id, "dated", date, last_day: shape["ends_on"]))
  end

  def apply(_build, _shape, _today), do: {:error, "That change isn't possible for this event."}

  defp finish(build, {:ok, _}) do
    settle_page(build.id, Sandbox.get_build!(build.id))
    updated = Sandbox.get_build!(build.id)
    {:ok, updated, %{"round_closed" => nil, "page" => page_instruction(build, updated)}}
  end

  defp finish(_build, _), do: {:error, "Couldn't change it – try again."}

  @doc """
  THE PAGE FOLLOWS A NEW SHAPE WITHOUT A REWRITE (owner, Oct 2 2026; walk
  Journeys 12 and 16). `ast` after the shape becomes `lifecycle`, or `:same`.

  A series needs nothing written on its page: its answers, check-ins and the
  sign-ups guests add reset by platform rule (`Epochs.platform_rounds/2`),
  and its dates already bind the event. A single day loses any `epochs`
  block, so a page that stopped repeating is not rolled over by the sweeper.
  """
  def page_for(%{} = ast, "dated") do
    stripped =
      ast
      |> Map.delete("epochs")
      |> then(fn a ->
        case Map.get(a, "audiences") do
          %{} = forks -> Map.put(a, "audiences", Map.new(forks, fn {k, t} -> {k, if(is_map(t), do: Map.delete(t, "epochs"), else: t)} end))
          _ -> a
        end
      end)

    if stripped == ast, do: :same, else: stripped
  end

  def page_for(_ast, _lifecycle), do: :same

  # The live half of `page_for/2`: written straight to the event (the block it
  # removes draws nothing, so there is nothing to smoke-check).
  defp settle_page(build_id, updated) do
    with {:ok, %{} = ast} <- Jason.decode(updated.raw_code || ""),
         %{} = next <- page_for(ast, updated.lifecycle) do
      Sandbox.update_build(Sandbox.get_build!(build_id), %{raw_code: Jason.encode!(next)})
    end

    :ok
  rescue
    _ -> :ok
  end

  # THE DAY BECOMES ROUND 1. Closed now rather than when the rebuilt page
  # lands: the round is a platform fact (the RSVPs, the index the memory reads
  # its rounds from, the photo windows) and none of it waits on a model. The
  # page's own per-round state is declared by the rebuild and starts rolling
  # from round 2.
  #
  # The sweeper walks the last week of cadence days and would roll a day this
  # already closed over again, so those days are stamped as done.
  defp close_first_round(build_id, iso_day, today) do
    case Epochs.rollover(build_id, "internal", date: iso_day, undeclared: :platform) do
      {:ok, _} ->
        stamp_passed_days(build_id, today)
        iso_day

      _ ->
        nil
    end
  end

  defp stamp_passed_days(build_id, today) do
    build = Sandbox.get_build!(build_id)
    since = build.inserted_at && DateTime.to_date(build.inserted_at)

    stamps =
      build
      |> Occurrence.past_occurrences(today, since, 7)
      |> Enum.map(&"rollover:#{&1}")

    if stamps != [] do
      stored =
        case Sandbox.Store.get_raw(build_id, "lifecycle_fired", nil) do
          %{"keys" => list} when is_list(list) -> list
          _ -> []
        end

      Sandbox.Store.put_quiet(build_id, "lifecycle_fired", %{"keys" => Enum.uniq(stored ++ stamps)})
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  The instruction a model rebuild of the page would run on after a shape
  change – now always nil (owner, Oct 2 2026; walk Journey 12). Choosing
  Monthly in a settings row started a whole-page rewrite: two minutes with
  Save held, about $0.77, the page looking the same afterwards, and the jobs
  declared per-round so the next round wiped them. What the rewrite was for
  is the platform's to do (`page_for/2`, `Epochs.platform_rounds/2`). Kept,
  and the doors that run it kept, so a shape whose page genuinely needs a
  model has one place to say so.
  """
  def page_instruction(_before, _updated), do: nil

  @doc false
  # The words the rebuild used to run on, for the record.
  def model_page_instruction(before, updated) do
    from = Map.get(before, :lifecycle)
    to = Map.get(updated, :lifecycle)

    cond do
      # A vote for the day is the page's own block and follows the fact
      # (GroupPicks); a lock-in never rebuilt the page and neither does this.
      from == to or "tbd" in [from, to] ->
        nil

      to == "recurring" ->
        phrase = ShareCopy.cadence_phrase(updated.lifecycle_param) || "on a schedule"

        "PLATFORM SHAPE CHANGE: this event used to happen once and now repeats #{phrase}. " <>
          "Keep the page's look, content and everything people added. Make it read as a series: " <>
          "dates and countdowns bind $context.event (never a typed date), and declare an \"epochs\" " <>
          "block naming the state keys and collections that belong to ONE round (this round's answers, " <>
          "claims, votes, the plan for the night) so the platform can archive and reset them each round. " <>
          "Durable things (the roster, photos, running totals) stay undeclared."

      to == "dated" ->
        "PLATFORM SHAPE CHANGE: this event now happens once, on the day in $context.event.date. " <>
          "Keep the page's look and content. Remove any \"epochs\" block and anything that only makes sense " <>
          "for a repeating series; dates and countdowns bind $context.event."

      true ->
        nil
    end
  end

  @doc "The confirm words for a shape change, in the platform's one voice."
  def confirm(build, %{"to" => "recurring", "cadence" => cadence}, today) do
    phrase = ShareCopy.cadence_phrase(cadence) || "on a schedule"

    body =
      case day(build) do
        %Date{} = d ->
          if Date.compare(d, today) == :lt,
            do:
              "#{ShareCopy.day_phrase(d)} becomes the first round – everyone stays on, and its photos stay with it. Each round starts with fresh answers and sign-ups – your page stays as it is.",
            else:
              "#{ShareCopy.day_phrase(d)} is the first one – everyone stays on. Each round starts with fresh answers and sign-ups – your page stays as it is."

        _ ->
          "Everyone stays on. Each round starts with fresh answers and sign-ups – your page stays as it is."
      end

    %{"title" => "Make it repeat #{phrase}?", "body" => body, "ok" => "Make it repeat"}
  end

  def confirm(_build, %{"to" => "dated", "date" => d, "ends_on" => e}, _today) when is_binary(e) do
    %{
      "title" => "Make it run #{ShareCopy.day_phrase(d)} – #{ShareCopy.day_phrase(e)}?",
      "body" => "Everyone stays on. The event is rebuilt around the new shape.",
      "ok" => "Change it"
    }
  end

  def confirm(_build, %{"to" => to}, _today) do
    %{
      "title" => "Make it #{shape_word(to)}?",
      "body" => "Everyone stays on. The event is rebuilt around the new shape.",
      "ok" => "Change it"
    }
  end

  @doc "The shape in product words."
  def shape_word("dated"), do: "one day"
  def shape_word("recurring"), do: "a regular thing"
  def shape_word("tbd"), do: "date to be picked"
  def shape_word(_), do: "this kind of event"

  defp day(%{lifecycle: "dated", lifecycle_param: p}) when is_binary(p), do: Occurrence.date_of(p)
  defp day(_), do: nil

  defp dow(%Date{} = d), do: Enum.at(Cadence.dows(), Date.day_of_week(d) - 1)

  defp iso(v) when is_binary(v) do
    case Date.from_iso8601(String.slice(v, 0, 10)) do
      {:ok, d} -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  defp iso(_), do: nil

  defp future_or_today?(v, today) do
    case iso(v) do
      nil -> false
      s -> Date.compare(Date.from_iso8601!(s), today) != :lt
    end
  end
end
