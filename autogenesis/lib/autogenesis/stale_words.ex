defmodule Autogenesis.StaleWords do
  @moduledoc """
  THE EVENT'S OWN WORDS, AFTER A FACT MOVED (walk, Sep 23 2026).

  Taco Night moved from Saturday October 10 to Wednesday September 23, and its
  pitch still read "Taco night at my place, Saturday October 10 at 7pm" – right
  above the platform's own "Wednesday, Sep 23 · 7 PM". Guests saw two dates on
  one event. The platform owns the date, the time and the place; the host's
  words about them were written once, from the sentence the event was made
  from, and nothing ever looked at them again.

  WHAT THIS DOES. When a date, start time or place changes, the facts the
  words were written for are remembered (`remember/2`, called from the one
  place a material change is recorded, `Announce.record_change/2`). The
  event's words – the page's copy, which the copy pass keeps as string values
  in its state – are read for mentions of those old facts, and each mention is
  rewritten in the same shape: "Saturday October 10" → "Wednesday September
  23", "Oct 10th" → "Sep 23rd", "7pm" → "8pm", "my place" → "Rosa's".

  NOTHING CHANGES UNTIL THE HOST TAPS. The offer rides the reply to the save
  that moved the fact (the host sees each line before and after) and waits on
  the desk if they close it. `apply/2` recomputes the rewrite from the words
  as they stand – never from text the client sends – and writes it through
  the page's state, like any other edit of the page's words. `dismiss/1` is
  "leave them": a decision, so the desk stops asking.

  Deterministic on purpose: no model reads or writes these words, so the
  host's approval is of the exact sentence guests will read, and the check
  costs one Store read. A mention the patterns do not recognise ("this
  Saturday", "next week") is left alone – the host can still say it to Mimi
  or edit the words, which is the other door.
  """

  alias Autogenesis.{Occurrence, Sandbox}

  @key "words_from"

  @months ~w(january february march april may june july august september october november december)
  @days ~w(monday tuesday wednesday thursday friday saturday sunday)

  # ── remembering what the words were written for ────────────────────────────

  @doc """
  Remember the facts the words were written for – once, at the first change
  since the host last decided. A second move keeps the first: the words still
  say what they said before either.
  """
  def remember(%{} = before, %{} = now) do
    id = Map.get(now, :id)
    was = facts(before)

    if was != facts(now) do
      # Per fact, the FIRST value the words could have been written for. An
      # event is dated a moment after it is made, so the first "before" is
      # blank – keeping that whole would lose the date the words name.
      held = Sandbox.Store.get_raw(id, @key, nil) || %{}
      merged = Map.merge(was, held, fn _k, first, kept -> kept || first end)
      if merged != held, do: Sandbox.Store.put_quiet(id, @key, merged)
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "The date, start time and place, as the words would name them."
  def facts(build) do
    loc =
      case Map.get(build, :location) do
        %{} = m -> m
        _ -> %{}
      end

    %{
      "date" =>
        case Occurrence.next(build) do
          %Date{} = d -> Date.to_iso8601(d)
          _ -> nil
        end,
      "start_time" => blank(Map.get(build, :start_time)),
      "venue" => blank(loc["name"] || loc[:name]),
      "weekday" => weekday(build)
    }
  rescue
    _ -> %{"date" => nil, "start_time" => nil, "venue" => nil, "weekday" => nil}
  end

  # A series' own day ("tue"), when its cadence has one. WALK-LOG journey 6:
  # Pickup Basketball moved to Tuesdays and its page kept "Every Thursday" –
  # the date patterns never see a weekday that stands alone.
  defp weekday(build) do
    with "recurring" <- Map.get(build, :lifecycle),
         c when is_binary(c) <- Map.get(build, :lifecycle_param),
         [kind, dow | _] when kind in ["weekly", "biweekly"] <- String.split(c, ":"),
         true <- dow in Autogenesis.Cadence.dows() do
      dow
    else
      _ -> nil
    end
  end

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  defp blank(_), do: nil

  # ── the offer ──────────────────────────────────────────────────────────────

  @doc """
  The lines that still name an old fact, each with its rewrite:
  `[%{"key" => state key, "was" => text, "now" => text}]`, or nil when there
  is nothing to offer.
  """
  def offer(%{} = build) do
    with %{} = was <- Sandbox.Store.get_raw(Map.get(build, :id), @key, nil),
         lines when lines != [] <- lines(words(build), was, facts(build)) do
      lines
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def offer(_), do: nil

  @doc "Pure: the offer's lines from the words and the facts either side."
  def lines(words, was, now) when is_map(words) do
    words
    |> Enum.filter(fn {k, v} -> is_binary(k) and is_binary(v) end)
    |> Enum.sort_by(fn {k, _} -> k end)
    |> Enum.flat_map(fn {k, v} ->
      case rewrite(v, was, now) do
        ^v -> []
        new -> [%{"key" => k, "was" => v, "now" => new}]
      end
    end)
  end

  @doc "Pure: one text with every mention of an old fact rewritten."
  def rewrite(text, was, now) when is_binary(text) do
    text
    |> rewrite_date(date(was["date"]), date(now["date"]))
    |> rewrite_time(clock(was["start_time"]), clock(now["start_time"]))
    |> rewrite_venue(was["venue"], now["venue"])
    |> rewrite_weekday(was["weekday"], now["weekday"])
  end

  defp date(iso) when is_binary(iso) do
    case Date.from_iso8601(String.slice(iso, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp clock(hhmm) when is_binary(hhmm) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, hhmm) do
      [_, h, m] -> {String.to_integer(h), String.to_integer(m)}
      _ -> nil
    end
  end

  defp clock(_), do: nil

  # ── the date ───────────────────────────────────────────────────────────────

  @wd "(?<wd>mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:r(?:s(?:day)?)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)"
  @mon "(?<mon>jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"

  # "Saturday, October 10th, 2026" / "Sat Oct 10"
  @month_first Regex.compile!(
                 "\\b(?:" <> @wd <> "(?<wdsep>\\.?,?\\s+))?" <> @mon <>
                   "(?<mondot>\\.?)(?<gap>\\s+)(?<day>\\d{1,2})(?<ord>st|nd|rd|th)?(?<yr>,?\\s+\\d{4})?\\b",
                 "i"
               )
  # "Saturday 10 October" / "the 10th of October"
  @day_first Regex.compile!(
               "\\b(?:" <> @wd <> "(?<wdsep>\\.?,?\\s+)(?<the>the\\s+)?)?(?<day>\\d{1,2})(?<ord>st|nd|rd|th)?(?<of>\\s+of)?(?<gap>\\s+)" <>
                 @mon <> "(?<mondot>\\.?)(?<yr>,?\\s+\\d{4})?\\b",
               "i"
             )

  defp rewrite_date(text, %Date{} = old, %Date{} = new) when old != new do
    text
    |> replace_dates(@month_first, old, new, :month_first)
    |> replace_dates(@day_first, old, new, :day_first)
  end

  defp rewrite_date(text, _, _), do: text

  defp replace_dates(text, re, old, new, order) do
    Regex.replace(re, text, fn whole ->
      c = Regex.named_captures(re, whole)

      with month when is_integer(month) <- month_of(c["mon"]),
           {day, ""} <- Integer.parse(c["day"]),
           true <- month == old.month and day == old.day,
           true <- year_ok?(c["yr"], old.year) do
        render_date(c, new, order)
      else
        _ -> whole
      end
    end)
  end

  defp month_of(word) do
    w = String.downcase(word)
    Enum.find_index(@months, &String.starts_with?(&1, String.slice(w, 0, 3))) |> then(&(&1 && &1 + 1))
  end

  defp year_ok?(yr, year) when is_binary(yr) and yr != "" do
    case Regex.run(~r/\d{4}/, yr) do
      [y] -> String.to_integer(y) == year
      _ -> true
    end
  end

  defp year_ok?(_, _), do: true

  defp render_date(c, %Date{} = d, order) do
    wd =
      if c["wd"] != "",
        do: style(c["wd"], Enum.at(@days, Date.day_of_week(d) - 1)) <> c["wdsep"],
        else: ""

    mon = style(c["mon"], Enum.at(@months, d.month - 1)) <> c["mondot"]
    day = Integer.to_string(d.day) <> if(c["ord"] != "", do: ordinal(d.day) |> case_like(c["ord"]), else: "")
    yr = if c["yr"] != "", do: String.replace(c["yr"], ~r/\d{4}/, Integer.to_string(d.year)), else: ""

    case order do
      :month_first -> wd <> mon <> c["gap"] <> day <> yr
      :day_first -> wd <> Map.get(c, "the", "") <> day <> Map.get(c, "of", "") <> c["gap"] <> mon <> yr
    end
  end

  # The written word's shape: full or short ("Sat" stays three letters, a
  # "Sept." stays short), and its case.
  defp style(written, full) do
    word = if String.length(written) <= 4 and String.length(full) > String.length(written), do: String.slice(full, 0, 3), else: full
    case_like(word, written)
  end

  defp case_like(word, written) do
    cond do
      written == String.upcase(written) and String.length(written) > 1 -> String.upcase(word)
      written == String.downcase(written) -> String.downcase(word)
      true -> String.capitalize(word)
    end
  end

  defp ordinal(n) when rem(n, 100) in 11..13, do: "th"
  defp ordinal(n) when rem(n, 10) == 1, do: "st"
  defp ordinal(n) when rem(n, 10) == 2, do: "nd"
  defp ordinal(n) when rem(n, 10) == 3, do: "rd"
  defp ordinal(_), do: "th"

  # ── a series' day ──────────────────────────────────────────────────────────

  # Only where the words speak of the RHYTHM – "every Thursday", "Thursdays",
  # "Thursday nights" – never a bare "Thursday", which may be one date.
  @every ~r/\b(?<pre>every\s+(?:other\s+)?)(?<wd>monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues?|wed|thur?s?|fri|sat|sun)\b/i
  @plural ~r/\b(?<wd>monday|tuesday|wednesday|thursday|friday|saturday|sunday)s\b/i
  @nights ~r/\b(?<wd>monday|tuesday|wednesday|thursday|friday|saturday|sunday)(?<post>\s+(?:nights?|mornings?|evenings?|afternoons?))\b/i

  defp rewrite_weekday(text, old, new) when is_binary(old) and is_binary(new) and old != new do
    full = Enum.find(@days, &String.starts_with?(&1, new))

    swap = fn written ->
      if String.starts_with?(String.downcase(written), old), do: style(written, full), else: written
    end

    text
    |> then(&Regex.replace(@every, &1, fn _, pre, wd -> pre <> swap.(wd) end))
    |> then(&Regex.replace(@plural, &1, fn whole, wd -> if(swap.(wd) == wd, do: whole, else: swap.(wd) <> if(wd == String.upcase(wd), do: "S", else: "s")) end))
    |> then(&Regex.replace(@nights, &1, fn _, wd, post -> swap.(wd) <> post end))
  end

  defp rewrite_weekday(text, _, _), do: text

  # ── the start time ─────────────────────────────────────────────────────────

  @twelve ~r/\b(?<h>\d{1,2})(?::(?<m>\d{2}))?(?<sp>\s?)(?<ap>[ap]\.?m\.?)(?![a-z])/i
  @twenty_four ~r/\b(?<h>\d{1,2}):(?<m>\d{2})\b(?!\s?[ap]\.?m)/i

  defp rewrite_time(text, {oh, om} = old, {nh, nm} = new) when old != new do
    text =
      Regex.replace(@twelve, text, fn whole ->
        c = Regex.named_captures(@twelve, whole)
        h = String.to_integer(c["h"])
        m = if c["m"] == "", do: 0, else: String.to_integer(c["m"])
        pm? = String.downcase(c["ap"]) |> String.starts_with?("p")

        if h in 1..12 and to24(h, pm?) == oh and m == om do
          h12 = rem(nh + 11, 12) + 1
          mins = if c["m"] != "" or nm != 0, do: ":" <> String.pad_leading(Integer.to_string(nm), 2, "0"), else: ""
          ap = if(nh >= 12, do: "p", else: "a")
          Integer.to_string(h12) <> mins <> c["sp"] <> keep_ap(c["ap"], ap)
        else
          whole
        end
      end)

    Regex.replace(@twenty_four, text, fn whole ->
      c = Regex.named_captures(@twenty_four, whole)

      if String.to_integer(c["h"]) == oh and String.to_integer(c["m"]) == om,
        do: String.pad_leading(Integer.to_string(nh), String.length(c["h"]), "0") <> ":" <> String.pad_leading(Integer.to_string(nm), 2, "0"),
        else: whole
    end)
  end

  defp rewrite_time(text, _, _), do: text

  defp to24(12, false), do: 0
  defp to24(12, true), do: 12
  defp to24(h, true), do: h + 12
  defp to24(h, false), do: h

  # "PM" stays "PM", "p.m." stays "p.m." – only the a/p changes.
  defp keep_ap(written, ap) do
    first = String.first(written)
    letter = if first == String.upcase(first), do: String.upcase(ap), else: ap
    letter <> String.slice(written, 1..-1//1)
  end

  # ── the place ──────────────────────────────────────────────────────────────

  defp rewrite_venue(text, old, new)
       when is_binary(old) and is_binary(new) and old != new do
    if String.length(old) >= 3 do
      re = Regex.compile!("(?<![\\w])" <> Regex.escape(old) <> "(?![\\w])", "i")
      Regex.replace(re, text, new)
    else
      text
    end
  end

  defp rewrite_venue(text, _, _), do: text

  # ── the words, and writing them ───────────────────────────────────────────

  # The page's copy as it stands: the live state's top-level strings (the copy
  # pass keeps the page's words there), or the page's seeds before anything
  # was written.
  defp words(build) do
    stored = Sandbox.Store.get_raw(Map.get(build, :id), "app_state", nil)

    state =
      if is_map(stored) and map_size(stored) > 0,
        do: stored,
        else: Map.get(decode(Map.get(build, :raw_code)), "state", %{})

    Map.filter(state, fn {_k, v} -> is_binary(v) end)
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = m} -> m
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  @doc """
  Rewrite the words the offer names – recomputed here from the words as they
  stand, so what is written is what the host was shown, and nothing a client
  sends can put other words on the event. `keys` narrows it to the lines the
  host kept; nil takes them all. Clears the memory: the host has decided.
  Returns `{:ok, n}` or `:noop`.
  """
  def apply(%{} = build, keys \\ nil) do
    build_id = Map.get(build, :id)
    ast = decode(Map.get(build, :raw_code))

    lines =
      (offer(build) || [])
      |> Enum.filter(&(is_nil(keys) or &1["key"] in keys))

    result =
      if lines == [] do
        :noop
      else
        Autogenesis.Builds.StateServer.update_on(build_id, "internal", fn stored ->
          current = if map_size(stored) > 0, do: stored, else: Map.get(ast, "state", %{})

          ns =
            lines
            |> Enum.reduce(current, fn l, acc ->
              # Only if the words are still the ones the line was made from.
              if Map.get(acc, l["key"]) == l["was"], do: Map.put(acc, l["key"], l["now"]), else: acc
            end)
            |> Autogenesis.ActionExecutor.recompute_derived(ast)

          {ns, ns}
        end)
      end

    dismiss(build)

    case result do
      {:ok, new_state} ->
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:app_state_changed, "internal", new_state})
        track(build, "stale_words_updated", length(lines))
        {:ok, length(lines)}

      _ ->
        :noop
    end
  rescue
    _ -> :noop
  end

  @doc "Leave the words as they are: the host decided, so nothing asks again."
  def dismiss(%{} = build) do
    Sandbox.Store.delete(Map.get(build, :id), @key)
    :ok
  rescue
    _ -> :ok
  end

  @doc "Telemetry for the host's answer (`stale_words_updated` / `stale_words_left`)."
  def track(build, event, count) do
    Autogenesis.Funnel.track(event, %{
      user_id: Map.get(build, :owner_id),
      build_id: Map.get(build, :id),
      props: %{"lines" => count}
    })
  rescue
    _ -> :ok
  end
end
