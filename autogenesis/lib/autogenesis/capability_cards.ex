defmodule Autogenesis.CapabilityCards do
  @moduledoc """
  The CURATED, user-facing phrasing of what this platform can do — the bridge
  between the capability registry (component/action/topic names) and a
  non-technical person who doesn't know what to ask for.

  One source, two consumers:

    * the Edit Mode "Ideas" menu (`for_build/1`) — browsable cards; tapping
      one prefills the edit prompt (fill, don't submit — it teaches prompting)
    * the runtime assistant (`assistant_summary/0`) — so "can this app do X?"
      gets a real answer instead of "I don't see it on this page"

  RULES FOR CARDS:
    * `title` is an OUTCOME a person wants, never a component name.
    * `prompt` is a complete, working evolve request (the user may edit it).
    * `capability` names the registry entry that backs the card
      ({:component, "Guestbook"} | {:action, "export_data"} |
       {:topic, "weather"} | {:platform, "..."}). 
    * `requires_collections: true` shows a card only when the build has
      collection data.
  """

  @cards [
    # ── FOR THE EVENT ───────────────────────────────────────────────────
    # The mechanics axis first (PIVOT-PLAN): what an organizer reaches for
    # when the event is missing a piece of the plan. Each maps to a platform
    # primitive or component that already exists.
    %{
      id: "bring_list",
      capability: {:action, "array_push"},
      category: "For the event",
      icon: "🥧",
      title: "A bring list guests can claim",
      blurb: "One person per item, no double-ups – and a 'still needed' list.",
      prompt:
        "Add a bring list: items we still need, and guests claim one each (one per item, no duplicates), with a 'still needed' count."
    },
    %{
      id: "rsvp_plus_ones",
      capability: {:component, "Rsvp"},
      category: "For the event",
      icon: "✅",
      title: "RSVP with plus-ones and a headcount",
      blurb: "Going / maybe / can't, plus-ones, a live headcount – and the host can close answers or nudge who hasn't replied.",
      prompt:
        "Add the Rsvp component near the top: going / maybe / can't with a plus-ones count per person and the live headcount."
    },
    %{
      id: "waitlist_cap",
      capability: {:component, "Waitlist"},
      category: "For the event",
      icon: "🎟️",
      title: "Cap the spots with a waitlist",
      blurb: "When the spots run out, the next person joins a waitlist and moves up automatically.",
      prompt: "Cap the number of spots and put anyone past the cap on a waitlist that moves up automatically."
    },
    %{
      id: "settle_up",
      capability: {:component, "Settlement"},
      category: "For the event",
      icon: "💸",
      title: "Split the cost and settle up",
      blurb: "Who paid what, who owes whom, settled in the fewest transfers.",
      prompt:
        "Add expenses people paid and a settle-up that shows who owes whom, with a 'mark paid' for each transfer."
    },
    %{
      id: "date_poll",
      capability: {:component, "DatePoll"},
      category: "For the event",
      icon: "📅",
      title: "Let guests vote on the date",
      blurb: "Candidate dates, one vote each per date, and you lock it in.",
      prompt: "Add a date poll with a few candidate dates so guests can vote, and let me lock one in."
    },
    %{
      id: "slot_poll",
      capability: {:component, "AvailabilityGrid"},
      category: "For the event",
      icon: "🗓️",
      title: "Let everyone mark when they're free",
      blurb: "A grid of days and times, everyone marks theirs, and you lock the slot in.",
      prompt:
        "Add an availability grid over the candidate days and times so everyone can mark when they're free, and let me settle the repeating slot."
    },
    %{
      id: "next_up",
      capability: {:component, "NextUp"},
      category: "For the event",
      icon: "🔁",
      title: "The next one, always visible",
      blurb: "For a series: the next date with a countdown, the time and place, and one tap for you to move it.",
      # Walk, Journey 16: "Lead the first screen" put it above the opening
      # banner, which stopped being the page's opening.
      prompt: "Add a NextUp block titled 'Next up' right after the page's opening banner, so everyone sees when the next one is."
    },
    %{
      id: "questions_box",
      capability: {:component, "QABox"},
      category: "For the event",
      icon: "❓",
      title: "A place for questions",
      blurb: "Guests ask on the page, you answer once, everyone sees it – instead of the same question three times in the chat.",
      prompt: "Add a Q&A box where guests can ask questions and I answer them inline."
    },
    %{
      id: "day_of",
      capability: {:component, "Agenda"},
      category: "For the event",
      icon: "🗓️",
      title: "A day-of schedule",
      blurb: "What happens when, so nobody asks in the group chat.",
      prompt: "Add a day-of schedule: the timeline of what happens when, editable by me."
    },
    %{
      id: "scoreboard",
      capability: {:component, "Leaderboard"},
      category: "For the event",
      icon: "🏆",
      title: "A scoreboard or bracket",
      blurb: "Scores, a leaderboard, or a bracket – live on every device.",
      prompt: "Add a scoreboard with a leaderboard that updates live as scores are entered."
    },
    %{
      id: "goal_bar",
      capability: {:component, "ProgressBar"},
      category: "For the event",
      icon: "🎯",
      title: "Progress toward a goal",
      blurb: "A bar toward the target, pledges that move it, and a celebration at the line.",
      prompt: "Add a goal with a progress bar, let people add pledges that move it, and celebrate when we hit it."
    },
    %{
      id: "photo_wall",
      capability: {:component, "PhotoGallery"},
      category: "For the event",
      icon: "📸",
      title: "A photo wall for after",
      blurb: "Everyone drops their photos in one place.",
      # OCCASION-PLAN §1/§4: the prompt names the SECTION ROLE so the block
      # this card adds is a declared `memories` section rather than one the
      # platform has to infer — and so the rule that proposed this card can
      # tell it has been acted on.
      prompt:
        "Add a photo wall in its own Section with \"role\": \"memories\", where anyone who came can post a photo with a caption and react to other people's."
    },
    # UX-AUDIT-5 L2 (owner, Sep 19 2026): "A reminder to everyone before it
    # starts" is gone. The platform already sends "is tomorrow" and "is
    # today" on every dated event, in words the host edits, so the card sold
    # the host what they had and its result was every guest reminded twice.
    # A host who wants one more message sends it themselves.

    # ── PEOPLE ──────────────────────────────────────────────────────────
    %{
      id: "notify_someone",
      capability: {:action, "notify"},
      category: "People",
      icon: "🔔",
      title: "Notify someone when something happens",
      blurb: "A message lands on their device when a status changes or something is added.",
      prompt: "Notify me whenever someone adds a new entry.",
      requires_collections: true
    },
    %{
      id: "guestbook",
      capability: {:component, "Guestbook"},
      category: "People",
      icon: "📖",
      title: "A guestbook friends can sign",
      blurb: "Visitors leave you short notes, signed with their name.",
      prompt: "Add a guestbook where visitors can leave me a note."
    },
    %{
      id: "reactions",
      capability: {:component, "ReactionBar"},
      category: "People",
      icon: "🔥",
      title: "Let people react to things",
      blurb: "Tappable emoji reactions with live counts on any list of items.",
      prompt: "Let people react to each item with emoji, and show the counts.",
      requires_collections: true
    },

    # ── AUTOMATION ──────────────────────────────────────────────────────
    %{
      id: "reminders",
      capability: {:platform, "due_triggers"},
      category: "Automation",
      icon: "⏰",
      title: "Reminders before things are due",
      blurb: "The app messages you ahead of a due date – even when it's closed.",
      prompt: "Remind me the day before anything here is due.",
      requires_collections: true
    },
    %{
      id: "scheduled",
      capability: {:platform, "scheduled_actions"},
      category: "Automation",
      icon: "🌅",
      title: "Something happens every day automatically",
      blurb: "A daily reset, a weekly summary, an automatic log – no one has to tap anything.",
      prompt: "Every Sunday night, automatically reset the weekly checklist."
    },
    %{
      id: "threshold_alert",
      capability: {:platform, "triggers"},
      category: "Automation",
      icon: "📉",
      title: "An alert when a number crosses a line",
      blurb: "Low stock, over budget, goal reached – the event tells you the moment it happens.",
      prompt: "Alert me when the total goes over my budget."
    },

    # ── MEDIA ───────────────────────────────────────────────────────────
    %{
      id: "song_of_the_moment",
      capability: {:component, "MediaCard"},
      category: "Media",
      icon: "🎵",
      title: "The song you have on repeat",
      blurb: "Paste a Spotify or Apple Music link – cover art, artist and a preview appear on their own.",
      prompt: "Add a \"song of the moment\" section I can drop a Spotify link into."
    },
    %{
      id: "event_playlist",
      capability: {:component, "MediaCard"},
      category: "Media",
      icon: "🎶",
      title: "The playlist for the night",
      blurb: "Paste a Spotify or Apple Music playlist – guests can play it or open it in their app.",
      prompt: "Add our playlist to the page – I'll paste a Spotify link."
    },
    %{
      id: "must_watch",
      capability: {:component, "MediaCard"},
      category: "Media",
      icon: "📺",
      title: "A video worth watching",
      blurb: "Drop a YouTube link and it plays right on the page.",
      prompt: "Add a \"must watch\" section where I can paste a YouTube link."
    },

    # ── LIVE DATA ───────────────────────────────────────────────────────
    %{
      id: "weather",
      capability: {:topic, "weather"},
      category: "Live data",
      icon: "⛅",
      title: "Live weather, wherever the viewer is",
      blurb: "Current conditions and a forecast that updates on its own.",
      prompt: "Add the local weather with a 7-day forecast."
    },
    %{
      id: "sports",
      capability: {:topic, "sports"},
      category: "Live data",
      icon: "🏟️",
      title: "Live scores for your team or league",
      blurb: "Real games, live-updating scores, upcoming fixtures.",
      prompt: "Add live scores for my favorite team."
    },
    %{
      id: "news_feed",
      capability: {:topic, "feed"},
      category: "Live data",
      icon: "📰",
      title: "New posts from a site, channel, or subreddit",
      blurb: "YouTube channels, blogs, subreddits, podcasts – fresh items as they publish.",
      prompt: "Show the latest videos from my favorite YouTube channel."
    },
    %{
      id: "track_website",
      capability: {:topic, "web_extract"},
      category: "Live data",
      icon: "🔎",
      title: "Track anything on a website",
      blurb: "Prices, listings, schedules, leaderboards – pulled from a page and kept fresh.",
      prompt: "Track the upcoming launches listed on rocketlaunch.live and alert me when a new one appears."
    },
    %{
      id: "markets",
      capability: {:topic, "markets"},
      category: "Live data",
      icon: "📈",
      title: "Live stock or crypto prices",
      blurb: "A watchlist with live quotes and a price history chart.",
      prompt: "Add a watchlist with live prices for a few stocks I follow."
    },

    # ── CAMERA & INPUT ──────────────────────────────────────────────────
    %{
      id: "barcode",
      capability: {:component, "BarcodeScanner"},
      category: "Camera & input",
      icon: "📷",
      title: "Scan barcodes or QR codes",
      blurb: "Point the camera at a code to check things in or look them up.",
      prompt: "Let me scan an item's barcode to add it to the list."
    },
    %{
      id: "receipt_scan",
      capability: {:action, "ai_extract"},
      category: "Camera & input",
      icon: "🧾",
      title: "Snap a photo and the fields fill themselves",
      blurb: "A receipt, a business card, a label – the event reads it for you.",
      prompt: "Let me snap a photo of a receipt and have the amount, store, and date fill in automatically."
    },
    %{
      id: "voice_notes",
      capability: {:component, "VoiceRecorder"},
      category: "Camera & input",
      icon: "🎙️",
      title: "Record voice notes",
      blurb: "Tap to record; everyone at the event can play them back.",
      prompt: "Let us record short voice notes and play them back."
    },
    %{
      id: "signature",
      capability: {:component, "SignaturePad"},
      category: "Camera & input",
      icon: "✍️",
      title: "Collect a real signature",
      blurb: "Sign with a finger – for waivers, deliveries, sign-offs.",
      prompt: "Add a signature step so people can sign off on their entry."
    },
    %{
      id: "map_pick",
      capability: {:component, "Map"},
      category: "Camera & input",
      icon: "🗺️",
      title: "A real map with pins",
      blurb: "Show places on an interactive map, with directions built in.",
      prompt: "Show everything on a map with a pin for each place."
    },

    # ── DATA & DASHBOARDS ───────────────────────────────────────────────
    %{
      id: "dashboard",
      capability: {:component, "Chart"},
      category: "More data",
      icon: "📊",
      title: "Totals and a chart",
      blurb: "Totals, trends, and charts computed live from what's in the event.",
      prompt: "Add totals and a trend chart of the event's data.",
      requires_collections: true
    },
    %{
      id: "import_csv",
      capability: {:component, "FileInput"},
      category: "More data",
      icon: "📥",
      title: "Import a spreadsheet",
      blurb: "Bring existing data in from a CSV – no retyping.",
      prompt: "Let me import my existing spreadsheet into this event.",
      requires_collections: true
    },
    %{
      id: "export_csv",
      capability: {:action, "export_data"},
      category: "More data",
      icon: "📤",
      title: "Export everything to a spreadsheet",
      blurb: "One tap downloads your records as a CSV.",
      prompt: "Add an export button that downloads everything as a spreadsheet.",
      requires_collections: true
    },
    %{
      id: "calendar_view",
      capability: {:component, "Calendar"},
      category: "More data",
      icon: "📅",
      title: "See everything on a calendar",
      blurb: "Anything with a date, laid out by day – agenda or month view.",
      prompt: "Show my entries on a calendar by their date.",
      requires_collections: true
    },
    %{
      id: "kanban",
      capability: {:component, "Kanban"},
      category: "More data",
      icon: "🗂️",
      title: "A drag-and-drop board",
      blurb: "To do / doing / done columns – drag cards between them.",
      prompt: "Turn this into a board where I can drag items between stages.",
      requires_collections: true
    },

    %{
      id: "profile_song",
      capability: {:component, "AudioPlayer"},
      category: "Media",
      icon: "🎵",
      title: "A song on your page",
      blurb: "The classic: visitors hear what you're into right now.",
      prompt: "Add a song of the moment that I can upload or swap anytime."
    },
    %{
      id: "photo_gallery",
      capability: {:component, "PhotoGallery"},
      category: "Media",
      icon: "🖼️",
      title: "A photo wall",
      blurb: "A grid of your pictures; tap any to zoom.",
      prompt: "Add a photo gallery I can add pictures to."
    },

    # ── FUN ─────────────────────────────────────────────────────────────
    %{
      id: "spin_wheel",
      capability: {:component, "SpinWheel"},
      category: "Fun",
      icon: "🎡",
      title: "A decision wheel",
      blurb: "Spin to pick dinner, a chore, whose turn it is.",
      prompt: "Add a spin-the-wheel that picks one of our options at random."
    },
    %{
      id: "quiz",
      capability: {:component, "Quiz"},
      category: "Fun",
      icon: "🧠",
      title: "An AI-generated quiz",
      blurb: "Fresh questions on any topic, scored as you play.",
      prompt: "Add a quiz that generates new questions about the topic each time."
    },
    %{
      id: "poll",
      capability: {:component, "Poll"},
      category: "Fun",
      icon: "🗳️",
      title: "A quick poll",
      blurb: "Everyone votes once; results fill in live.",
      prompt: "Add a poll everyone at the event can vote on, one vote each."
    },
    %{
      id: "celebrate",
      capability: {:action, "celebrate"},
      category: "Fun",
      icon: "🎉",
      title: "Confetti at the right moments",
      blurb: "A burst of celebration when a goal or streak is hit.",
      prompt: "Celebrate with confetti whenever someone completes their goal."
    }
  ]

  # ====================================================================
  # WHICH OCCASIONS A CARD SUITS (owner, Sep 16 2026)
  # ====================================================================

  # ONE TABLE, not a key on 25 card literals, and that is deliberate: this is
  # the list the owner will adjust, and a list you adjust should be readable
  # in one screen. The cost of a side table is drift — a typo'd id or a
  # renamed archetype goes silent — so `capability_cards_test` asserts every
  # key is a real card and every value a real archetype.
  #
  # ABSENT MEANS UNIVERSAL, and most cards are absent. A guestbook, a poll, a
  # place for questions and a reminder suit any occasion, and pretending
  # otherwise would be inventing precision nobody asked for. Annotate a card
  # only when the occasion genuinely changes whether it is a good offer.
  #
  # RANKING, NOT FILTERING. A card listed for other occasions sinks; it is
  # never withheld. With the rail capped at 6 that is usually the same thing,
  # but it means a shape with few matches still fills its rail instead of
  # showing the host a short list because a table was incomplete.
  #
  # The five shapes: gathering | series | trip | day_of | decision.
  # See `Autogenesis.Archetype`.
  #
  # THE MONEY CARDS LOST THEIR SHAPE (UX-AUDIT-9, Sep 20 2026). `goal_bar`,
  # `dashboard` and `threshold_alert` were annotated for `drive` and nothing
  # else; with that shape gone they are UNANNOTATED rather than re-homed, and
  # that is the honest answer rather than a shrug. An unannotated card is
  # UNIVERSAL here — neither promoted nor sunk — and universal is exactly
  # right, because the fact that predicts wanting a progress bar is the
  # OUTCOME KIND ("amount"), which this table does not read and which any
  # shape may now declare. Annotating them for `gathering` would promote a
  # goal bar on every birthday to keep it on fundraisers; leaving them on a
  # shape that no longer exists would sink them on every event there is.
  @occasions %{
    # ── things people bring, pay for and turn up to ──
    "bring_list" => ~w(gathering trip day_of),
    "rsvp_plus_ones" => ~w(gathering series trip day_of),
    "waitlist_cap" => ~w(gathering series trip day_of),
    "settle_up" => ~w(trip gathering),
    "receipt_scan" => ~w(trip),

    # ── the group is still deciding something ──
    "date_poll" => ~w(decision),
    "slot_poll" => ~w(decision series),
    "spin_wheel" => ~w(decision gathering),

    # ── a rhythm to keep ──
    "next_up" => ~w(series),
    "calendar_view" => ~w(series trip),
    "scheduled" => ~w(series),
    "reminders" => ~w(series),

    # ── a number going up ──
    # `goal_bar`, `dashboard` and `threshold_alert` were here, annotated for
    # `drive` alone, and are deliberately absent — see the note above the
    # table. They rank as universal now, which is what a card whose relevance
    # depends on a fact this table cannot see should do.
    "celebrate" => ~w(gathering),

    # ── running the day itself ──
    "day_of" => ~w(day_of trip gathering),
    "kanban" => ~w(day_of),
    "signature" => ~w(day_of),
    "map_pick" => ~w(gathering trip day_of),
    "weather" => ~w(gathering trip day_of),

    # ── what is left afterwards ──
    "photo_wall" => ~w(gathering series trip day_of),
    "photo_gallery" => ~w(gathering series trip day_of),
    "guestbook" => ~w(gathering series trip day_of),
    "event_playlist" => ~w(gathering trip day_of),

    # ── for the fun of it ──
    "scoreboard" => ~w(series gathering),
    "quiz" => ~w(gathering series),
    "song_of_the_moment" => ~w(gathering series)
  }

  # Event-shaped things first, then who is coming, then how it looks, then the
  # peripheral. The tiebreak once occasion has had its say.
  @category_order [
    "For the event",
    "People",
    "Media",
    "Fun",
    "Camera & input",
    "More data",
    "Live data",
    "Automation"
  ]

  # ====================================================================
  # WHEN AN IDEA BELONGS (AI-DOOR-PLAN, owner Sep 22 2026)
  # ====================================================================
  #
  # "Ideas are grouped by phase: Before · On the day · After." A card's phase
  # is NOT a second table of opinions: it is the reading `PagePhase` gives the
  # section the card's component lands in (`PagePhase.phases_for_type/1`), so
  # the list and the page agree about when a thing matters. Only a card whose
  # capability is not a component needs a word here, and only the ones whose
  # phase is obvious – everything else is "any time".
  @phase_overrides %{
    # The bring list is an array_push, not a component – but it is the claims
    # pointer, which PagePhase reads as claimed before and read on the day.
    "bring_list" => ["before", "during"]
  }

  # WALK-LOG journey 7 — IDEAS THAT CHANGE WHAT IS THERE rather than add a
  # block: reactions on a list's rows, a cap on the RSVP, a scan that fills a
  # list, a sign-off step on a form, a list turned into a board, confetti on a
  # goal. The add lane can only INSERT, so it could never do these – it
  # planned (twice, for reactions), gave up, and handed them to the full
  # rewrite. These go straight to the small-change rungs instead
  # (`AdditionRunner`, `AI.evolve_code`'s `change_only`).
  @changes_what_is_there ~w(waitlist_cap reactions barcode receipt_scan signature kanban celebrate)

  @doc "Does this idea change a block already on the page, rather than add one?"
  def changes_page?(card_id), do: card_id in @changes_what_is_there

  @doc """
  The ONE phase a card is grouped under: "before" | "during" | "after", or nil
  (any time). A card read in two phases is grouped where it is FIRST needed
  for a claim-list (before) and where it is LOOKED AT for a memory (after).
  """
  def phase(card_id) do
    set =
      case Map.get(@phase_overrides, card_id) do
        nil ->
          case Enum.find(@cards, &(&1.id == card_id)) do
            %{capability: {:component, type}} -> Autogenesis.PagePhase.phases_for_type(type)
            _ -> nil
          end

        set ->
          set
      end

    primary_phase(set)
  end

  defp primary_phase(nil), do: nil
  defp primary_phase(set) when is_list(set) do
    cond do
      "after" in set -> "after"
      "before" in set -> "before"
      "during" in set -> "during"
      true -> nil
    end
  end

  @doc "Which occasions a card is annotated for, or [] when it suits any."
  def occasions(card_id), do: Map.get(@occasions, card_id, [])

  @doc "Every card id this table names, for the parity test."
  def annotated_ids, do: Map.keys(@occasions)

  @doc "Every card (for tests and tooling)."
  def all, do: @cards

  @doc """
  Cards applicable to a build context, as JSON-safe maps for the client.

    opts:
      has_collections:     boolean
      occasion:            an archetype ("gathering", "trip", …) or nil

  ORDERED HERE, NOT BY THE CALLER. `Shape.additions_for/2` decides what the
  PAGE rules out; which card suits which occasion, and in what order, is the
  catalog's own business. Splitting that across two modules is how the rail
  acquired a second opinion the first time.

  Three tiers, then category, then the catalog's authored order:

    1. annotated FOR this occasion — the best offers this shape has;
    2. not annotated at all — universal, good anywhere (most of the catalog);
    3. annotated for OTHER occasions — sunk, never withheld.
  """
  def for_build(opts) do
    has_collections = Keyword.get(opts, :has_collections, false)
    occasion = Keyword.get(opts, :occasion)

    @cards
    |> Enum.filter(&(not Map.get(&1, :requires_collections, false) or has_collections))
    # STABLE sort, so the catalog's own running order survives inside a tier —
    # it is the closest thing to an editorial ranking that exists.
    |> Enum.sort_by(&{occasion_tier(&1.id, occasion), category_rank(&1.category)})
    |> Enum.map(fn card ->
      %{
        "id" => card.id,
        "category" => card.category,
        "icon" => card.icon,
        "title" => card.title,
        "blurb" => card.blurb,
        "prompt" => card.prompt,
        # AI-DOOR-PLAN: the group it is shown under (nil = any time).
        "phase" => phase(card.id)
      }
    end)
  end

  # 0 = made for this occasion, 1 = universal, 2 = made for other ones.
  # No occasion asked for means nothing is sunk: every card is universal.
  defp occasion_tier(_id, nil), do: 1

  defp occasion_tier(id, occasion) do
    case Map.get(@occasions, id) do
      nil -> 1
      list -> if occasion in list, do: 0, else: 2
    end
  end

  defp category_rank(category) do
    case Enum.find_index(@category_order, &(&1 == category)) do
      nil -> length(@category_order)
      i -> i
    end
  end

  @doc """
  A compact capability summary for the runtime assistant's system prompt, so
  "can this app do X?" gets a real answer. One line per card; kind-agnostic
  (the assistant prompt says which apply to this build).
  """
  def assistant_summary do
    @cards
    |> Enum.group_by(& &1.category)
    |> Enum.map_join("\n", fn {category, cards} ->
      lines = Enum.map_join(cards, "\n", fn c -> "  • #{c.title} – #{c.blurb}" end)
      "#{category}:\n#{lines}"
    end)
  end
end
