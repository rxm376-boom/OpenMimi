defmodule Autogenesis.Archive do
  @moduledoc """
  ARCHIVE-PLAN: what an event becomes once it has happened.

  Two platform questions, neither of which the page can answer for itself.

  ## The wall (§1)

  Every past event as its own artwork, tapping through to its after page. The
  rail has always folded past events into one expandable row; that fold opens
  into a wall of tiles instead of a list.

  PAINTED HERE, NOT ON THE CLIENT — the same call `Templates.gallery_art/0`
  makes, for the same reason: a LIVE page paints its motif from DesignTokens
  because the artwork belongs to that page's theme, while an archive tile
  belongs to the OCCASION, and the client has exactly one theme to paint with.
  A wall painted there would be forty occasions in one costume.

  DELIVERED ON ITS OWN ROUND TRIP, so `build_summary` is untouched. That
  payload deliberately carries no motif — a motif on every rail row means
  composing an SVG per row on every home load — and this changes nothing
  about it: the wall is a second, smaller payload fetched when somebody opens
  the fold.

  NOT MEMOIZED, which is the one place this departs from the gallery, and the
  gallery's own docstring says why it can be: "the corpus is compile-time
  constant, so there is no invalidation question to get wrong". An event's
  artwork has four ways to change under a cache (a swap to a held alternate, a
  recolor, a variant, a restyle of the page) and `:persistent_term` is the
  wrong home for per-row data in any case — it is global, and every write
  scans. Composition is string work over a fragment the validator caps at 12KB.

  ## Who has added something (§3)

  `ArchiveActivity` leaves whoever contributed out of the "photos added"
  notification. (The week-later nudge that first read this was removed Sep 16
  2026.) It reads two platform-stamped fields and no model-chosen ones:

    * `collection_records.created_by`, forced server-side on every insert
      (`action_executor` puts, never put_news, when there is a real caller —
      a client cannot forge authorship), with `inserted_at` for the date;
    * the same `created_by` stamp on rows in the page's own top-level state
      arrays, dated by the `created_at` the executor stamps beside it.

  Both are read SINCE THE EVENT'S OWN DAY, because "has added nothing" means
  nothing to the archive — somebody who claimed the salad three weeks ago has
  still not put up a photo. A row the platform cannot date does not count,
  which fails toward asking rather than toward silence.
  """

  import Ecto.Query

  alias Autogenesis.{Motif, Repo, Sandbox, ShareCard}
  alias Autogenesis.Sandbox.CollectionRecord

  # 4:3. The gallery card is 16:9 because it advertises an occasion in a shelf;
  # a wall tile is a picture of something that happened, and the squarer box
  # gives the figure room at the ~160dp a two-column phone grid gets.
  @card_w 320
  @card_h 240

  # The wall is images. A viewer with three hundred past events asks for them a
  # screen at a time; the client sends the ids it is actually showing.
  @limit 60

  # THE ALBUM's page, and the most one request may ask for. A picture is four
  # short strings on the wire, so a screenful is cheap; the cap is here because
  # the merge behind it reads every event this person has (see `album/3`).
  @album_page 120
  @album_max 240

  # A stamp for a row nothing can date and an event that has no day either.
  # Sorts last, which is where an undatable picture belongs.
  @album_epoch ~U[1970-01-01 00:00:00Z]

  @doc "The composed tile size, `{w, h}`."
  def card_size, do: {@card_w, @card_h}

  @doc "How many tiles one request may ask for."
  def limit, do: @limit

  @doc """
  Wall artwork for these builds: `%{"<id>" => entry}`.

  Builds with nothing to draw are simply absent and the client keeps drawing
  the emoji tile it draws today — the fallback is the whole reason no event is
  filtered out of the wall. Her call, and it is the right one: an index that
  hides rows is broken.
  """
  def wall_art(builds) when is_list(builds) do
    builds
    |> Enum.take(@limit)
    |> Enum.reduce(%{}, fn build, acc ->
      case art(build) do
        nil -> acc
        entry -> Map.put(acc, to_string(Map.get(build, :id)), entry)
      end
    end)
  end

  def wall_art(_), do: %{}

  @doc """
  ONE MEMORY, as the platform's own view of it — reached from the wall
  WITHOUT opening the event.

  That is the whole reason it exists, and it is why the shape is uniform where
  a page is not: browsing what you have been to is a different activity from
  revisiting one event. You swipe through the pictures. The after page is
  still there and still the total thing — this is the surface in front of it,
  and "open the event" is one tap.

  Composed from what the platform already owns and NEVER from a second
  computation of it: the face is `art/1`, the media come through the
  `memories` pointer, and who came is the RSVP behind its own gate.

  DELIBERATELY NOT ON `EventBrief`. That module is full of host-only facts by
  design, and a per-viewer reader living there is one careless call away from
  putting the roster in front of somebody the gate does not admit. The same
  argument as `GuestPrivacy` itself.

  NO OUTCOME LINE in this first cut, and the reason is that rule rather than
  an oversight: `Outcome.progress/2` takes the brief's assembled facts, which
  is the host-only path above. A number that IS what happened deserves a place
  here (ARCHIVE-PLAN §0), and it wants a viewer-safe read of its own first.
  """
  def memory(build, viewer_id) when is_map(build) do
    viewer_key = viewer_key(viewer_id)
    id = Map.get(build, :id)
    counts = Autogenesis.Rsvps.counts(id)
    named? = Autogenesis.GuestPrivacy.list_allowed?(build, viewer_key)
    # Asked ONCE. `declares?/1` decodes the stored AST, and both the round
    # roster and the per-photo slicing below want the answer.
    epochs? = has_rounds?(build)
    # MEMORIES §2 — every like on this event in one read, plus the refs this
    # viewer has already given. One query for the counts and one for the
    # viewer's own, never one per photograph: a night with forty pictures must
    # not be forty round trips.
    {like_counts, mine} = Autogenesis.MemoryLikes.read(id, viewer_key)

    %{
      "id" => Map.get(build, :id),
      "title" => Map.get(build, :title),
      "icon" => Map.get(build, :icon),
      "when" => memory_day(build),
      "art" => art(build),
      "media" => media(build, viewer_key, epochs?, like_counts, mine),
      # DAYS-AND-SLOTS-PLAN §A3: the days of an event that ran several, as the
      # memory's headers read them – each picture above carries the `day` it
      # was added on ("after" past the last day). Absent on one day.
      "days" => memory_days(build),
      # THE ROUNDS, newest first, when this event has any. Each carries its own
      # headcount, because a rollover CLEARS the RSVPs — so `came.count` below
      # is the LIVE round's number and would be a lie under a photograph from
      # the spring. Empty for the ordinary event, which pays one AST read.
      "rounds" => rounds(build, epochs?),
      # The page's own noun for a round - "week", "session", "match" – else
      # the cadence's ("Month" for a monthly series), the same word the event's
      # Past months sheet uses. Read alone, a monthly cup's memory said
      # "Round 1" under "Past months" (walk, Journey 33).
      "round_label" => if(epochs?, do: Autogenesis.Occurrence.round_label(build, Autogenesis.Epochs.label_for(build)), else: nil),
      # CAN THEY STILL GET IN. A memory outlives membership (MEMORIES-PLAN §5),
      # so a person removed from an event they attended keeps the swipe and
      # loses the door — and the view has to know, because offering "Open the
      # event" and then refusing is worse than not offering it.
      "can_open" => can_open?(build, viewer_id),
      # WHICH PICTURE IS THE FACE, and whether this viewer may change it.
      # The pin is the one link of the cover precedence that is a choice
      # (MEMORIES §4), so the surface where the pictures are is where it is
      # taken. Owner-only, decided server-side — the client draws the control
      # from this flag and the channel checks it again on the write.
      "pin" => Map.get(build, :memory_pin),
      "can_pin" => can_pin?(build, viewer_id),
      # WHO WAS THERE, through the ONE reader (PAST-PLAN §3). For an ordinary
      # event that is still the admitted going/maybe answers; for an event
      # ADDED AFTER IT HAPPENED it is the guest list, because nobody RSVPs to
      # last Saturday and this payload used to say "0 people" and draw no
      # chips on exactly the events that exist to be remembered. `counts` is
      # passed in rather than re-read inside the reader.
      "came" => %{
        "count" => Autogenesis.Attendance.count(build, counts),
        # Counts stay, names go — the gate's own rule, and the one place this
        # surface could leak something the event itself would not show.
        "names" => if(named?, do: Autogenesis.Attendance.names(build), else: nil)
      }
    }
    # MULTIDAY-PLAN §2: "range_label" – "Fri, Oct 3 – Sun, Oct 5" – for an
    # event that ran several days; absent on one day, where the client
    # formats "when" as it always has.
    |> put_range_label(build)
  rescue
    _ -> nil
  end

  def memory(_, _), do: nil

  @doc """
  EVERY PICTURE THIS PERSON HAS, NEWEST FIRST — the album across events.

  The wall answers "which nights do I have". This answers "where is that
  photograph, I do not remember whose night it was". Same reads and the same
  gate as one memory, pivoted: `Memories.album_items/2` per event, merged.

  `builds` is supplied by the caller, exactly as `wall_art/1` takes its list,
  so the authorization decision stays at the door where the socket's identity
  is — this module composes, it does not decide who may see an event.

  ## The four decisions

  NEWEST FIRST, where every per-event read in this codebase is oldest first.
  That is not an inconsistency to tidy: a tile takes the FIRST picture and a
  face that changes on every upload is not a face, while this surface exists
  to find the thing you just took. Stated here so nobody straightens it later.

  SORTED ON THE PLATFORM'S OWN STAMP, never the page-named `at`. `at` is a
  field the page chose, written in a format the page decides, so it is right
  for display and wrong for anything computed — the rule the round slicing and
  `ArchiveActivity` both already run on. A row the platform cannot date falls
  back to the EVENT'S OWN DAY, which is also a platform fact: a picture from
  Taco Night belongs where Taco Night is, and dropping it would hide exactly
  what somebody opened this to find. Only when there is no day either does it
  fall to the event's creation, and then to the epoch.

  OFFSET PAGING RATHER THAN A CURSOR. A camera roll goes up in one batch, so a
  dozen rows share a second and a cursor on the stamp needs a tiebreak triple
  before it is stable. There is no index to seek into — the list is recomposed
  per request either way — so an offset is the same work and cannot skip a
  row. `total` falls out of the merge for free, which is what lets the surface
  say how much there is.

  HEARTS AND THE PIN, read for the PAGE rather than the fan-out (owner, Sep 16
  2026 — this used to leave both to the memory, and a picture that has a heart
  in one place and none in another reads as broken). Likes cost two queries
  per page however many events it spans (`MemoryLikes.read_many/2`); the pin
  and `can_pin` ride the per-event map the page already carries.

  ## Cost

  One AST decode and one state read per event, which is the same fan-out shape
  `wall_art/1` already does on this very screen. It is a tap-to-open surface,
  never a paint path. If it ever hurts, the fix is a platform media index
  rather than a cache with an invalidation question nobody will get right.
  """
  def album(builds, viewer_id, opts \\ [])

  def album(builds, viewer_id, opts) when is_list(builds) do
    key = viewer_key(viewer_id)
    limit = opts |> Keyword.get(:limit, @album_page) |> album_clamp()
    offset = opts |> Keyword.get(:offset, 0) |> album_offset()

    all =
      builds
      |> Enum.flat_map(fn build ->
        items = Autogenesis.Memories.album_items(build, key)
        # Who added each one, by THAT event's guest-list rule.
        people = Autogenesis.MediaPeople.people(build, items, key)
        Enum.map(items, &album_entry(&1, build, people))
      end)
      |> Enum.sort_by(& &1.at, {:desc, DateTime})

    total = length(all)
    page = all |> Enum.drop(offset) |> Enum.take(limit)

    # HEARTS ON THE PAGE, NOT THE FAN-OUT. Likes are read for the events this
    # page actually shows, in two queries however many that is — so the album
    # carries the same heart the memory does without a query per event.
    {like_counts, mine} =
      page
      |> Enum.map(&Map.get(&1.build, :id))
      |> Autogenesis.MemoryLikes.read_many(key)

    %{
      "items" => Enum.map(page, &album_liked(&1.item, like_counts, mine)),
      "events" => album_events(page, viewer_id),
      "total" => total,
      "more" => offset + length(page) < total
    }
  rescue
    _ -> %{"items" => [], "events" => %{}, "total" => 0, "more" => false}
  end

  def album(_builds, _viewer_id, _opts), do: %{"items" => [], "events" => %{}, "total" => 0, "more" => false}

  defp album_liked(item, counts, mine) do
    case item["id"] do
      ref when is_binary(ref) ->
        k = {item["build_id"], ref}
        Map.merge(item, %{"likes" => Map.get(counts, k, 0), "liked" => MapSet.member?(mine, k)})

      _ ->
        Map.merge(item, %{"likes" => 0, "liked" => false})
    end
  end

  defp album_clamp(n) when is_integer(n) and n > 0, do: min(n, @album_max)
  defp album_clamp(_), do: @album_page

  defp album_offset(n) when is_integer(n) and n > 0, do: n
  defp album_offset(_), do: 0

  # `by` is who added it, drawn as a small avatar (owner, Sep 19 2026), and
  # only where that event lets this viewer see who was there
  # (`Autogenesis.MediaPeople`); the raw `created_by` never leaves. `on` is the
  # platform's stamp normalized, and is nil when there was none — the client
  # then falls back to the event's own day rather than being handed a guess
  # dressed as a fact.
  defp album_entry(item, build, people) do
    stamp = parse_stamp(item["stamped"])

    %{
      at: stamp || album_event_at(build),
      build: build,
      item:
        %{
          "url" => item["url"],
          "kind" => item["kind"],
          "poster" => item["poster"],
          "caption" => item["caption"],
          "at" => item["at"],
          "on" => stamp && DateTime.to_iso8601(stamp),
          "id" => item["id"],
          "build_id" => Map.get(build, :id)
        }
        |> Autogenesis.MediaPeople.put_by(item, people)
    }
  end

  # MIDDAY, not midnight: the day is all the platform knows, and putting an
  # undatable picture in the middle of its own day keeps it inside that day
  # whichever way a reader's clock leans.
  defp album_event_at(build) do
    case memory_day(build) do
      d when is_binary(d) and d != "" -> parse_stamp(d <> "T12:00:00Z") || album_created_at(build)
      _ -> album_created_at(build)
    end
  end

  defp album_created_at(build) do
    case Map.get(build, :inserted_at) do
      %DateTime{} = dt -> dt
      %NaiveDateTime{} = ndt -> DateTime.from_naive!(ndt, "Etc/UTC")
      _ -> @album_epoch
    end
  rescue
    _ -> @album_epoch
  end

  # Only the events actually on this page, so a person with three hundred
  # nights does not carry three hundred titles to draw a screenful.
  defp album_events(page, viewer_id) do
    page
    |> Enum.map(& &1.build)
    |> Enum.uniq_by(&Map.get(&1, :id))
    |> Map.new(fn b ->
      {to_string(Map.get(b, :id)),
       %{
         "title" => Map.get(b, :title),
         "icon" => Map.get(b, :icon),
         "when" => memory_day(b),
         "can_open" => can_open?(b, viewer_id),
         # The cover pin, from the album as well as the memory: a host who
         # finds the picture here should not have to go and find it again.
         "pin" => Map.get(b, :memory_pin),
         "can_pin" => can_pin?(b, viewer_id)
       }
       |> put_range_label(b)}
    end)
  end

  # A member always can. So does anyone at all on an anyone-with-the-link
  # event — the door is open to strangers, so it is certainly open to somebody
  # who was there. (This was the public rung's alone while the link was a
  # secret; ADDRESS-PLAN made the link an address.)
  defp can_open?(build, viewer_id) do
    Map.get(build, :visibility) == "link" or
      (is_integer(viewer_id) and Autogenesis.Sandbox.member?(Map.get(build, :id), viewer_id))
  rescue
    _ -> false
  end

  # Each archived round as the wall needs it: which round, when it closed, and
  # how many were there.
  #
  # COUNTS ONLY, deliberately. Per-round NAMES exist — `Epochs.history/5`
  # returns them — but they need the roster read the event page's own "Past
  # rounds" sheet already does, behind the same gate, one tap from here. A
  # second copy of that read living in the archive is how two surfaces come to
  # disagree about who was at a round, and it would save exactly one tap.
  #
  # `full?: false` is what asks for the cheap half, so a wall of twelve rounds
  # does not drag twelve rounds of page state back with it.
  defp rounds(_build, false), do: []

  defp rounds(build, true) do
    Map.get(build, :id)
    |> Autogenesis.Epochs.history(%{}, false)
    |> Enum.map(fn
      # ROUND-DAY-PLAN: a round that did not happen stays in the memory as a
      # line saying so – the day, why, and the host's note. No count.
      %{"off" => kind} = r when is_binary(kind) ->
        %{"round" => nil, "date" => r["date"], "off" => kind, "note" => r["note"]}

      r ->
        %{"round" => r["round"], "date" => r["date"], "count" => r["headcount"]}
    end)
  rescue
    _ -> []
  end

  # The media, oldest first, as the pointer declares them AND as the approval
  # gate admits them for this viewer — `items_for/2` rather than `items/1`,
  # because this is an album handed to one person and not a platform read.
  # `created_by` is
  # dropped on the way out: it is an identity, the view does not draw it, and
  # a payload that carries one invites somebody to.
  #
  # `id` STAYS, and it is the one identity here that is not a person: it is the
  # page's own row id, which is what a like keys on (MEMORIES §2). A picture
  # the platform cannot identify ships with a nil id and the client draws no
  # heart on it — no key, no like, rather than a key that will not survive the
  # next edit.
  defp media(build, viewer_key, epochs?, like_counts, mine) do
    windows = if epochs?, do: round_windows(build), else: []
    span = if Autogenesis.Occurrence.multi_day?(build), do: Autogenesis.Occurrence.span(build)
    items = Autogenesis.Memories.items_for(build, viewer_key)
    # Who added each one – the drop's rule (`Autogenesis.MediaPeople`).
    people = Autogenesis.MediaPeople.people(build, items, viewer_key)

    items
    |> Enum.map(fn item ->
      ref = item["id"]

      item
      |> Map.take(["url", "kind", "poster", "caption", "at", "id"])
      |> Autogenesis.MediaPeople.put_by(item, people)
      |> Map.merge(%{
        "likes" => (is_binary(ref) && Map.get(like_counts, ref, 0)) || 0,
        "liked" => is_binary(ref) and MapSet.member?(mine, ref)
      })
      |> with_round(item["stamped"], windows)
      |> with_day(build, item["stamped"], span)
    end)
  rescue
    _ -> []
  end

  # DAYS-AND-SLOTS-PLAN §A3 — A SEVERAL-DAY EVENT'S PICTURES, BY DAY.
  #
  # Filed under the day it was ADDED, on the event's own clock – the
  # platform's stamp, the one thing about a picture this reads. Nothing in the
  # file is (the metadata, capture date included, goes at upload, UX-AUDIT-4
  # L2). Added before the first day files under day 1 (a picture put up ahead
  # of the trip belongs with its start); after the last day, "after" – the
  # pictures everybody drops the week after, together at the end. A row with
  # no stamp gets no day, the rounds' rule: a missing label beats a wrong one.
  defp with_day(item, _build, _stamped, nil), do: item

  defp with_day(item, build, stamped, span) do
    case media_day(build, stamped, span) do
      nil -> item
      day -> Map.put(item, "day", day)
    end
  end

  @doc """
  DAYS-AND-SLOTS-PLAN §A3: which day of `span` (`{first, last}`) a picture
  stamped `stamped` belongs to – 1..n, "after", or nil when it has no stamp.
  """
  def media_day(build, stamped, {%Date{} = first, %Date{} = last}) do
    case parse_stamp(stamped) do
      %DateTime{} = at ->
        day = build |> Autogenesis.OwnerClock.to_local(at) |> NaiveDateTime.to_date()

        cond do
          Date.compare(day, last) == :gt -> "after"
          Date.compare(day, first) == :lt -> 1
          true -> Date.diff(day, first) + 1
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def media_day(_build, _stamped, _span), do: nil

  # The headers: "Day 2 · Sat 4" for each day, then "Afterwards". nil on one day.
  defp memory_days(build) do
    case Autogenesis.PerDay.payload(build) do
      [] ->
        nil

      days ->
        Enum.map(days, &%{"day" => &1["n"], "label" => "Day #{&1["n"]} · #{&1["label"]}"}) ++
          [%{"day" => "after", "label" => "Afterwards"}]
    end
  rescue
    _ -> nil
  end

  # THE HOSTS, and nobody else. `can_pin` gates a control on a SHARED face:
  # the cover is per EVENT rather than per viewer, so a guest changing it would
  # be changing what everybody sees. Co-hosts count — `Sandbox.host?/2` is the
  # same door every other host-only act on this event goes through, and a
  # second definition of "host" living in the archive is how two surfaces come
  # to disagree about who runs an event.
  defp can_pin?(build, viewer_id) do
    is_integer(viewer_id) and Autogenesis.Sandbox.host?(build, viewer_id)
  rescue
    _ -> false
  end

  # A RECURRING EVENT IS ONE TILE WITH ROUNDS INSIDE IT (MEMORIES-PLAN §5).
  #
  # The rounds are what a weekly hangout actually remembers — twelve Thursdays,
  # not one blur — and the only thing standing between the photographs and that
  # reading is which round each one belongs to. Media is durable rather than
  # epochal by platform rule, so the rows are one pile and the slicing happens
  # here, against the platform's own `created_at` and the rollover moments.
  #
  # Empty for an event with no epochs block, which is most of them, and the
  # per-item work then costs one `nil` check.
  defp round_windows(build) do
    Autogenesis.Epochs.windows(Map.get(build, :id))
  rescue
    _ -> []
  end

  defp has_rounds?(build) do
    Autogenesis.Epochs.has_rounds?(build)
  rescue
    _ -> false
  end

  defp with_round(item, _stamped, []), do: item

  defp with_round(item, stamped, windows) do
    case Autogenesis.Epochs.round_at(windows, parse_stamp(stamped)) do
      %{"round" => n} = w when is_integer(n) ->
        Map.merge(item, %{"round" => n, "round_date" => w["date"]})

      # A row the platform cannot date gets NO round rather than the nearest
      # one. A missing label beats a wrong one: nobody is confused by a
      # photograph that does not say which Thursday it was, and everybody is
      # by one that says the wrong Thursday.
      _ ->
        item
    end
  end

  defp parse_stamp(s) when is_binary(s) and s != "" do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} ->
        dt

      _ ->
        case NaiveDateTime.from_iso8601(s) do
          {:ok, ndt} -> DateTime.from_naive!(ndt, "Etc/UTC")
          _ -> nil
        end
    end
  rescue
    _ -> nil
  end

  defp parse_stamp(_), do: nil

  # The day it happened: a dated event's own day, a finished series' last
  # meeting, and a RUNNING series' most recent closed round (MEMORIES-PLAN §5,
  # owner Sep 16 2026: a series is in memories from its first closed round,
  # while it is still on the rail). `last_occurrence/1` is not that answer for
  # a running series — it reads the declared END, which is still ahead, and is
  # nil for a series that runs until somebody calls it off.
  #
  # Public since Sep 17 2026: the person card's "events together" dates its
  # tiles with this same answer, so a tile and the memory it opens agree.
  @doc false
  def memory_day(build) do
    case Map.get(build, :lifecycle) do
      "dated" ->
        Map.get(build, :lifecycle_param)

      "recurring" ->
        if Autogenesis.Occurrence.ended?(build) do
          case Autogenesis.Occurrence.last_occurrence(build) do
            %Date{} = d -> Date.to_iso8601(d)
            _ -> nil
          end
        else
          Autogenesis.Sandbox.Store.get_raw(Map.get(build, :id), "epochs_index", %{})
          |> Autogenesis.Epochs.closed_rounds()
          |> Map.get("date")
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc """
  The memory's label as a range – `Occurrence.range_words/2`, "Fri, Oct 3 –
  Sun, Oct 5" – for a dated event that ran several days; nil otherwise, and
  the client keeps formatting `"when"` (the first day, as ever) itself.
  """
  def range_label(build) do
    if Autogenesis.Occurrence.multi_day?(build), do: Autogenesis.Occurrence.range_words(build), else: nil
  rescue
    _ -> nil
  end

  # The album's per-event map carries the label only when there is one, so a
  # one-day event's entry is exactly what it was.
  defp put_range_label(map, build) do
    case range_label(build) do
      label when is_binary(label) -> Map.put(map, "range_label", label)
      _ -> map
    end
  end

  defp viewer_key(id) when is_integer(id), do: Integer.to_string(id)
  defp viewer_key(id) when is_binary(id), do: id
  defp viewer_key(_), do: nil

  @doc """
  One event's tile: `%{"card" => svg}` or `%{"photo" => url}`, always with the
  occasion's own `accent` / `ink` / `surface` so the tile — and the emoji
  fallback inside it — wears the event rather than the viewer's theme.

  `nil` only when the event has no theme to read at all, which no real build
  reaches; every other shape degrades to colours plus the emoji.
  """
  def art(build) when is_map(build) do
    theme = ShareCard.theme_of(build)
    roles = Motif.Palette.resolve(theme)

    base = %{
      "accent" => roles["accent"],
      "ink" => roles["ink"],
      "surface" => roles["surface"]
    }

    face = face(build, theme)

    base =
      case face do
        nil -> base
        {key, value} -> Map.put(base, key, value)
      end

    # NOT OVER A PHOTOGRAPH, and the test has to be made HERE. `display_for/2`
    # refuses when the MOTIF is a photograph, which is a different question
    # from the one this tile answers: the face comes from the cover precedence
    # (a memory photo, then the host's cover) and can be a picture while
    # `motif_variant` still says "gradient" — and then the glyph is drawn
    # across somebody's snap in a colour chosen for artwork the tile is not
    # wearing. Both this comment and the client's used to claim it could not
    # happen; now the code says it.
    case face do
      # A PHOTO'S SHAPE (owner, Sep 27 2026): the home card and the opening
      # screen draw it at the same shape the event page does
      # (`Motif.cover_aspect/1`). A drawing keeps its own composed card.
      {"photo", url} ->
        base = Map.put(base, "aspect", Motif.cover_aspect(build))

        # Light or dark (COVER-PLAN §3), when the face IS the cover and a
        # host's app has read it: the opening screen uses it rather than
        # reading the picture again.
        base =
          case url == Motif.cover_for(build) && Autogenesis.CoverTone.tone_for(build) do
            tone when is_binary(tone) -> Map.put(base, "tone", tone)
            _ -> base
          end

        # Tinted in the event's colours (COVER-PLAN §5), when the face IS the
        # cover – a memory photo is not the host's cover to tint.
        base =
          case url == Motif.cover_for(build) && Autogenesis.CoverTint.colours(theme) do
            %{} = tint -> Map.put(base, "tint", tint)
            _ -> base
          end

        # The cover's point, when the face IS the cover (a memory photo has none).
        case {url == Motif.cover_for(build), Autogenesis.CoverFocus.for_build(build)} do
          {true, %{} = focus} -> Map.put(base, "focus", focus)
          _ -> base
        end

      _ ->
        case glyph(build, theme) do
          nil -> base
          display -> Map.put(base, "display", display)
        end
    end
  rescue
    _ -> nil
  end

  def art(_), do: nil

  @doc """
  THE EVENT'S DRAWING ALONE, for the loading screen a person sees while an
  event opens on the web (owner, Sep 25 2026: "when going into an event, i
  just want that specific events artwork"). The same composed card `art/1`
  gives the rail and the memories wall, so the loading screen, the home card
  and the wall are one drawing – but WITHOUT the photo precedence: a memory
  photo is not the loading screen's to show a stranger holding the link, and
  the host's cover rides the splash as its own picture already. nil when the
  host chose no drawing.
  """
  def card_svg(build) when is_map(build) do
    if Motif.variant_for(build) == "none" do
      nil
    else
      case composed(build, ShareCard.theme_of(build)) do
        {"card", svg} -> svg
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  def card_svg(_), do: nil

  # THE EVENT'S OWN WORD, on its own tile.
  #
  # `motif_display` is the short string a host types onto their artwork — "40th",
  # an initial, one word. It is drawn on the masthead and on the share card, and
  # it was the one surface it never reached, so a host who wrote "40th" saw it
  # everywhere except in their own memories. That is an inconsistency rather
  # than a new feature, which is why it lands here without a decision to make.
  #
  # `display_for/2` already refuses over a photograph — the platform can promise
  # a glyph's legibility against a colour IT chose and not against somebody's
  # holiday snap — so a tile wearing a picture gets nothing, correctly.
  #
  # Sent as the DECLARATION rather than drawn into the SVG: the client renders
  # the string with the platform's own font stack, exactly as the masthead does,
  # and the artwork itself still contains no text. See Motif.Display's "Never".
  defp glyph(build, theme) do
    with %{} = raw <- Map.get(build, :motif),
         {:ok, spec} <- Motif.parse(raw),
         %{} = display <- Motif.display_for(spec, build) do
      Map.put(display, "color", Motif.Palette.resolve(theme)[display["role"]] || nil)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # WHAT FILLS THE TILE — the six-link cover precedence, MEMORIES-PLAN §4:
  #
  #     host pin -> top-liked -> first photo -> cover_image -> motif -> emoji
  #
  # Only the first is a choice. The other five are automatic, so a host who
  # never opens it still gets a good face.
  #
  # THIS REORDERS WHAT SHIPPED ON Sep 9, and the pin is the reason. Until now
  # the memory photo sat BELOW `cover_image`, on the argument that the host's
  # own picture is their deliberate pick — which was right when the tile had no
  # other way to hear from the host. The pin is that way now, so `cover_image`
  # no longer has to carry a decision it was never asked to make: it is the
  # picture chosen to ADVERTISE the occasion, and on a wall of things that
  # already happened a photograph from the night beats a poster of it. A host
  # who wants the poster back pins nothing and clears the photos, or pins the
  # picture they mean.
  #
  # `variant == "none"` is the host putting the ARTWORK away, so it suppresses
  # the motif link and nothing above it. A photograph is not artwork, and an
  # event with pictures and the motif switched off should show its pictures.
  defp face(build, theme) do
    pic = memory_face(build)
    cover = Motif.cover_for(build)

    cond do
      is_binary(pic) and pic != "" -> {"photo", pic}
      is_binary(cover) and cover != "" -> {"photo", cover}
      Motif.variant_for(build) == "none" -> nil
      true -> composed(build, theme)
    end
  end

  # LINKS ONE TO THREE, which all read the same list and therefore inherit the
  # same refusal: `tile_items/1` is EMPTY when the page scopes its own media,
  # because a tile is composed per EVENT and cannot answer a per-row gate.
  # Stating that once is the point of reading through it rather than three
  # times.
  #
  # The likes query is skipped when there is nothing to rank — no pictures, one
  # picture, or a pin that already resolved. What remains is one indexed count
  # per tile, against a per-tile cost that already includes decoding the AST and
  # reading the store.
  #
  # FACTS-HANDOFF §1 ADDED ONE READ HERE and it is worth saying so rather than
  # letting the note above quietly stop being true: an event with no declared
  # pointer used to return from `tile_items/1` on the decode alone, and a
  # gathering, trip or day_of now reads the platform's own media collection as
  # well. One indexed query per tile, inside the budget this paragraph already
  # describes — and it is what puts the night itself on the wall for the 80 of
  # 84 occasions that never declared a gallery.
  defp memory_face(build) do
    case Autogenesis.Memories.tile_items(build) do
      [] ->
        nil

      items ->
        case url_for(items, Map.get(build, :memory_pin)) do
          url when is_binary(url) -> url
          _ -> ranked_face(build, items)
        end
    end
  rescue
    _ -> nil
  end

  defp ranked_face(_build, [only]), do: only["url"]

  defp ranked_face(build, items) do
    refs = Enum.map(items, & &1["id"])
    counts = Autogenesis.MemoryLikes.counts(Map.get(build, :id))

    case url_for(items, Autogenesis.MemoryLikes.top(refs, counts)) do
      url when is_binary(url) -> url
      # THE FIRST PICTURE, oldest first — and oldest rather than newest because
      # a face that changes every time somebody uploads is not a face.
      _ -> List.first(items)["url"]
    end
  end

  # A pin or a winner that no longer resolves is not an error; it is a picture
  # somebody deleted, and the next link takes over.
  defp url_for(_items, ref) when not is_binary(ref), do: nil

  defp url_for(items, ref) do
    Enum.find_value(items, fn i -> if i["id"] == ref, do: i["url"] end)
  end

  # `subject` rather than the event's own variant, for the reason the gallery
  # gives: the variant is a choice about how loud somebody's PAGE is, and at
  # thumbnail size a ground clamped to 0.10 is a blank rectangle. What the
  # host chose still governs every surface they actually look at.
  defp composed(build, theme) do
    with %{} = raw <- Map.get(build, :motif),
         {:ok, spec} <- Motif.parse(raw),
         svg when is_binary(svg) <-
           Motif.render(spec, theme, :card, @card_w, @card_h, "subject") do
      {"card", svg}
    else
      _ -> nil
    end
  end

  # ══ who has added something ═══════════════════════════════════════════════

  @doc """
  The account ids that have put something on this page since `since`.

  Best-effort by construction: a store that cannot be read and a row that
  cannot be dated both count as nothing, so the caller asks somebody who may
  already have contributed rather than staying silent on somebody who has not.
  """
  def contributors(build_id, %Date{} = since) when is_integer(build_id) do
    MapSet.union(collection_authors(build_id, since), state_authors(build_id, since))
  rescue
    _ -> MapSet.new()
  end

  def contributors(_, _), do: MapSet.new()

  defp collection_authors(build_id, since) do
    cutoff = NaiveDateTime.new!(since, ~T[00:00:00])

    from(r in CollectionRecord,
      where:
        r.build_id == ^build_id and not is_nil(r.created_by) and r.inserted_at >= ^cutoff,
      select: r.created_by,
      distinct: true
    )
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # The page's own state. Rows live in TOP-LEVEL arrays by doctrine, so this
  # walks one level and no further — a nested map is a record, not a list of
  # them, and descending would start reading the page's shape rather than its
  # rows.
  defp state_authors(build_id, since) do
    build_id
    |> Sandbox.Store.get_raw("app_state", nil)
    |> case do
      %{} = state -> state
      _ -> %{}
    end
    |> Map.values()
    |> Enum.filter(&is_list/1)
    |> Enum.flat_map(& &1)
    |> Enum.reduce(MapSet.new(), fn row, acc ->
      with %{} = row <- row,
           author when is_integer(author) <- author_id(Map.get(row, "created_by")),
           true <- since?(Map.get(row, "created_at"), since) do
        MapSet.put(acc, author)
      else
        _ -> acc
      end
    end)
  rescue
    _ -> MapSet.new()
  end

  defp author_id(id) when is_integer(id), do: id

  defp author_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp author_id(_), do: nil

  defp since?(stamp, since) when is_binary(stamp) do
    case Date.from_iso8601(String.slice(stamp, 0, 10)) do
      {:ok, d} -> Date.compare(d, since) != :lt
      _ -> false
    end
  end

  defp since?(_, _), do: false
end
