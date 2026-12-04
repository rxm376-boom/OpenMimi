defmodule Autogenesis.ShareCopy do
  @moduledoc """
  GAP-PLAN A — the words and facts every share surface agrees on.

  The share artifact is three things that must say the same thing: the OG
  card's pixels (`Autogenesis.ShareCard`), the OG description under it
  (`ShareController`), and the first-person text the host's share sheet
  sends alongside the link (`share_text` on the build payload). All three
  key on the platform-owned facts — lifecycle + parameter, the cadence
  line, and the page's one declared pulse — never on generated state, so
  they stay correct for every event without reading its AST.

  This module is PURE: it takes a build-shaped map, the cached pulse text,
  and an explicit "today", and returns strings/facts. Tests exercise it
  without a database, a font, or resvg.

  Vocabulary: user-facing copy says EVENT (never "app" or "page").
  """

  @dow ~w(Mon Tue Wed Thu Fri Sat Sun)
  @mon ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @doc """
  The facts the card LAYOUT draws, per time shape:

    * `:kicker`   — the big line above the title ("SAT · NOV 20",
                    "WEEKLY · THU", "PICK A DATE") or nil
    * `:chip`     — the small pill ("3 days to go", "Tomorrow", "Today",
                    "Help pick the date →", "Next: Thu, Sep 4") or nil
    * `:pulse`    — the page's headline stat, or nil
    * `:progress` — `{current, target}` numbers for a goal bar, or nil

  `today` is a `Date` — passed in so the days-to-go arithmetic is testable
  and so the cache key can rotate on the same value the pixels used.
  """
  def card_facts(build, pulse, today \\ Date.utc_today()) do
    lifecycle = Map.get(build, :lifecycle)
    param = Map.get(build, :lifecycle_param)
    pulse = clean(pulse)

    base = %{kicker: nil, chip: nil, pulse: pulse, progress: nil}

    case lifecycle do
      "dated" ->
        case date_of(param) do
          %Date{} = d ->
            %{base | kicker: dated_kicker(build, d), chip: dated_chip(build, d, today)}

          _ ->
            base
        end

      "recurring" ->
        label = Autogenesis.Cadence.describe(param || "")

        chip =
          case Autogenesis.Occurrence.next(build, today) do
            %Date{} = d -> "Next: " <> short_date(d)
            _ -> nil
          end

        %{base | kicker: label && String.upcase(label), chip: chip}

      "tbd" ->
        %{base | kicker: "PICK A DATE", chip: "Help pick the date →"}

      _ ->
        base
    end
    |> with_progress(build, pulse)
  end

  # THE PROGRESS BAR FOLLOWS THE OUTCOME, NOT THE TIME SHAPE (UX-AUDIT-9,
  # Sep 20 2026). It used to be a `goal` clause, and the target it measured
  # against was the LIFECYCLE PARAM — which is how a fundraiser's bar came to
  # depend on being a shape rather than on having a target. With the shape
  # gone the capability is unchanged and better placed: any event whose
  # declared outcome is an amount gets the bar, including a dated one, which
  # is what a fundraiser now is. The target is `outcome_target`, the one field
  # that has always held it.
  defp with_progress(facts, build, pulse) do
    if Autogenesis.Outcome.kind_for(build) == "amount" do
      %{facts | progress: goal_progress(Map.get(build, :outcome_target), pulse)}
    else
      facts
    end
  rescue
    _ -> facts
  end

  @doc """
  WHAT A FROZEN COPY MAY CARRY. The facts minus everything that goes stale
  on its own – with no edit by the host – once the copy is made: the chip
  that counts days ("3 days to go", "Tomorrow", "Next: Thu, Sep 4") and the
  live numbers (the pulse, a goal's progress bar).

  A link preview, a calendar file, an email's header image and a saved
  poster are all fetched ONCE and kept: iMessage, WhatsApp and Slack cache a
  preview for as long as the message lives, and a downloaded `.ics` never
  asks again. The walk of Sep 22 found a calendar entry saying "17 days to go
  · 1 going" – wrong the next morning, and wrong at once beside the page's
  18 (owner, Sep 23: "remove anything that might go stale").

  "Pick a date" stays: it is the event's state, and it changes only when the
  host locks a day. The live surfaces – the host's public page and its
  embeds, rendered on every request – keep the full `card_facts/3`.
  """
  def lasting(facts, build) do
    chip = if Map.get(build, :lifecycle) == "tbd", do: facts[:chip], else: nil

    facts
    |> Map.put(:chip, chip)
    |> Map.put(:pulse, nil)
    |> Map.put(:progress, nil)
  end

  @doc """
  One-line OG description for the share page (the text under the title in
  the chat preview), and the calendar file's description. Per lifecycle.

  It carries only what stays true until the host changes something (see
  `lasting/2`): the day, the details, the host's line. `pulse` is still
  taken, so every caller keeps its shape, and deliberately not said.

  `opts[:pitch]` is the event's OWN line (`Autogenesis.Pitch.of/1`), resolved
  by the caller for the same reason `pulse` is — this module stays pure over
  a build map and reads no store and no AST. A KEYWORD rather than a fourth
  positional argument on purpose: `today` already carries a default, and a
  string landing in a Date's slot is the kind of call site nobody re-reads.
  """
  def description(build, _pulse, _today \\ Date.utc_today(), opts \\ []) do
    pitch = Autogenesis.Pitch.clean(Keyword.get(opts, :pitch))

    # The lead is tagged with whether it says ANYTHING. A date and a cadence
    # are facts; "An event on Mimi" is the platform admitting it has nothing,
    # and the host's own line beats it outright. Tagged at construction rather
    # than matched against the strings afterwards, because a list of known
    # placeholder sentences is a thing somebody edits the copy of and never
    # finds.
    {lead, said_something?} =
      case Map.get(build, :lifecycle) do
        "dated" ->
          case date_of(Map.get(build, :lifecycle_param)) do
            %Date{} = d -> {dated_words(build, d), true}
            _ -> {"An event on Mimi", false}
          end

        "recurring" ->
          case Autogenesis.Cadence.describe(Map.get(build, :lifecycle_param) || "") do
            nil -> {"A recurring event on Mimi", false}
            phrase -> {phrase, true}
          end

        "tbd" ->
          {"The date is still open – vote for one", true}

        _ ->
          {"A live event on Mimi", false}
      end

    # A contentless lead is REPLACED by the pitch; a real one keeps its place
    # and the pitch follows it, because the date is what a preview is read for
    # and a chat client truncates from the right.
    head = if pitch && not said_something?, do: [pitch], else: [lead, pitch]

    tail = "Open the link and join in – no install, nothing to sign up for."

    # HOST-PLAN §2: the declared details the platform owns ("7:00 PM at
    # Sam's · $15 a head") ride the description too.
    (head ++ [details_line(build), tail])
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.join(" · ")
    |> String.replace(" · Open the link", ". Open the link")
  end

  @doc """
  The first-person invite the host's share sheet sends with the link —
  the default; an owner-authored `share_text` Store row overrides it. `host`
  is the organizer's display name (nil → no attribution).

  `pitch` is the event's own line, and it goes in as its OWN SENTENCE between
  the invitation and the instruction rather than being woven into either: the
  host wrote it, and a sentence somebody else wrote should not be bent around
  the platform's grammar. Positional here, unlike `description/4`, because
  there is no defaulted argument in front of it to be confused with.
  """
  def invite_text(build, host, pulse, pitch \\ nil) do
    title = String.trim(to_string(Map.get(build, :title) || "our event"))
    icon = Map.get(build, :icon)
    title = if emoji?(icon), do: "#{title} #{icon}", else: title
    param = Map.get(build, :lifecycle_param)
    pulse = clean(pulse)
    from = if present?(host), do: ". – #{String.trim(host)}", else: "."

    body =
      # PAST-PLAN §6: A RECORD IS NOT AN INVITATION. A retro event is `dated`
      # like any other, so without this a host sharing last Saturday's dinner
      # sent "You're invited to Dinner at Ana's, 5 September. Tap in to RSVP
      # and see the plan" — wrong in both halves, and asking people to RSVP to
      # something they were already at.
      if Autogenesis.Attendance.retro?(build),
        do: record_body(build, title, param),
        else: invite_body(build, title, param, pulse)

    # THE HOST'S LINE OPENS, which is how people write invitations: the hook,
    # then the details, then what to do. It does not go between the two halves
    # of `body` because only the "dated" shape HAS two halves — the other four
    # are one dash-joined clause, and prising them apart to make room would
    # rewrite four sentences to place one.
    #
    # Dropped when the page has none, so an event without a pitch reads exactly
    # as it did.
    case Autogenesis.Pitch.clean(pitch) do
      nil -> body <> from
      line -> ensure_stop(line) <> " " <> body <> from
    end
  end

  # WHAT A RECORD'S LINK SAYS, and what it asks for depends on whether there is
  # anywhere to put it — `Memories.home?/1` is the same question the two photo
  # nudges ask before asking (FACTS-HANDOFF §1). A host whose page has no photo
  # surface should not be sending a link that promises one.
  defp record_body(build, title, param) do
    date_part =
      case date_of(param) do
        %Date{} = d -> ", #{dated_words(build, d)}"
        _ -> ""
      end

    # AFTER-PLAN §4: a series, a drive or a decision keeps files as well as
    # photos, and "tap in for the photos" promises the one thing those three
    # are least likely to have.
    cond do
      not Autogenesis.Memories.home?(build) ->
        "Here's #{title}#{date_part} – tap in to look back at it"

      Autogenesis.Memories.takes_files?(build) ->
        "Here's #{title}#{date_part} – tap in to look back, and add any photos or files you have"

      true ->
        "Here's #{title}#{date_part} – tap in for the photos and add the ones you took"
    end
  end

  # The forward-looking line, by time shape. Lifted whole out of `invite_text`
  # when the record branch went in front of it; unchanged.
  defp invite_body(build, title, param, pulse) do
    case Map.get(build, :lifecycle) do
      "dated" ->
        case date_of(param) do
          %Date{} = d -> "You're invited to #{title}, #{dated_words(build, d)}. Tap in to RSVP and see the plan"
          _ -> "You're invited to #{title}. Tap in to RSVP and see the plan"
        end

      "recurring" ->
        case cadence_phrase(param) do
          nil -> "Join #{title} – tap in to see what's next"
          phrase -> "Join #{title}, #{phrase}. Tap in to see what's next"
        end

      "tbd" ->
        "Help pick a date for #{title} – tap in and vote"

      _ ->
        "Come join #{title} – tap in, everything's live"
    end
  end

  # The pitch is the host's prose and arrives with its own punctuation 26 times
  # out of 26 — but a line that ends without a full stop would run into the
  # attribution, so one is added rather than assumed.
  defp ensure_stop(line) do
    if String.last(line) in [".", "!", "?"], do: line, else: line <> "."
  end

  @doc """
  HOST-PLAN §2: the declared event details as one line — time, place,
  cost — or nil when none are set. Pure; used by the OG description, the
  .ics description and the manager's brief.
  """
  def details_line(build) do
    [
      details_time(build),
      place_phrase(Map.get(build, :location)),
      cost_phrase(Map.get(build, :cost_per_person), Map.get(build, :cost_currency))
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  @doc """
  UX-AUDIT H1 — WHEN IT IS, as the one line a guest reads: "Saturday, Oct 12
  · 7–10 PM", "Every Thursday · 7 PM · next Thu, Oct 16", "By Friday, Oct 31",
  "Date to be picked". "" when the event has said nothing about time at all.

  THE ONE PROJECTION of date + time + cadence. Every starting page drew the
  date alone and no page drew the time, because composing the two was left to
  each page and none of them did it. It is written here, on the server, for
  the same reason the floor is (`Outcome.floor_phrase/1`): a page binds
  `$context.event.when` and never does date or cadence arithmetic, and the
  invitation, the reminders and the brief say exactly what the page says.
  """
  def when_phrase(build, today \\ nil) do
    next = Autogenesis.Occurrence.next(build, today)
    time = zoned_time(build, next)

    parts =
      case Map.get(build, :lifecycle) do
        "dated" ->
          # MULTIDAY-PLAN §6: a several-day event reads as its range, and
          # its clocks attach to the day they belong to – "4–11 AM" under a
          # Fri–Sun range would read as one morning.
          case next && Autogenesis.Occurrence.last_day(build) do
            %Date{} = last -> [span_phrase(build, next, last)]
            _ -> [next && day_phrase(next), time]
          end

        "recurring" ->
          cadence =
            case cadence_phrase(Map.get(build, :lifecycle_param)) do
              nil -> nil
              phrase -> capitalize_first(phrase)
            end

          # ROUND-DAY-PLAN: a round whose day is still open says so.
          tba =
            case is_nil(next) && Autogenesis.Occurrence.day_tba(build, today) do
              "week" -> "day to be announced this week"
              "month" -> "day to be announced this month"
              _ -> nil
            end

          [cadence, time, (next && "next " <> short_date(next)) || tba]

        "tbd" ->
          [if(Autogenesis.Sandbox.Build.host_announces?(build), do: "Date to be announced", else: "Date to be picked"), time]

        _ ->
          [time]
      end

    parts |> Enum.reject(&(is_nil(&1) or &1 == "")) |> Enum.join(" · ")
  rescue
    _ -> ""
  end

  @doc """
  UX-AUDIT-2 M2 — THE TIME, WITH ITS ZONE WHEN THE ZONE IS NEWS. "7 PM CDT"
  for an online or hybrid event that declared its clock; "7 PM" otherwise.

  An online book club in Chicago told a London guest "Thursday · 7 PM" on the
  page, the invitation, the confirmation and both reminders, and only the
  calendar file converted it. For an online event the time is the one fact a
  guest cannot work out from the place. An in-person event keeps the bare
  time: the people coming are where it is, and "7 PM CDT" on a street party
  is noise. Every line that states the time (`when_phrase/2`, the countdown,
  the change notice) goes through here.
  """
  def zoned_time(build, date \\ nil) do
    time = time_phrase(Map.get(build, :start_time), Map.get(build, :end_time))

    case {time, zone_label(build, date)} do
      {t, z} when is_binary(t) and is_binary(z) -> t <> " " <> z
      {t, _} -> t
    end
  end

  @doc false
  def zone_label(build, date \\ nil) do
    if Autogenesis.Channel.of(build) in ["virtual", "hybrid"] do
      case Autogenesis.Zone.abbr_on(build, date || Date.utc_today()) do
        nil -> nil
        "+" <> _ = a -> "UTC" <> a
        "-" <> _ = a -> "UTC" <> a
        a -> a
      end
    end
  rescue
    _ -> nil
  end

  defp capitalize_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capitalize_first(other), do: other

  @doc "\"7:00 PM\" / \"7:00–9:30 PM\" from HH:MM strings, nil when unset."
  def time_phrase(start_time, end_time \\ nil)
  def time_phrase(nil, _), do: nil

  def time_phrase(start_time, end_time) when is_binary(start_time) do
    case {clock(start_time), end_time && clock(end_time)} do
      {nil, _} ->
        nil

      {s, nil} ->
        s

      {s, e} ->
        # "7:30–9 PM" when both sides share the suffix; "11 AM–1 PM" otherwise.
        [ss, sx] = String.split(s, " ", parts: 2)
        [_, ex] = String.split(e, " ", parts: 2)
        if sx == ex, do: "#{ss}–#{e}", else: "#{s}–#{e}"
    end
  end

  def time_phrase(_, _), do: nil

  defp clock(hhmm) when is_binary(hhmm) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})$/, String.trim(hhmm)) do
      [_, h, m] ->
        h = String.to_integer(h)
        suffix = if h >= 12, do: "PM", else: "AM"
        h12 = rem(h, 12)
        h12 = if h12 == 0, do: 12, else: h12
        if m == "00", do: "#{h12} #{suffix}", else: "#{h12}:#{m} #{suffix}"

      _ ->
        nil
    end
  end

  defp clock(_), do: nil

  @doc "\"at Sam's\" from the location map, nil when unset."
  def place_phrase(%{"name" => name}) when is_binary(name) and name != "", do: "at #{name}"
  def place_phrase(%{name: name}) when is_binary(name) and name != "", do: "at #{name}"
  def place_phrase(_), do: nil

  @doc "\"$15 a head\" / \"Free\" from the cost columns, nil when unset."
  def cost_phrase(nil, _), do: nil

  def cost_phrase(amount, currency) do
    n = number(amount)

    cond do
      is_nil(n) -> nil
      n == 0 -> "Free"
      true -> "#{money(n, currency)} a head"
    end
  end

  # ONE formatter, in Autogenesis.Money. This line keeps the card's OWN rule —
  # a per-head cost with no declared currency has always read as dollars, and
  # changing that silently would re-price every card that shipped.
  defp money(n, currency) do
    code = if is_binary(currency) and String.trim(currency) != "", do: currency, else: "USD"
    Autogenesis.Money.format(n, code)
  end

  @doc "Numbers for a goal bar: `{current, target}` or nil."
  def goal_progress(param, pulse) do
    target = number(param)
    nums = pulse_numbers(pulse)

    cond do
      is_number(target) and target > 0 and match?([_ | _], nums) ->
        {hd(nums), target}

      match?([_, _ | _], nums) and Enum.at(nums, 1) > 0 ->
        {Enum.at(nums, 0), Enum.at(nums, 1)}

      true ->
        nil
    end
  end

  @doc """
  A date as the day a person says: "Saturday, Nov 21". nil for anything that
  is not an ISO date.

  ONE formatter, because the same phrase is read in two places that must not
  drift: the confirm on a forecast-sheet day ("Move it to Saturday, Nov 21?")
  and the summary that comes back when they tap it ("Moved to Saturday, Nov
  21"). A host confirming one wording and being told another is a host
  wondering what actually happened.
  """
  def day_phrase(date) when is_binary(date) do
    case Date.from_iso8601(String.slice(date, 0, 10)) do
      {:ok, d} -> Calendar.strftime(d, "%A, %b %-d")
      _ -> nil
    end
  end

  def day_phrase(%Date{} = d), do: Calendar.strftime(d, "%A, %b %-d")
  def day_phrase(_), do: nil

  @doc """
  The cadence as a spoken phrase ("every Thursday", "every other Friday",
  "monthly on the 15th") — for sentences, where the rail's "Weekly · Thu"
  label reads like a spec.
  """
  def cadence_phrase("daily"), do: "every day"
  # ROUND-DAY-PLAN: the rhythm without the day.
  def cadence_phrase("weekly:any"), do: "every week"
  def cadence_phrase("monthly:any"), do: "every month"
  def cadence_phrase("weekly:" <> dow), do: dow_name(dow) && "every #{dow_name(dow)}"

  def cadence_phrase("biweekly:" <> rest) do
    [dow | _] = String.split(rest, ":", parts: 2)
    dow_name(dow) && "every other #{dow_name(dow)}"
  end

  def cadence_phrase("monthly:last"), do: "on the last day of every month"

  def cadence_phrase("monthly:" <> day) do
    case Autogenesis.Cadence.describe("monthly:" <> day) do
      "Monthly · the " <> ord -> "monthly on the #{ord}"
      _ -> nil
    end
  end

  def cadence_phrase("yearly:" <> mmdd) do
    case Autogenesis.Cadence.describe("yearly:" <> mmdd) do
      "Yearly · " <> md -> "every year on #{md}"
      _ -> nil
    end
  end

  def cadence_phrase(_), do: nil

  @doc """
  "see you <next_phrase>" — the next occurrence as a phrase for the round-
  rollover blast ("next Thursday", "tomorrow", "in two weeks").
  """
  def next_phrase("daily"), do: "tomorrow"
  def next_phrase("weekly:any"), do: "next week"
  def next_phrase("monthly:any"), do: "next month"
  def next_phrase("weekly:" <> dow), do: dow_name(dow) && "next #{dow_name(dow)}"
  def next_phrase("biweekly:" <> _), do: "in two weeks"
  def next_phrase("monthly:last"), do: "at the end of the month"

  def next_phrase("monthly:" <> day) do
    case cadence_phrase("monthly:" <> day) do
      "monthly on the " <> ord -> "on the #{ord}"
      _ -> nil
    end
  end

  def next_phrase("yearly:" <> _), do: "next year"
  def next_phrase(_), do: nil

  @dow_names %{
    "mon" => "Monday",
    "tue" => "Tuesday",
    "wed" => "Wednesday",
    "thu" => "Thursday",
    "fri" => "Friday",
    "sat" => "Saturday",
    "sun" => "Sunday"
  }
  defp dow_name(dow), do: Map.get(@dow_names, dow)

  # ── helpers ───────────────────────────────────────────────────────────────

  defp date_kicker(%Date{} = d) do
    "#{String.upcase(Enum.at(@dow, Date.day_of_week(d) - 1))} · " <>
      "#{String.upcase(Enum.at(@mon, d.month - 1))} #{d.day}"
  end

  defp short_date(%Date{} = d),
    do: "#{Enum.at(@dow, Date.day_of_week(d) - 1)}, #{Enum.at(@mon, d.month - 1)} #{d.day}"

  defp long_date(%Date{} = d),
    do: "#{Enum.at(@dow, Date.day_of_week(d) - 1)}, #{Enum.at(@mon, d.month - 1)} #{d.day}"

  # ── MULTIDAY-PLAN §6: a dated event with a last day ─────────────────────
  # Every dated phrase here goes through these, so a Fri–Sun trip reads as its
  # range everywhere the one day used to be. The last day is the one reader's
  # (`Occurrence.last_day/1`, nil for one day), so a one-day event takes the
  # exact path it always did.

  # "FRI · OCT 3" / "FRI · OCT 3 – SUN · OCT 5"
  defp dated_kicker(build, %Date{} = d) do
    case last_of(build, d) do
      %Date{} = last -> date_kicker(d) <> " – " <> date_kicker(last)
      nil -> date_kicker(d)
    end
  end

  # "Fri, Oct 3" / "Fri, Oct 3 – Sun, Oct 5"
  defp dated_words(build, %Date{} = d) do
    case last_of(build, d) do
      %Date{} = last -> long_date(d) <> " – " <> long_date(last)
      nil -> long_date(d)
    end
  end

  # The chip counts DOWN to the first day, says where in the span today is
  # while it runs, and says "Happened" only once the LAST day has passed –
  # never "Yesterday" on day two of a weekend.
  defp dated_chip(build, %Date{} = d, %Date{} = today) do
    case last_of(build, d) do
      %Date{} = last ->
        cond do
          Date.compare(today, d) == :lt -> days_chip(Date.diff(d, today))
          Date.compare(today, last) == :gt -> "Happened"
          today == d -> "Starts today"
          today == last -> "Last day"
          true -> "Day #{Date.diff(today, d) + 1} of #{Date.diff(last, d) + 1}"
        end

      nil ->
        days_chip(Date.diff(d, today))
    end
  end

  # "Fri, Oct 3, 4 PM – Sun, Oct 5, 11 AM" when both clocks are declared (each
  # clock on the day it belongs to); "Fri, Oct 3 – Sun, Oct 5 · from 4 PM" with
  # a start only; the bare range otherwise. The zone joins the way it does on
  # one day (`zoned_time/2`): online and hybrid only.
  defp span_phrase(build, %Date{} = first, %Date{} = last) do
    zone =
      case zone_label(build, first) do
        z when is_binary(z) -> " " <> z
        _ -> ""
      end

    case {clock(Map.get(build, :start_time)), clock(Map.get(build, :end_time))} do
      {s, e} when is_binary(s) and is_binary(e) ->
        "#{short_date(first)}, #{s} – #{short_date(last)}, #{e}#{zone}"

      {s, _} when is_binary(s) ->
        "#{short_date(first)} – #{short_date(last)} · from #{s}#{zone}"

      _ ->
        "#{short_date(first)} – #{short_date(last)}"
    end
  end

  # The details line's clock. On one day, "7–10 PM" as ever. On a span the
  # two clocks are on different days, so each carries its weekday ("Fri 4 PM
  # – Sun 11 AM"); a bare "4 PM–11 AM" beside a range reads as one night.
  defp details_time(build) do
    st = Map.get(build, :start_time)
    et = Map.get(build, :end_time)

    with "dated" <- Map.get(build, :lifecycle),
         %Date{} = first <- date_of(Map.get(build, :lifecycle_param)),
         %Date{} = last <- last_of(build, first),
         s when is_binary(s) <- clock(st) do
      case clock(et) do
        e when is_binary(e) -> "#{dow(first)} #{s} – #{dow(last)} #{e}"
        _ -> "from #{s}"
      end
    else
      _ -> time_phrase(st, et)
    end
  end

  defp dow(%Date{} = d), do: Enum.at(@dow, Date.day_of_week(d) - 1)

  defp last_of(build, %Date{} = d) do
    case Autogenesis.Occurrence.last_day(build) do
      %Date{} = last -> if Date.compare(last, d) == :gt, do: last, else: nil
      _ -> nil
    end
  end

  defp days_chip(n) when n < -1, do: "Happened"
  defp days_chip(-1), do: "Yesterday"
  defp days_chip(0), do: "Today"
  defp days_chip(1), do: "Tomorrow"
  defp days_chip(n) when n <= 60, do: "#{n} days to go"
  defp days_chip(n) when n <= 120, do: "#{div(n + 3, 7)} weeks to go"
  defp days_chip(_), do: "Save the date"

  defp date_of(p) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date_of(_), do: nil

  defp number(p) when is_binary(p) do
    cleaned = p |> String.trim() |> String.replace(~r/[,$€£]/, "")

    case Float.parse(cleaned) do
      {f, ""} -> f
      _ -> nil
    end
  end

  defp number(n) when is_number(n), do: n
  defp number(%Decimal{} = d), do: Decimal.to_float(d)
  defp number(_), do: nil

  defp pulse_numbers(nil), do: []

  defp pulse_numbers(text) do
    ~r/\d[\d,]*(?:\.\d+)?/
    |> Regex.scan(text)
    |> Enum.map(fn [m] ->
      case Float.parse(String.replace(m, ",", "")) do
        {f, _} -> f
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  # `percent/2` WAS HERE. Its only caller was the goal chip ("62% there"),
  # which went with the shape (UX-AUDIT-9, Sep 20 2026). Deleted rather than
  # hidden, per the standing sweep rule: a dated fundraiser's chip is its day,
  # and the progress itself still reaches the card through `with_progress/3`,
  # which hands the client the two numbers to draw a bar from.

  defp clean(nil), do: nil

  defp clean(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      t -> t
    end
  end

  defp clean(_), do: nil

  defp present?(v), do: is_binary(v) and String.trim(v) != ""

  defp emoji?(icon) when is_binary(icon) do
    icon != "" and not String.starts_with?(icon, "hero-") and
      not Regex.match?(~r/^[\x00-\x7F]+$/, icon)
  end

  defp emoji?(_), do: false
end
