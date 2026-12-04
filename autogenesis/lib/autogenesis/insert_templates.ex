defmodule Autogenesis.InsertTemplates do
  @moduledoc """
  EDIT-MODE "ADD COMPONENT" — the server-owned insert catalog.

  The doctrine boundary this module exists to hold: the client NEVER sends
  node JSON over the channel. An add is `{op: "insert", template_id, slot}`;
  the node itself is materialized HERE, from a closed catalog, so everything
  that ever enters the AST stays platform-authored and platform-understood
  (a client-crafted node could smuggle in action_ids, $context reads, or
  forged bindings — this way there is nothing to validate away).

  Every insertable entry is a ready recipe. Interactive recipes bring their
  state, actions and bindings with them. A prompt stub gives the host an
  additional way to customize a recipe with Mimi.

    • INSTANT — the server stamps and inserts the recipe in one draft edit.
      Text templates seed their copy into fresh `_c<N>` state keys so the
      host can tap to edit the words immediately.
    • PLATFORM (GROUP-PICKS, 2026-09-13) — "Vote on a date" and "Vote on a
      place". The tile changes an EVENT FACT (`set_group_picks` on the build
      channel) and the platform places the vote itself; the client never
      sends these as inserts.

  READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026): the cover, the
  page header, the bring list, the schedule, the poll and the FAQ each come
  in a few looks, every one its own instant recipe ("hero.photo"), offered on
  the palette entry as `"designs"`. See `@designs`.

  Every instant template is stamped through `NodeIdentity.stamp_subtree/1`
  at materialization (the document-level stamp never descends into audiences
  forks, and a fresh nid is what makes the new block immediately
  race-guardable by later node ops).
  """

  alias Autogenesis.NodeIdentity

  # ==========================================================================
  # PALETTE (client-facing metadata — single source, so client and server
  # can never drift on what's insertable)
  # ==========================================================================

  # HIDDEN FROM THE PALETTE, NOT DELETED (Sep 12 2026, the events audit).
  # Their `build/3` recipes stay, so an old client or a structural edit that
  # names one still materializes; they just stop being offered.
  #   codeblock, columns — insert RETIRED components (CodeBlock, Grid). "Row" already does what "Two columns" did.
  #   waitlist — the RSVP owns the waitlist; a second one gave an event two
  #     queues.
  #   reviews, currently, social_row — business and profile leftovers.
  #   calculator, minesweeper, slide_merge, sliding_puzzle — solo tools, not
  #     things a group does together.
  @hidden_ids ~w(codeblock columns waitlist reviews currently social_row
                 calculator minesweeper slide_merge sliding_puzzle)

  # WHOLE GROUPS hidden the same way (Sep 14 2026, the owner's call): "Games"
  # did not earn a chip on an event page. Timer and Interval timer go with it.
  # Every recipe stays, so pages that hold one still render and edits that
  # name one still materialize — and Mimi can still build any of them.
  @hidden_groups ~w(Games)

  @doc """
  The palette the client renders: `[%{"id", "label", "icon", "group",
  "tier"}]`, optionally carrying `"prompt_stub"` for customization. Icons are
  advisory names the client maps to its own icon set (unknown → fallback).
  A part with ready designs also carries `"designs"` (`designs/1`), default
  first; a client that does not know the key inserts the entry's own id,
  which is that default.

  Every entry says whether it may go in a platform part's SLOT (`"slot"`,
  COMPONENT-CONTRACT-PLAN §4): an instant block made only of display blocks.
  The app offers only those when the host adds inside a part.
  """
  def palette do
    raw_palette()
    |> Enum.reject(&(&1["id"] in @hidden_ids or &1["group"] in @hidden_groups))
    |> Enum.map(&resolve_card_stub/1)
    |> Enum.map(&put_designs/1)
    |> Enum.map(&Map.put(&1, "slot", &1["id"] in slot_ids()))
  end

  @doc "Ready-to-install recipes, including the blocks that the visual palette can customize with Mimi."
  def recipe_palette, do: Enum.map(palette(), &Map.delete(&1, "prompt_stub"))

  @doc """
  The template ids that may go in a platform part's slot: every instant
  block whose whole tree is display blocks (`ComponentReference.slot_blocks/0`).
  Worked out from the recipes themselves, once per node, so a new recipe is
  sorted by what it builds rather than by a list kept beside it.
  """
  def slot_ids do
    case :persistent_term.get({__MODULE__, :slot_ids}, nil) do
      nil ->
        ids = for t <- raw_palette(), t["tier"] == "instant", slot_template?(t["id"]), do: t["id"]

        :persistent_term.put({__MODULE__, :slot_ids}, ids)
        ids

      ids ->
        ids
    end
  end

  # A recipe that cannot build on an empty page is simply not offered in a
  # slot – never a palette that fails to load.
  defp slot_template?(id) do
    case materialize_fragment(id, %{}) do
      {:ok, node, _seeds, _extras} -> all_display?(node)
      _ -> false
    end
  rescue
    _ -> false
  end

  defp all_display?(%{"type" => t} = node) do
    t in Autogenesis.ComponentReference.slot_blocks() and
      Enum.all?(Autogenesis.AstWalker.child_nodes(node), &all_display?/1)
  end

  defp all_display?(_), do: false

  # ==========================================================================
  # READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026)
  #
  # Events should look different from day one with no model call, so the parts
  # every event reaches for — the cover, the bring list, the schedule, the
  # poll, the host's own FAQ — each come in a few ready designs. A design is
  # simply ANOTHER RECIPE: its own template id, built by its own `build/3`
  # clause from catalog components, valid by construction like every other
  # instant block. Nothing about the insert door changes; the app sends the
  # design's id where it used to send the part's.
  #
  # The part's existing id IS its default design and keeps its old recipe
  # byte for byte — old clients, structural edits and GroupPicks all name
  # those ids, and a page built from one must not change under them. New
  # designs are "<part>.<design>".
  #
  # A design differs in LAYOUT and feel (a photo on top, a photo beside the
  # words, words alone), never only in a colour. Labels are what a host reads
  # on the picker: short, plain, no component names.
  #
  # A part with a platform pointer (schedule → agenda, bring list → claims,
  # poll → poll) declares it from EVERY design, so the page is one schedule
  # to the platform whichever look the host picked; `palette_for/1` hides the
  # whole entry — every design with it — once the page has one. The poll is
  # the exception since COMPONENT-CONTRACT-PLAN §3b: `poll` is a list, so an
  # event takes as many votes as the host adds.
  # ==========================================================================
  @designs %{
    "hero" => [
      {"hero", "Colour banner", "Your title on a block of colour"},
      {"hero.photo", "Photo on top", "A wide photo with the title underneath"},
      {"hero.split", "Photo beside the title", "A picture on one side, the words on the other"},
      {"hero.type", "Just the words", "Big, bold type and nothing else"}
    ],
    "page_header" => [
      {"page_header", "Plain header", "A small label, the title and a line under it"},
      {"page_header.band", "On a colour band", "The title on a full-width band of colour"},
      {"page_header.rule", "Title and a rule", "A title and a short line, with a divider below"}
    ],
    "bring_list" => [
      {"bring_list", "Item cards", "Each thing on its own card, with an I'll bring it button"},
      {"bring_list.rows", "Simple list", "One tidy list, a row per thing"},
      {"bring_list.progress", "With a progress bar", "A bar for how much is covered, then the list"}
    ],
    "schedule" => [
      {"schedule", "Simple list", "The plan, day by day"},
      {"schedule.titled", "With a heading", "A heading and a line of intro above the plan"},
      {"schedule.split", "Heading beside the plan", "The heading on one side, the times on the other"},
      {"schedule.band", "On a colour band", "The plan on a full-width band of colour"}
    ],
    "poll" => [
      {"poll", "Result bars", "Tap a choice and the bars fill in live"},
      {"poll.cards", "Choice cards", "A card per choice, with a Vote button"},
      {"poll.chips", "Quick chips", "A row of choices to tap, with the count on each"}
    ],
    "faq" => [
      {"faq", "Tap to open", "Each question opens to show its answer"},
      {"faq.open", "All on show", "Every question and answer, one after another"},
      {"faq.cards", "Question cards", "Each question on its own card"},
      {"faq.short", "Short answers", "A compact list of questions and answers"}
    ]
  }

  # The FAQ's starting questions: the ones hosts get asked, each with a
  # write-over answer. Read by the FAQ recipes (module attributes must sit
  # above the functions that use them).
  @faq_starters [
    {"What should I wear?", "Add the answer here."},
    {"Can I bring someone?", "Add the answer here."},
    {"Is there parking?", "Add the answer here."}
  ]

  @doc """
  The ready designs for one part, default first: `[%{"id", "label", "hint"}]`,
  or `[]` for a part with only the one look.
  """
  def designs(part) when is_binary(part) do
    for {id, label, hint} <- Map.get(@designs, part, []),
        do: %{"id" => id, "label" => label, "hint" => hint}
  end

  def designs(_), do: []

  @doc "Every part that comes in ready designs."
  def design_parts, do: Map.keys(@designs)

  @doc """
  The part a template id belongs to: `"hero.photo"` → `"hero"`, `"hero"` →
  `"hero"`, and any id outside the design table → itself.
  """
  def part_of(template_id) when is_binary(template_id) do
    Enum.find_value(@designs, template_id, fn {part, list} ->
      if Enum.any?(list, fn {id, _, _} -> id == template_id end), do: part
    end)
  end

  def part_of(other), do: other

  defp put_designs(%{"id" => id} = t) do
    case designs(id) do
      [] -> t
      list -> Map.put(t, "designs", list)
    end
  end

  defp put_designs(t), do: t

  @doc """
  The palette for ONE event: `palette/0` minus the entries that would be
  wrong on this page right now — a second RSVP or a second date-and-place
  block, a second date vote or a second place vote. (A date poll on an event
  whose date is set IS offered since GROUP-PICKS: the tile asks to let the
  group pick instead.) A poll is always offered: an event carries several
  votes (COMPONENT-CONTRACT-PLAN §3b).
  """
  def palette_for(build) do
    # The page being EDITED: an open draft's tree when there is one, which is
    # what the host is adding blocks to.
    draft_ast =
      case Map.get(build || %{}, :id) do
        id when is_integer(id) -> (Autogenesis.Builds.Draft.get(id) || %{})["ast"]
        _ -> nil
      end

    ast =
      case (is_binary(draft_ast) && draft_ast) || Map.get(build || %{}, :raw_code) do
        code when is_binary(code) ->
          case Jason.decode(code) do
            {:ok, m} when is_map(m) -> m
            _ -> %{}
          end

        _ ->
          %{}
      end

    types = node_types(ast)

    palette()
    |> Enum.reject(fn t ->
      case t["id"] do
        "rsvp" -> "Rsvp" in types
        # One date-and-place block per PAGE, not per event
        # (MANUAL-LIFECYCLE-AUDIT F42): the auction's NextUp sits on the
        # host's Manage page, and counting it hid the tile from the public
        # page that had none. Dropped only when every page holds one; the app
        # hides it on the page the host is on when that page has one
        # (`one_per_page`).
        "next_up" -> every_page_has?(ast, "NextUp")
        # Offered on ANY event without one: on a dated event the tap asks to
        # let the group pick the day, which is the point of the tile now.
        "date_poll" -> "DatePoll" in types or "AvailabilityGrid" in types
        # One place vote: the event has one place. Beside any other poll.
        "place_vote" ->
          Autogenesis.PlaceVote.present?(ast) or Autogenesis.Poll.place_spec(ast) != nil or
            Map.get(build || %{}, :channel) == "virtual"
        # A page declares ONE agenda pointer; a second schedule block would
        # have nowhere to point.
        "schedule" -> Map.has_key?(ast, "agenda")
        # DAYS-AND-SLOTS-PLAN §B7: the bring list is ALWAYS offered – a
        # second one joins the page's lists (shifts and a potluck), the way a
        # new vote joins the page's votes.
        "bring_list" -> false
        # One split per event: it already says who owes whom.
        "split_costs" -> "Settlement" in types
        # One drop per event, and none on a page whose own gallery is the
        # photo home (a `memories` pointer stands the platform's drop down).
        "photo_drop" -> "PhotoDrop" in types or Map.has_key?(ast, "memories")
        _ -> false
      end
    end)
    |> Enum.map(fn
      %{"id" => "next_up"} = t -> Map.put(t, "one_per_page", "NextUp")
      t -> t
    end)
  end

  # True when every page (a screen that isn't a sheet over another) holds a
  # node of `type`. A tree with no screens map is read as one page.
  defp every_page_has?(ast, type) do
    pages =
      case ast["screens"] do
        screens when is_map(screens) and map_size(screens) > 0 ->
          for {_name, s} <- screens, is_map(s), s["present"] != "sheet", do: s

        _ ->
          [ast]
      end

    pages != [] and Enum.all?(pages, &(type in node_types(&1)))
  end

  # A Mimi tile that names a capability card takes that card's prompt, so the
  # palette and the card gallery can never describe one mechanism two ways.
  defp resolve_card_stub(%{"card" => id} = t) do
    case Enum.find(Autogenesis.CapabilityCards.all(), &(&1.id == id)) do
      %{prompt: prompt} when is_binary(prompt) ->
        t |> Map.delete("card") |> Map.put("prompt_stub", prompt)

      _ ->
        Map.delete(t, "card")
    end
  end

  defp resolve_card_stub(t), do: t

  defp node_types(ast) do
    walk = fn
      walk, %{"type" => type} = m, acc when is_binary(type) ->
        Enum.reduce(Map.values(m), [type | acc], &walk.(walk, &1, &2))

      walk, m, acc when is_map(m) ->
        Enum.reduce(Map.values(m), acc, &walk.(walk, &1, &2))

      walk, l, acc when is_list(l) ->
        Enum.reduce(l, acc, &walk.(walk, &1, &2))

      _walk, _, acc ->
        acc
    end

    walk.(walk, ast, [])
  end

  defp raw_palette do
    [
      # ---- Event — the occasion's own mechanics, first because they are what
      # a host most often reaches for. "Event" means ANY social gathering. ----
      %{"id" => "rsvp", "label" => "RSVP", "icon" => "how_to_reg", "group" => "Event", "tier" => "instant"},
      %{"id" => "next_up", "label" => "Date & place", "icon" => "event_available", "group" => "Event", "tier" => "instant"},
      %{"id" => "media_card", "label" => "Song, playlist or video", "icon" => "album", "group" => "Event", "tier" => "instant"},
      %{"id" => "pay_link", "label" => "Payment link", "icon" => "payments", "group" => "Event", "tier" => "instant"},
      # READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026): the bring list
      # was a Mimi tile — a model call per add. It is an instant recipe now,
      # arriving claimable and declaring the page's `claims` pointer itself.
      %{"id" => "bring_list", "label" => "Bring list", "icon" => "shopping_basket", "group" => "Event", "tier" => "instant"},
      %{"id" => "schedule", "label" => "Schedule", "icon" => "schedule", "group" => "Event", "tier" => "instant"},
      # THE MENU (Journeys 11 and 17: a restaurant's opening night had no
      # menu part – the host built one out of a Coloured section): courses,
      # each dish with its line, a price and its diet marks, grouped under
      # its course and edited in the host's own list editor.
      %{"id" => "menu", "label" => "Menu", "icon" => "restaurant_menu", "group" => "Event", "tier" => "instant"},
      # GROUP-PICKS (2026-09-13): "platform" tier — the tile switches the EVENT
      # FACT ("the group picks the day / the place") through `set_group_picks`,
      # and the platform puts the vote on the page. Inserting the block alone
      # left a vote on an event whose rail, .ics and reminders still named a
      # day. `build("date_poll", …)` stays for the insert path's older callers.
      %{"id" => "date_poll", "label" => "Vote on a date", "icon" => "date_range", "group" => "Event", "tier" => "platform"},
      %{"id" => "place_vote", "label" => "Vote on a place", "icon" => "place", "group" => "Event", "tier" => "platform"},
      %{"id" => "availability", "label" => "When's everyone free", "icon" => "groups", "group" => "Event", "tier" => "instant", "card" => "slot_poll"},
      # Instant since READY DESIGNS, like the bring list: one vote each, its
      # entry in the page's `poll` list declared by the recipe – and as many
      # as the host wants (COMPONENT-CONTRACT-PLAN §3b).
      %{"id" => "poll", "label" => "Poll", "icon" => "how_to_vote", "group" => "Event", "tier" => "instant"},
      # TOURNAMENT-AND-MONEY-RULINGS §3: a ready design since Oct 3 2026 –
      # it was a Mimi tile, so by hand there was no way to split a cost.
      %{"id" => "split_costs", "label" => "Split costs", "icon" => "call_split", "group" => "Event", "tier" => "instant"},
      %{"id" => "signup_slots", "label" => "Sign-up slots", "icon" => "pending_actions", "group" => "Event", "tier" => "instant"},
      %{"id" => "seating", "label" => "Seating plan", "icon" => "event_seat", "group" => "Event", "tier" => "instant",
        "prompt_stub" => "Add a seating plan where guests pick a seat at a table, with "},
      %{"id" => "checklist", "label" => "Checklist", "icon" => "checklist", "group" => "Event", "tier" => "instant"},
      %{"id" => "map", "label" => "Map", "icon" => "map", "group" => "Event", "tier" => "instant", "card" => "map_pick"},
      # Instant (walk, Journey 35): a November trail race wanted the forecast
      # more than anything, and by hand there was no way to put it on. The
      # platform's weather already follows the event's own place and day.
      %{"id" => "weather", "label" => "Weather", "icon" => "wb_sunny", "group" => "Event", "tier" => "instant"},
      %{"id" => "scores", "label" => "Scores", "icon" => "emoji_events", "group" => "Event", "tier" => "instant", "card" => "scoreboard"},
      %{"id" => "bracket", "label" => "Tournament bracket", "icon" => "account_tree", "group" => "Event", "tier" => "instant",
        "prompt_stub" => "Add a tournament bracket for "},
      # ---- Text ----
      %{"id" => "heading", "label" => "Heading", "icon" => "title", "group" => "Text", "tier" => "instant"},
      %{"id" => "text", "label" => "Text", "icon" => "notes", "group" => "Text", "tier" => "instant"},
      %{"id" => "markdown", "label" => "Formatted text", "icon" => "article", "group" => "Text", "tier" => "instant"},
      %{"id" => "overline", "label" => "Small label", "icon" => "short_text", "group" => "Text", "tier" => "instant"},
      %{"id" => "alert", "label" => "Notice", "icon" => "info", "group" => "Text", "tier" => "instant"},
      %{"id" => "callout", "label" => "Callout", "icon" => "campaign", "group" => "Text", "tier" => "instant"},
      # The host's OWN questions and answers — words they write. Not the Q&A box
      # (`qabox`), where guests ask and which is a platform part.
      %{"id" => "faq", "label" => "FAQ", "icon" => "quiz", "group" => "Text", "tier" => "instant"},
      %{"id" => "banner", "label" => "Banner", "icon" => "flag", "group" => "Text", "tier" => "instant"},
      %{"id" => "codeblock", "label" => "Code", "icon" => "code", "group" => "Text", "tier" => "instant"},
      # ---- Media ----
      %{"id" => "image", "label" => "Image", "icon" => "image", "group" => "Media", "tier" => "instant"},
      # BRAND (owner, Sep 22 2026): the host's own logo, bound to their profile.
      %{"id" => "logo", "label" => "Your logo", "icon" => "branding_watermark", "group" => "Media", "tier" => "instant"},
      %{"id" => "avatar", "label" => "Avatar", "icon" => "account_circle", "group" => "Media", "tier" => "instant"},
      %{"id" => "gallery", "label" => "Photo gallery", "icon" => "photo_library", "group" => "Media", "tier" => "instant"},
      %{"id" => "collage", "label" => "Collage", "icon" => "dashboard_customize", "group" => "Media", "tier" => "instant"},
      %{"id" => "video", "label" => "Video", "icon" => "play_circle", "group" => "Media", "tier" => "instant"},
      %{"id" => "audio", "label" => "Audio", "icon" => "music_note", "group" => "Media", "tier" => "instant"},
      %{"id" => "currently", "label" => "Currently", "icon" => "auto_stories", "group" => "Media", "tier" => "instant"},
      # ---- Layout. `hosts` marks a container the drag layer may drop INTO,
      # so the palette and the drop resolver agree on what can nest. ----
      %{"id" => "divider", "label" => "Divider", "icon" => "horizontal_rule", "group" => "Layout", "tier" => "instant"},
      %{"id" => "spacer", "label" => "Spacer", "icon" => "height", "group" => "Layout", "tier" => "instant"},
      %{"id" => "card", "label" => "Card", "icon" => "crop_square", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "columns", "label" => "Two columns", "icon" => "view_column", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "section", "label" => "Section", "icon" => "segment", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "band", "label" => "Coloured section", "icon" => "gradient", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "row", "label" => "Side by side", "icon" => "view_week", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "container", "label" => "Box", "icon" => "select_all", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "accordion", "label" => "Accordion", "icon" => "expand_more", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "hero", "label" => "Big header", "icon" => "wallpaper", "group" => "Layout", "tier" => "instant", "hosts" => true},
      %{"id" => "page_header", "label" => "Page header", "icon" => "vertical_split", "group" => "Layout", "tier" => "instant"},
      # ---- Data. Every one of these carries LITERAL numbers or owner-fillable
      # text — none reads a data_source, so none needs the evolve pipeline.
      # The interactive recipes below also offer data-bound starting points.
      %{"id" => "stat", "label" => "Big number", "icon" => "trending_up", "group" => "Data", "tier" => "instant"},
      %{"id" => "stat_row", "label" => "Numbers row", "icon" => "leaderboard", "group" => "Data", "tier" => "instant"},
      %{"id" => "key_value", "label" => "Info list", "icon" => "list_alt", "group" => "Data", "tier" => "instant"},
      %{"id" => "steps", "label" => "Steps", "icon" => "linear_scale", "group" => "Data", "tier" => "instant"},
      %{"id" => "gauge", "label" => "Gauge", "icon" => "speed", "group" => "Data", "tier" => "instant"},
      %{"id" => "progress", "label" => "Progress", "icon" => "percent", "group" => "Data", "tier" => "instant"},
      %{"id" => "countdown_to", "label" => "Countdown", "icon" => "event", "group" => "Data", "tier" => "instant"},
      %{"id" => "qrcode", "label" => "QR code", "icon" => "qr_code", "group" => "Data", "tier" => "instant"},
      %{"id" => "chips", "label" => "Tag row", "icon" => "sell", "group" => "Data", "tier" => "instant"},
      %{"id" => "timeline", "label" => "Timeline", "icon" => "timeline", "group" => "Data", "tier" => "instant"},
      # ---- Social — self-contained collaborative primitives (no data/action
      # wiring: the sign + anonymized-delete path lives in the renderer +
      # channel, so this is valid by construction like the other instants) ----
      %{"id" => "stickerwall", "label" => "Sticker wall", "icon" => "emoji_emotions", "group" => "Social", "tier" => "instant"},
      # Reviews / Waitlist are one-node smart components (composer + identity
      # + moderation live in the renderer + channel), so they insert INSTANT —
      # no evolve needed, valid by construction like the sticker wall.
      %{"id" => "reviews", "label" => "Reviews", "icon" => "star", "group" => "Social", "tier" => "instant"},
      %{"id" => "waitlist", "label" => "Waitlist", "icon" => "playlist_add", "group" => "Social", "tier" => "instant"},
      %{"id" => "guestbook", "label" => "Guestbook", "icon" => "draw", "group" => "Social", "tier" => "instant"},
      # The platform's photo drop as a block (COMPONENT-CONTRACT-PLAN §5).
      %{"id" => "photo_drop", "label" => "Photo drop", "icon" => "add_photo_alternate", "group" => "Social", "tier" => "instant"},
      %{"id" => "qabox", "label" => "Q&A", "icon" => "help_outline", "group" => "Social", "tier" => "instant"},
      %{"id" => "social_row", "label" => "Social links", "icon" => "share", "group" => "Social", "tier" => "instant"},
      # ---- Games — whole mechanics in one node. Every one of these is a
      # renderer-owned state machine: no bind, no action_id, nothing for the
      # evolve pipeline to wire, so they insert instantly and work on the
      # first frame. (Anything needing a shared score belongs to Mimi.) ----
      %{"id" => "timer", "label" => "Timer", "icon" => "timer", "group" => "Games", "tier" => "instant"},
      %{"id" => "interval_timer", "label" => "Interval timer", "icon" => "fitness_center", "group" => "Games", "tier" => "instant"},
      %{"id" => "calculator", "label" => "Calculator", "icon" => "calculate", "group" => "Games", "tier" => "instant"},
      %{"id" => "dice", "label" => "Dice", "icon" => "casino", "group" => "Games", "tier" => "instant"},
      %{"id" => "spinwheel", "label" => "Spin wheel", "icon" => "rotate_right", "group" => "Games", "tier" => "instant"},
      %{"id" => "tictactoe", "label" => "Tic-tac-toe", "icon" => "grid_3x3", "group" => "Games", "tier" => "instant"},
      %{"id" => "connectfour", "label" => "Connect four", "icon" => "grid_on", "group" => "Games", "tier" => "instant"},
      %{"id" => "minesweeper", "label" => "Minesweeper", "icon" => "flag", "group" => "Games", "tier" => "instant"},
      %{"id" => "sliding_puzzle", "label" => "Slide puzzle", "icon" => "extension", "group" => "Games", "tier" => "instant"},
      %{"id" => "memory", "label" => "Memory", "icon" => "psychology", "group" => "Games", "tier" => "instant"},
      %{"id" => "carddeck", "label" => "Card deck", "icon" => "style", "group" => "Games", "tier" => "instant"},
      %{"id" => "slide_merge", "label" => "2048", "icon" => "apps", "group" => "Games", "tier" => "instant"},
      # Interactive recipes include working bindings and an optional Mimi prompt.
      %{"id" => "button", "label" => "Button", "icon" => "smart_button", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a button that "},
      %{"id" => "list", "label" => "List", "icon" => "list", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a list of "},
      %{"id" => "table", "label" => "Table", "icon" => "table_chart", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a table of "},
      %{"id" => "chart", "label" => "Chart", "icon" => "bar_chart", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a chart showing "},
      %{"id" => "form", "label" => "Form", "icon" => "edit_note", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a form that collects "},
      %{"id" => "countdown", "label" => "Event countdown", "icon" => "timer", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a countdown to "},
      %{"id" => "statusflow", "label" => "Status pipeline", "icon" => "linear_scale", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add a StatusFlow status pipeline (stages, counts, advance buttons) for "},
      %{"id" => "opensign", "label" => "Open/Closed sign", "icon" => "storefront", "group" => "Interactive", "tier" => "instant",
        "prompt_stub" => "add an OpenSign open/closed sign that pauses "}
    ]
  end

  # ==========================================================================
  # MATERIALIZE (instant tier only)
  # ==========================================================================

  @doc """
  Materialize an instant template against the current document. Returns
  `{:ok, node, seeds}` — the stamped node plus the `_c*` state seeds its
  bindings need — or `:error` for an unknown recipe.
  """
  def materialize(template_id, ast) when is_binary(template_id) and is_map(ast) do
    case materialize_fragment(template_id, ast) do
      {:ok, node, seeds, _extras} -> {:ok, node, seeds}
      :error -> :error
    end
  end

  def materialize(_, _), do: :error

  @doc """
  CRUD-PLAN §4E — a block that arrives WORKING. Returns
  `{:ok, node, seeds, extras}`, where `extras` is what the block needs beyond
  its node and its state: `%{"actions" => map, "on_mount" => [names],
  "pointers" => map}`. Every name in it is allocated fresh against the whole
  document, so it cannot collide with the page's own. `Draft.apply_node_op/5`
  merges all of it in one draft write, which is one undo, and the channel
  refuses the insert if it introduces a validator error.
  """
  def materialize_fragment(template_id, ast) when is_binary(template_id) and is_map(ast) do
    case build(template_id, content_key_allocator(ast), ast) do
      {node, seeds} when is_map(node) ->
        {:ok, NodeIdentity.stamp_subtree(node), seeds, %{}}

      {node, seeds, extras} when is_map(node) and is_map(extras) ->
        {:ok, NodeIdentity.stamp_subtree(node), seeds, extras}

      _ ->
        :error
    end
  end

  def materialize_fragment(_, _), do: :error

  # The collection of the first Guestbook anywhere in the document, or nil.
  defp existing_guestbook(%{} = node) do
    case node do
      %{"type" => "Guestbook", "collection" => c} when is_binary(c) and c != "" ->
        c

      _ ->
        Enum.find_value(node, fn {_k, v} -> existing_guestbook(v) end)
    end
  end

  defp existing_guestbook(list) when is_list(list), do: Enum.find_value(list, &existing_guestbook/1)
  defp existing_guestbook(_), do: nil

  # Fresh `_c<N>` keys: scan the WHOLE encoded document (base + every fork —
  # forks carry their own seeds) for the highest `_c<digits>` in use, and
  # allocate upward from there. Returns a zero-arg allocator so multi-key
  # recipes stay terse.
  defp content_key_allocator(ast) do
    start =
      Regex.scan(~r/_c(\d{1,6})/, Jason.encode!(ast))
      |> Enum.map(fn [_, n] -> String.to_integer(n) end)
      |> Enum.max(fn -> 0 end)

    counter = :counters.new(1, [])
    :counters.put(counter, 1, start)

    fn ->
      :counters.add(counter, 1, 1)
      "_c#{:counters.get(counter, 1)}"
    end
  end

  # --------------------------------------------------------------------------
  # The templates. Every node satisfies its ComponentReference contract by
  # construction; every enum value is from the closed renderer sets; every
  # visible string is a `$state._c*` binding (tap-to-edit from the first
  # frame) except Image, whose blank src is the renderer's edit-mode
  # "upload a photo" fill.
  # --------------------------------------------------------------------------

  defp build("heading", key, _ast) do
    k = key.()
    {%{"type" => "Heading", "level" => 2, "content" => "$state.#{k}"}, %{k => "New heading"}}
  end

  defp build("text", key, _ast) do
    k = key.()
    {%{"type" => "Text", "content" => "$state.#{k}"}, %{k => "Write something here."}}
  end

  defp build("markdown", key, _ast) do
    k = key.()

    {%{"type" => "Markdown", "content" => "$state.#{k}"},
     %{k => "Add **rich text** here – lists, links, and more."}}
  end

  defp build("alert", key, _ast) do
    k = key.()

    {%{"type" => "Alert", "tone" => "info", "variant" => "soft", "content" => "$state.#{k}"},
     %{k => "Something worth knowing."}}
  end

  defp build("callout", key, _ast) do
    kt = key.()
    kc = key.()

    {%{
       "type" => "Callout",
       "icon" => "info",
       "title" => "$state.#{kt}",
       "content" => "$state.#{kc}"
     }, %{kt => "Heads up", kc => "Add the details here."}}
  end

  defp build("image", _key, _ast) do
    # Blank src is deliberate: presence satisfies the src|query contract, and
    # the renderer's edit-mode image fill turns it into an upload prompt.
    # No "alt": a stand-in "Photo" was read aloud as the picture's words and
    # beat what the platform works out (UX-AUDIT-4 M6) – the host's own
    # "Describe this picture" is where words for it come from.
    {%{"type" => "Image", "src" => "", "aspect" => "wide"}, %{}}
  end

  # BRAND (owner, Sep 22 2026) — the host's logo, as a BINDING to their
  # profile rather than a copy of the address: change the logo once and every
  # event showing it changes. Sized as a logo (a third of the column, centred,
  # never cropped). A host with no logo yet gets the renderer's "Add your
  # logo" tile, which uploads straight into their brand; guests see nothing.
  defp build("logo", _key, _ast) do
    {%{
       "type" => "Image",
       "src" => "$profile.owner.logo",
       "src_dark" => "$profile.owner.logo_dark",
       "fit" => "contain",
       "width" => "small",
       "align" => "center"
     }, %{}}
  end

  defp build("divider", _key, _ast), do: {%{"type" => "Divider"}, %{}}

  defp build("spacer", _key, _ast), do: {%{"type" => "Spacer", "size" => "normal"}, %{}}

  defp build("card", key, _ast) do
    kh = key.()
    kt = key.()

    {%{
       "type" => "Card",
       "variant" => "surface",
       "children" => [
         %{"type" => "Heading", "level" => 3, "content" => "$state.#{kh}"},
         %{"type" => "Text", "content" => "$state.#{kt}"}
       ]
     }, %{kh => "Card title", kt => "Add the card's content here."}}
  end

  # Eyebrow + title, not title alone. Every gallery template frames a section
  # that way ("SOUNDTRACK / Song of the moment"), and an inserted section that
  # only carries a title reads as a different app from the one around it —
  # which is the whole failure mode a curated catalog exists to avoid.
  defp build("section", key, _ast) do
    ke = key.()
    kt = key.()
    kb = key.()

    {%{
       "type" => "Section",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => [%{"type" => "Text", "content" => "$state.#{kb}"}]
     }, %{ke => "Section", kt => "New section", kb => "Write something here."}}
  end

  defp build("columns", key, _ast) do
    k1h = key.()
    k1t = key.()
    k2h = key.()
    k2t = key.()

    {%{
       "type" => "Grid",
       "columns" => 2,
       "mobile_columns" => 1,
       "gap" => "normal",
       "children" => [
         %{
           "type" => "Card",
           "variant" => "surface",
           "children" => [
             %{"type" => "Heading", "level" => 3, "content" => "$state.#{k1h}"},
             %{"type" => "Text", "content" => "$state.#{k1t}"}
           ]
         },
         %{
           "type" => "Card",
           "variant" => "surface",
           "children" => [
             %{"type" => "Heading", "level" => 3, "content" => "$state.#{k2h}"},
             %{"type" => "Text", "content" => "$state.#{k2t}"}
           ]
         }
       ]
     },
     %{
       k1h => "First column",
       k1t => "Add content here.",
       k2h => "Second column",
       k2t => "Add content here."
     }}
  end

  # PhotoDrop: the platform's photo drop, placed. Nothing to seed – the rows
  # are the platform's, mounted per viewer on `$memories`.
  defp build("photo_drop", _key, _ast) do
    {%{"type" => "PhotoDrop"}, %{}}
  end

  # StickerWall: a one-tap emoji wall. Visitors sign anonymously (attribution
  # is owner-only — stripped server-side for everyone else); the owner and each
  # sticker's placer can delete. No action wiring: the sign + delete path is
  # platform-owned (channel guestbook_sign / sticker_remove). Seeds an empty
  # "stickers" collection key so the data_source binding is initialized.
  defp build("stickerwall", _key, _ast) do
    {%{
       "type" => "StickerWall",
       "collection" => "stickers",
       "empty" => "No stickers yet – be the first."
     }, %{"stickers" => []}}
  end

  # Reviews: one node = the whole social-proof mechanic (composer, server-
  # stamped identity, average header, owner moderation — renderer + channel
  # owned, zero action wiring). Seeds the empty collection key.
  defp build("reviews", _key, _ast) do
    {%{
       "type" => "Reviews",
       "collection" => "reviews",
       "empty" => "No reviews yet – be the first."
     }, %{"reviews" => []}}
  end

  # Waitlist: one node = join card + position + the owner's numbered list
  # (identity + one-spot-per-person enforced server-side, zero wiring).
  defp build("waitlist", _key, _ast) do
    {%{
       "type" => "Waitlist",
       "collection" => "waitlist",
       "empty" => "Nobody is waiting right now."
     }, %{"waitlist" => []}}
  end

  # ==========================================================================
  # TEXT
  # ==========================================================================

  defp build("overline", key, _ast) do
    k = key.()
    {%{"type" => "Overline", "content" => "$state.#{k}", "tone" => "muted"}, %{k => "Section label"}}
  end

  # Banner renders `content` as one line and treats `title` only as a
  # fallback for it, so there is exactly one text slot to seed. The action
  # trio is deliberately absent: with no action_id this is presentational and
  # its dismiss is renderer-ephemeral, which is what keeps it instant-tier.
  defp build("banner", key, _ast) do
    k = key.()

    {%{"type" => "Banner", "tone" => "accent", "icon" => "info", "content" => "$state.#{k}"},
     %{k => "Announce something here."}}
  end

  # CodeBlock shrinks to nothing on empty content, so the seed must be
  # non-empty — a blank-src trick like Image's would insert an invisible node
  # the owner cannot find to fix.
  defp build("codeblock", key, _ast) do
    k = key.()
    {%{"type" => "CodeBlock", "content" => "$state.#{k}"}, %{k => "your code here"}}
  end

  # ==========================================================================
  # MEDIA — the `bind` recipes hand the owner a platform-owned fill flow
  # (paste a link, pick a photo) that runs in NORMAL view mode through
  # __owner_field_update__, not in edit mode. That's the point: the owner
  # keeps the block current without ever opening the editor again.
  # ==========================================================================

  defp build("avatar", _key, _ast) do
    {%{"type" => "Avatar", "src" => "🙂", "fallback" => "?"}, %{}}
  end

  defp build("gallery", _key, ast) do
    k = unique_key(ast, "photos")
    {%{"type" => "PhotoGallery", "bind" => k, "columns" => 3}, %{k => []}}
  end

  defp build("collage", _key, ast) do
    k = unique_key(ast, "collage")
    {%{"type" => "Collage", "bind" => k, "empty" => "Add photos and stickers."}, %{k => []}}
  end

  defp build("video", _key, ast) do
    k = unique_key(ast, "video")
    {%{"type" => "VideoEmbed", "bind" => k, "placeholder" => "Paste a video link"}, %{k => ""}}
  end

  defp build("audio", _key, ast) do
    k = unique_key(ast, "audio")
    {%{"type" => "AudioPlayer", "bind" => k, "placeholder" => "Add a track"}, %{k => ""}}
  end

  # `bind`, never `source: now_playing` — the live-listening source needs a
  # $context.connected_spotify gate around it, which is wiring, which is
  # exactly what the instant tier promises not to need.
  # EVENT FRAGMENTS (CRUD-PLAN §4E). Each arrives working: guests do what
  # guests do through the actions below, and the HOSTS edit the rows through
  # the platform's host editor (Autogenesis.HostEditors) — which is why none
  # of these carries a host add form. Levels, per the plan:
  #
  #   checklist     everyone ticks · hosts add, edit, remove items
  #   schedule      everyone reads · hosts add, edit, remove rows
  #   date_poll     everyone votes · hosts add and remove dates, lock one in
  #   signup_slots  everyone takes a FREE slot · hosts add, edit, remove, free

  defp build("checklist", _key, ast) do
    k = unique_key(ast, "checklist")
    tick = unique_action(ast, "tick_" <> k)

    {%{"type" => "Checklist", "data_source" => "$state.#{k}", "action_id" => tick}, %{k => []},
     %{
       "actions" => %{
         tick => %{
           "type" => "array_toggle_field",
           "target" => k,
           "match_key" => "id",
           "match_value" => "$action_payload",
           "field" => "done",
           "open_to" => "everyone"
         }
       }
     }}
  end

  defp build("schedule", _key, ast) do
    k = unique_key(ast, "schedule")

    {%{
       "type" => "Agenda",
       "data_source" => "$state.#{k}",
       "date_field" => "at",
       "time_field" => "at",
       "title" => "title",
       "subtitle" => "place",
       "empty" => %{"icon" => "calendar", "title" => "Nothing scheduled yet", "subtitle" => "The plan for the day goes here."}
     }, %{k => []},
     %{"pointers" => %{"agenda" => %{"source" => k, "at" => "at", "title" => "title", "detail" => "place"}}}}
  end

  # A section with the dishes under their courses (the List's "group_by").
  # Every word is the host's: the heading in the page's words, the dishes in
  # a list the host edits row by row (course, dish, a line, price, marks). It
  # arrives with a starting menu to write over, the way the FAQ arrives with
  # starting questions – a section that arrives bare is a section a host has
  # to learn before using.
  defp build("menu", key, ast) do
    k = unique_key(ast, "menu")
    ke = key.()
    kt = key.()

    dish = %{
      "type" => "Flex",
      "direction" => "row",
      "gap" => "normal",
      "align" => "start",
      "children" => [
        %{
          "type" => "Flex",
          "direction" => "column",
          "gap" => "xtight",
          "expanded" => true,
          "children" => [
            %{"type" => "Text", "content" => "$dish.name", "weight" => "semibold"},
            %{"type" => "Text", "content" => "$dish.line", "tone" => "muted", "visible_when" => "$dish.line"},
            %{"type" => "Text", "content" => "$dish.marks", "tone" => "muted", "size" => "sm", "visible_when" => "$dish.marks"}
          ]
        },
        %{"type" => "Text", "content" => "$dish.price", "weight" => "semibold", "visible_when" => "$dish.price"}
      ]
    }

    {%{
       "type" => "Section",
       "role" => "stuff",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => [
         %{
           "type" => "List",
           "data_source" => "$state.#{k}",
           "iterator" => "dish",
           "group_by" => "course",
           "gap" => "snug",
           "template" => dish,
           "empty" => %{"icon" => "restaurant", "title" => "No dishes yet", "subtitle" => "Add the first dish and its course."}
         }
       ]
     },
     %{
       ke => "Menu",
       kt => "What we're serving",
       k => [
         %{"id" => "d1", "course" => "To start", "name" => "The first plate", "line" => "A line about it", "price" => "", "marks" => ""},
         %{"id" => "d2", "course" => "Mains", "name" => "The main event", "line" => "A line about it", "price" => "", "marks" => ""},
         %{"id" => "d3", "course" => "To finish", "name" => "Something sweet", "line" => "A line about it", "price" => "", "marks" => ""}
       ]
     }}
  end

  defp build("date_poll", _key, ast) do
    dates = unique_key(ast, "candidate_dates")
    votes = unique_key(ast, "date_votes")
    load = unique_action(ast, "load_" <> votes)

    {%{
       "type" => "DatePoll",
       "collection" => votes,
       "options" => "$state.#{dates}",
       "empty" => %{"icon" => "calendar", "title" => "No dates yet", "subtitle" => "Add a few and let everyone vote."}
     }, %{dates => [], votes => []},
     %{
       "actions" => %{load => %{"type" => "collection_query", "collection" => votes, "target" => votes}},
       "on_mount" => [load]
     }}
  end

  # ── THE GROUP PICKS (Autogenesis.GroupPicks) ─────────────────────────────
  #
  # The three votes the platform puts on a page BY ITSELF when a host says
  # "the group picks" — the day, the repeating night, the place. Not palette
  # tiles (they are not in `raw_palette/0`, so nothing offers them): the
  # platform inserts them through the same `Draft.apply_node_op/5` door an
  # owner's add-block uses, which is the whole argument for deterministic —
  # if a host can add a working vote in edit mode, the backend can.
  #
  # Each arrives as a SECTION with its own heading, because it lands directly
  # under the opening of a page the model wrote around something else, and a
  # bare poll between two headed sections reads as a stray widget.

  defp build("group_pick_day", _key, ast) do
    {poll, seeds, extras} = build("date_poll", nil, ast)
    target = unique_key(ast, "picked_date")

    poll =
      poll
      |> Map.put("date_target", target)
      |> Map.put("title", "Which of these works?")

    {%{
       "type" => "Section",
       "role" => "schedule",
       "eyebrow" => "Still open",
       "title" => "When are we doing this?",
       "children" => [poll]
     }, Map.put(seeds, target, ""), extras}
  end

  defp build("group_pick_night", _key, ast) do
    marks = unique_key(ast, "night_marks")
    target = unique_key(ast, "picked_night")
    mark = unique_action(ast, "mark_" <> marks)
    unmark = unique_action(ast, "unmark_" <> marks)

    {%{
       "type" => "Section",
       "role" => "schedule",
       "eyebrow" => "Still open",
       "title" => "Which night works every time?",
       "children" => [
         %{
           "type" => "AvailabilityGrid",
           "data_source" => "$state.#{marks}",
           "days" => ~w(Mon Tue Wed Thu Fri Sat Sun),
           "slot_field" => "slot",
           "name_field" => "name",
           "member_field" => "member",
           "mark_action" => mark,
           "unmark_action" => unmark,
           "slot_target" => target,
           "title" => "Tap every night you could make",
           "empty" => %{
             "icon" => "calendar",
             "title" => "Nobody has marked a night yet",
             "subtitle" => "Tap the nights that work and you're first on the board."
           }
         }
       ]
     }, %{marks => [], target => ""},
     %{
       "actions" => %{
         mark => %{
           "type" => "array_upsert",
           "target" => marks,
           "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
           "value_source" => %{
             "slot" => "$action_payload.slot",
             "name" => "$context.caller_name",
             "member" => "$context.caller_id"
           }
         },
         unmark => %{
           "type" => "array_remove",
           "target" => marks,
           "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"}
         }
       }
     }}
  end

  # THE PLACE VOTE (owner, Sep 25 2026): a PlaceVote – the platform draws it
  # and writes every row (`Autogenesis.PlaceVote`), like the day vote's
  # DatePoll. It used to be the reunion exemplar's pointer vote built from
  # lists and the page's own actions, and a place vote is the platform's to
  # own now: who voted is an audience, and a vote asks for a name and an email.
  # The page declares the collection and loads it, as it does a DatePoll's.
  defp build("group_pick_place", _key, ast) do
    votes = unique_key(ast, "place_votes")
    load = unique_action(ast, "load_" <> votes)

    {%{
       "type" => "Section",
       "role" => "location",
       "eyebrow" => "Still open",
       "title" => "Where should we go?",
       "hidden_when" => "$context.event.venue",
       "children" => [
         %{
           "type" => "PlaceVote",
           "collection" => votes,
           "empty" => %{
             "icon" => "location",
             "title" => "Nowhere on the list yet",
             "subtitle" => "Put the first idea up and everyone can vote on it."
           }
         }
       ]
     }, %{votes => []},
     %{
       "actions" => %{load => %{"type" => "collection_query", "collection" => votes, "target" => votes}},
       "on_mount" => [load]
     }}
  end

  # THE FORECAST FOR THE EVENT'S OWN DAY AND PLACE: a WeatherCard over the
  # platform's weather topic, read at the event's coordinates – the platform
  # points it at the event's day and labels it ("Saturday's forecast", "How
  # it was" after). Loaded for everyone on open, like every exemplar's.
  defp build("weather", _key, ast) do
    k = unique_key(ast, "weather")
    load = unique_action(ast, "load_" <> k)

    {%{
       "type" => "Section",
       "eyebrow" => "Forecast",
       "title" => "The weather on the day",
       "children" => [%{"type" => "WeatherCard", "data_source" => "$state.#{k}"}]
     }, %{k => %{}},
     %{
       "actions" => %{
         load => %{
           "type" => "fetch_data",
           "topic" => "weather",
           "target" => k,
           "params" => %{"lat" => "$context.event.lat", "lon" => "$context.event.lon", "name" => "$context.event.venue"},
           "open_to" => "everyone"
         }
       },
       "on_mount" => [load]
     }}
  end

  defp build("signup_slots", _key, ast) do
    k = unique_key(ast, "slots")
    take = unique_action(ast, "take_" <> k)
    free = unique_action(ast, "free_" <> k)
    release = unique_action(ast, "release_" <> k)

    {%{
       "type" => "SlotBoard",
       "data_source" => "$state.#{k}",
       "book_action" => take,
       "free_action" => free,
       "booked_fields" => ["name"],
       # DAYS-AND-SLOTS-PLAN §B8: who booked it as an IDENTITY (taking a slot
       # writes $context.caller_id into "who") and when it is (the host's
       # slot editor sets "at") – so a booking is a commitment Mimi reads.
       "who_key" => "who",
       "at_key" => "at",
       # MANUAL-LIFECYCLE-AUDIT F30: the booker sees their own slot and can
       # give that one back while staying Going.
       "release_action" => release
     }, %{k => []},
     %{
       "actions" => %{
         # Taking a slot is a compare-and-set: only while it is still free.
         take => %{
           "type" => "array_update",
           "target" => k,
           "match" => %{"id" => "$action_payload.id", "available" => true},
           "update_payload" => %{"available" => false, "name" => "$context.caller_name", "who" => "$context.caller_id"},
           "open_to" => "everyone"
         },
         free => %{
           "type" => "array_update",
           "target" => k,
           "match_key" => "id",
           "match_value" => "$action_payload.id",
           "update_payload" => %{"available" => true, "name" => "", "who" => ""},
           "host_only" => true
         },
         # The booker's own release: only the row whose "who" is the caller
         # (the hosts pass, as on every own_only op).
         release => %{
           "type" => "array_update",
           "target" => k,
           "match_key" => "id",
           "match_value" => "$action_payload.id",
           "update_payload" => %{"available" => true, "name" => "", "who" => ""},
           "own_only" => true,
           "own_field" => "who",
           "open_to" => "everyone"
         }
       }
     }}
  end

  # EVENT — the platform's own primitives, which is exactly why they insert
  # instantly: the RSVP answers ride every join (`rsvp_payload/2`) and NextUp
  # reads $context.event, so neither needs a key, a collection or an action.
  defp build("rsvp", _key, _ast), do: {%{"type" => "Rsvp"}, %{}}

  defp build("next_up", _key, _ast), do: {%{"type" => "NextUp"}, %{}}

  # The renderer gives the OWNER a paste-your-link card while the bound key is
  # empty and shows nothing to anyone else, so an empty insert is not a dead
  # button.
  defp build("pay_link", key, ast) do
    k = unique_key(ast, "payment_link")
    kl = key.()

    {%{"type" => "PayButton", "link" => "$state.#{k}", "label" => "$state.#{kl}"},
     %{k => "", kl => "Chip in"}}
  end

  defp build("media_card", _key, ast) do
    k = unique_key(ast, "featured_media")
    {%{"type" => "MediaCard", "bind" => k, "kind" => "auto", "variant" => "row"}, %{k => ""}}
  end

  # Currently's bind must resolve to a bare $state name — the renderer
  # refuses a $local one, because the owner's picks are the whole point and
  # they have to be visible to everybody.
  defp build("currently", _key, ast) do
    k = unique_key(ast, "currently")
    {%{"type" => "Currently", "bind" => k, "empty" => "Nothing here yet."}, %{k => []}}
  end

  # ==========================================================================
  # LAYOUT
  # ==========================================================================

  defp build("band", key, _ast) do
    kt = key.()
    kb = key.()

    {%{
       "type" => "Band",
       "background" => "surface",
       "pad_y" => "relaxed",
       "children" => [
         %{"type" => "Heading", "level" => 2, "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{kb}"}
       ]
     }, %{kt => "New band", kb => "Write something here."}}
  end

  defp build("row", key, _ast) do
    k1 = key.()
    k2 = key.()

    {%{
       "type" => "Flex",
       "direction" => "row",
       "gap" => "normal",
       "align" => "start",
       "stack_mobile" => true,
       "children" => [
         %{"type" => "Text", "content" => "$state.#{k1}"},
         %{"type" => "Text", "content" => "$state.#{k2}"}
       ]
     }, %{k1 => "Left side.", k2 => "Right side."}}
  end

  defp build("container", key, _ast) do
    k = key.()

    {%{
       "type" => "Container",
       "padding" => "normal",
       "children" => [%{"type" => "Text", "content" => "$state.#{k}"}]
     }, %{k => "Group things in here."}}
  end

  # No `bind` and no `toggle_action`: the renderer then owns the open/closed
  # state as ephemeral, which is both correct (nobody else needs to read
  # whether you have a panel open) and what makes this insertable instantly.
  defp build("accordion", key, _ast) do
    kt = key.()
    kb = key.()

    {%{
       "type" => "Accordion",
       "title" => "$state.#{kt}",
       "children" => [%{"type" => "Text", "content" => "$state.#{kb}"}]
     }, %{kt => "Tap to expand", kb => "The answer goes here."}}
  end

  defp build("hero", key, _ast) do
    kt = key.()
    ks = key.()

    {%{
       "type" => "HeroCard",
       "title" => "$state.#{kt}",
       "subtitle" => "$state.#{ks}",
       "height" => 220,
       "scrim" => 0.35
     }, %{kt => "Headline", ks => "One line of context underneath."}}
  end

  # "back": false explicitly. Left absent, PageHeader paints a Back control
  # whenever the screen stack is non-empty — harmless, but a decorative
  # header that sometimes sprouts navigation is not a predictable insert.
  defp build("page_header", key, _ast) do
    ko = key.()
    kt = key.()
    ks = key.()

    {%{
       "type" => "PageHeader",
       "overline" => "$state.#{ko}",
       "title" => "$state.#{kt}",
       "subtitle" => "$state.#{ks}",
       "back" => false
     }, %{ko => "Overline", kt => "Page title", ks => "A short subtitle."}}
  end

  # ==========================================================================
  # DATA — literals and owner-fillable text only. No data_source anywhere in
  # this section; that binding is the line between instant and Mimi.
  # ==========================================================================

  defp build("stat", key, _ast) do
    kl = key.()
    kv = key.()
    kc = key.()

    {%{
       "type" => "Stat",
       "label" => "$state.#{kl}",
       "value" => "$state.#{kv}",
       "caption" => "$state.#{kc}"
     }, %{kl => "Label", kv => "0", kc => "since launch"}}
  end

  # StatRow expands its items into StatCards. The item props resolve like any
  # others, so binding each one to its own _c key keeps all six slots
  # tap-editable. Deliberately no source/where/sum keys in the items — those
  # are the inline-aggregation path and would make this a data binding.
  defp build("stat_row", key, _ast) do
    ks = for _ <- 1..6, do: key.()
    [l1, v1, l2, v2, l3, v3] = ks

    {%{
       "type" => "StatRow",
       "items" => [
         %{"label" => "$state.#{l1}", "value" => "$state.#{v1}"},
         %{"label" => "$state.#{l2}", "value" => "$state.#{v2}"},
         %{"label" => "$state.#{l3}", "value" => "$state.#{v3}"}
       ]
     },
     %{
       l1 => "First",
       v1 => "0",
       l2 => "Second",
       v2 => "0",
       l3 => "Third",
       v3 => "0"
     }}
  end

  # Literal items rather than _c bindings: KeyValue rows have their own
  # owner-edit slots (items_N_label), so literals are the MORE editable
  # choice here — and they keep the state map from growing six keys deep for
  # what is visually one block.
  defp build("key_value", _key, _ast) do
    {%{
       "type" => "KeyValue",
       "items" => [
         %{"label" => "Where", "value" => "Add a value"},
         %{"label" => "When", "value" => "Add a value"},
         %{"label" => "Who", "value" => "Add a value"}
       ]
     }, %{}}
  end

  defp build("steps", _key, _ast) do
    {%{"type" => "Steps", "steps" => ["First", "Second", "Third"], "current" => 0}, %{}}
  end

  defp build("gauge", key, _ast) do
    k = key.()
    {%{"type" => "Gauge", "value" => 60, "min" => 0, "max" => 100, "label" => "$state.#{k}"}, %{k => "Progress"}}
  end

  defp build("progress", _key, _ast) do
    {%{"type" => "ProgressBar", "value" => 40, "max" => 100, "tone" => "accent"}, %{}}
  end

  # The target date is seeded into state rather than baked into the node, so
  # the owner can retarget it by tapping the block instead of re-adding it.
  # A hardcoded date is a block that quietly reads "0 days" forever.
  defp build("countdown_to", key, _ast) do
    kd = key.()
    kl = key.()

    {%{"type" => "Countdown", "to" => "$state.#{kd}", "label" => "$state.#{kl}"},
     %{kd => "2027-01-01", kl => "Counting down to"}}
  end

  # QRCode shrinks to nothing on empty data, so unlike Image there is no
  # blank-and-let-the-owner-fill-it option — it gets a real placeholder.
  defp build("qrcode", key, _ast) do
    kd = key.()
    kc = key.()

    {%{"type" => "QRCode", "data" => "$state.#{kd}", "caption" => "$state.#{kc}"},
     %{kd => "https://example.com", kc => "Scan me"}}
  end

  # A bare $state array bound to `items` is owner-editable in place — add and
  # remove tags without an action, through the platform's own field-update
  # path.
  defp build("chips", _key, ast) do
    k = unique_key(ast, "tags")
    {%{"type" => "ChipGroup", "items" => "$state.#{k}"}, %{k => ["First", "Second", "Third"]}}
  end

  # A literal array in state, not a collection: the resolver passes a plain
  # list straight through, so this is a hand-kept timeline the owner edits,
  # with no query and no wiring.
  defp build("timeline", _key, ast) do
    k = unique_key(ast, "timeline")

    {%{"type" => "Timeline", "data_source" => "$state.#{k}", "empty" => "Nothing on the timeline yet."},
     %{
       k => [
         %{"title" => "First thing", "subtitle" => "Add the details"},
         %{"title" => "Next thing", "subtitle" => "Add the details"}
       ]
     }}
  end

  # ==========================================================================
  # SOCIAL — the same contract as StickerWall: one node, and the composer,
  # identity stamping and owner moderation all live in the renderer and the
  # channel. Zero action wiring, so they insert instantly.
  # ==========================================================================

  # ONE BOOK PER EVENT. A page that already keeps a guestbook (The Send-Off's
  # after page keeps "messages") gets a second door onto the same book, never
  # a second book: the notes written on the plans page were missing from the
  # after page, where "they are going to read this" (WALK-LOG Journey 39,
  # Found broken 3). The title is the host's words from the first frame.
  defp build("guestbook", key, ast) do
    t = key.()

    {collection, seeds} =
      case existing_guestbook(ast) do
        nil -> {"guestbook", %{"guestbook" => []}}
        c -> {c, %{}}
      end

    {%{
       "type" => "Guestbook",
       "collection" => collection,
       "title" => "$state.#{t}",
       "placeholder" => "Leave a note…",
       "empty" => "No notes yet – be the first."
     }, Map.put(seeds, t, "Sign the guestbook")}
  end

  defp build("qabox", _key, _ast) do
    {%{
       "type" => "QABox",
       "collection" => "questions",
       "title" => "Questions",
       "placeholder" => "Ask anything…",
       "empty" => "No questions yet."
     }, %{"questions" => []}}
  end

  # Reads $profile.owner.* only — no state, no actions. Non-owners see
  # nothing until the owner fills a handle; the owner sees "Add your …" chips
  # in place, which is the fill flow.
  defp build("social_row", _key, _ast) do
    {%{"type" => "SocialRow", "fields" => ["instagram", "tiktok", "venmo"], "show_labels" => false},
     %{}}
  end

  # ==========================================================================
  # PLAY — renderer-owned state machines. Every one of these omits `bind` and
  # `action_id` on purpose: with them these components become shared-score
  # apps that need wiring, and without them they are complete on the first
  # frame. Anyone who wants the shared version asks Mimi for it.
  # ==========================================================================

  defp build("timer", _key, _ast), do: {%{"type" => "Timer", "duration" => 300}, %{}}

  defp build("interval_timer", _key, _ast) do
    {%{"type" => "IntervalTimer", "work" => 30, "rest" => 15, "rounds" => 8}, %{}}
  end

  defp build("calculator", _key, _ast), do: {%{"type" => "Calculator"}, %{}}

  defp build("dice", _key, _ast) do
    {%{"type" => "DiceRoller", "dice" => 2, "sides" => 6, "allow_hold" => true}, %{}}
  end

  defp build("spinwheel", _key, ast) do
    k = unique_key(ast, "wheel_options")

    {%{
       "type" => "SpinWheel",
       "options" => "$state.#{k}",
       "variant" => "wheel",
       "button_label" => "Spin",
       "empty" => "Add some options to spin."
     }, %{k => ["First", "Second", "Third", "Fourth"]}}
  end

  defp build("tictactoe", _key, _ast) do
    {%{"type" => "TicTacToe", "x_label" => "X", "o_label" => "O"}, %{}}
  end

  defp build("connectfour", _key, _ast) do
    {%{"type" => "ConnectFour", "x_label" => "Red", "o_label" => "Yellow"}, %{}}
  end

  defp build("minesweeper", _key, _ast) do
    {%{"type" => "Minesweeper", "rows" => 9, "cols" => 9, "mines" => 10}, %{}}
  end

  defp build("sliding_puzzle", _key, _ast), do: {%{"type" => "SlidingPuzzle", "size" => 3}, %{}}

  defp build("memory", _key, _ast) do
    {%{"type" => "MemoryGrid", "pairs" => 8, "columns" => 4}, %{}}
  end

  defp build("carddeck", _key, _ast) do
    {%{"type" => "CardDeck", "count" => 52, "reshuffle" => true}, %{}}
  end

  defp build("slide_merge", _key, _ast) do
    {%{"type" => "SlideMergeGrid", "size" => 4, "win_value" => 2048}, %{}}
  end

  # ==========================================================================
  # READY DESIGNS (see `@designs`). The part's own id above stays its default
  # design; these are the other looks. Every visible word is a `_c*` seed
  # (tap-to-edit) or a label ScaffoldCopy translates; every picture is an
  # Image bound to a fresh `$state` key, which is what gives the host the
  # renderer's "Add a photo" tile in edit mode (a literal src never does).
  # ==========================================================================

  # ── the cover ─────────────────────────────────────────────────────────────

  defp build("hero.photo", key, ast) do
    photo = unique_key(ast, "cover_photo")
    ko = key.()
    kt = key.()
    ks = key.()

    {%{
       "type" => "Flex",
       "direction" => "column",
       "gap" => "snug",
       "children" => [
         %{"type" => "Image", "src" => "$state.#{photo}", "aspect" => "wide", "fit" => "cover", "radius" => "large"},
         %{"type" => "Overline", "content" => "$state.#{ko}", "tone" => "accent"},
         %{"type" => "Heading", "level" => 1, "display" => true, "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{ks}", "tone" => "muted"}
       ]
     }, %{photo => "", ko => "You're invited", kt => "Headline", ks => "One line of context underneath."}}
  end

  defp build("hero.split", key, ast) do
    photo = unique_key(ast, "cover_photo")
    ko = key.()
    kt = key.()
    ks = key.()

    {%{
       "type" => "Flex",
       "direction" => "row",
       "gap" => "relaxed",
       "align" => "center",
       "stack_mobile" => true,
       "children" => [
         %{
           "type" => "Image",
           "src" => "$state.#{photo}",
           "aspect" => "square",
           "fit" => "cover",
           "radius" => "large",
           "expanded" => true
         },
         %{
           "type" => "Flex",
           "direction" => "column",
           "gap" => "tight",
           "expanded" => true,
           "children" => [
             %{"type" => "Overline", "content" => "$state.#{ko}", "tone" => "accent"},
             %{"type" => "Heading", "level" => 1, "content" => "$state.#{kt}"},
             %{"type" => "Text", "content" => "$state.#{ks}", "tone" => "muted"}
           ]
         }
       ]
     }, %{photo => "", ko => "You're invited", kt => "Headline", ks => "One line of context underneath."}}
  end

  # A CONTAINER, NOT A FLEX (journey 10, Oct 1 2026): its three lines were a
  # Flex with no padding, so every pixel of it was one of the lines – a host
  # could move a line but never the header, which landed under the date and
  # stayed there. A Container's padding is its own, so pointing at the edge
  # (or "↖ Group" on a device) takes the whole header, and its arrows move it.
  defp build("hero.type", key, _ast) do
    ko = key.()
    kt = key.()
    ks = key.()

    {%{
       "type" => "Container",
       "padding" => "normal",
       "children" => [
         %{"type" => "Overline", "content" => "$state.#{ko}", "tone" => "accent", "align" => "center"},
         %{"type" => "Heading", "level" => 1, "display" => true, "align" => "center", "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{ks}", "tone" => "muted", "align" => "center"}
       ]
     }, %{ko => "You're invited", kt => "Headline", ks => "One line of context underneath."}}
  end

  # A Band with a ground is also what the page's masthead rule looks for: led
  # with, and with event artwork, the artwork becomes its background.
  defp build("page_header.band", key, _ast) do
    ko = key.()
    kt = key.()
    ks = key.()

    {%{
       "type" => "Band",
       "background" => "accent-soft",
       "pad_y" => "relaxed",
       "children" => [
         %{"type" => "Overline", "content" => "$state.#{ko}", "tone" => "accent"},
         %{"type" => "Heading", "level" => 1, "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{ks}", "tone" => "muted"}
       ]
     }, %{ko => "Overline", kt => "Page title", ks => "A short subtitle."}}
  end

  defp build("page_header.rule", key, _ast) do
    kt = key.()
    ks = key.()

    {%{
       "type" => "Flex",
       "direction" => "column",
       "gap" => "tight",
       "children" => [
         %{"type" => "Heading", "level" => 2, "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{ks}", "tone" => "muted"},
         %{"type" => "Divider"}
       ]
     }, %{kt => "Page title", ks => "A short subtitle."}}
  end

  # ── the schedule ──────────────────────────────────────────────────────────
  #
  # Every design keeps the SAME Agenda node the default inserts, because that
  # node is what the host's row editor attaches to (HostEditors has an Agenda
  # policy and nothing for a Timeline or a List) — a schedule the host cannot
  # edit on the page is a poster. The designs differ in what frames it.

  defp build("schedule.titled", key, ast) do
    {agenda, seeds, extras} = build("schedule", key, ast)
    ke = key.()
    kt = key.()
    kb = key.()

    {%{
       "type" => "Section",
       "role" => "schedule",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => [%{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted"}, agenda]
     }, Map.merge(seeds, %{ke => "The plan", kt => "How it runs", kb => "Times may move a little on the day."}),
     extras}
  end

  defp build("schedule.split", key, ast) do
    {agenda, seeds, extras} = build("schedule", key, ast)
    ke = key.()
    kt = key.()
    kb = key.()

    {%{
       "type" => "Section",
       "role" => "schedule",
       "children" => [
         %{
           "type" => "Flex",
           "direction" => "row",
           "gap" => "relaxed",
           "align" => "start",
           "stack_mobile" => true,
           "children" => [
             %{
               "type" => "Flex",
               "direction" => "column",
               "gap" => "tight",
               "children" => [
                 %{"type" => "Overline", "content" => "$state.#{ke}", "tone" => "accent"},
                 %{"type" => "Heading", "level" => 2, "content" => "$state.#{kt}"},
                 %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted"}
               ]
             },
             Map.put(agenda, "expanded", true)
           ]
         }
       ]
     }, Map.merge(seeds, %{ke => "The plan", kt => "How it runs", kb => "Times may move a little on the day."}),
     extras}
  end

  defp build("schedule.band", key, ast) do
    {agenda, seeds, extras} = build("schedule", key, ast)
    kt = key.()
    kb = key.()

    {%{
       "type" => "Band",
       "background" => "accent-soft",
       "pad_y" => "relaxed",
       "children" => [
         %{"type" => "Heading", "level" => 2, "align" => "center", "content" => "$state.#{kt}"},
         %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted", "align" => "center"},
         agenda
       ]
     }, Map.merge(seeds, %{kt => "How it runs", kb => "Times may move a little on the day."}), extras}
  end

  # ── the bring list ────────────────────────────────────────────────────────
  #
  # THE BRING LIST IS A CLAIM LIST (the doctrine's words): the rows, the claim,
  # the release and the top-level `claims` pointer, or it is a poster. All of
  # it comes from `bring_wiring/1`, so the three looks cannot come apart on
  # what a claim is:
  #
  #   claim     compare-and-set — only while nobody holds the row, open to
  #             every guest; a second tap on a taken row matches nothing and
  #             the platform tells them it just went
  #   release   the holder only (own_only + own_field on the action AND on the
  #             control — own_field defaults to created_by, which a claim row
  #             does not carry)
  #   add/remove  the hosts'
  #
  # One-per-row shape with the holder's id beside their name, so the platform
  # can address the person who said they would bring something.

  defp build("bring_list", key, ast), do: bring_design(:cards, key, ast)
  defp build("bring_list.rows", key, ast), do: bring_design(:rows, key, ast)
  defp build("bring_list.progress", key, ast), do: bring_design(:progress, key, ast)

  # ── the poll ──────────────────────────────────────────────────────────────
  #
  # One vote each, through the platform's `vote` action (keyed on the caller
  # server-side: tap once to vote, the same choice again to take it back, a
  # different one to move it), and the page's `poll` pointer so the desk can
  # say what is winning. Wiring in `poll_wiring/1`, shared by every look.

  defp build("poll", key, ast), do: poll_design(:bars, key, ast)
  defp build("poll.cards", key, ast), do: poll_design(:cards, key, ast)
  defp build("poll.chips", key, ast), do: poll_design(:chips, key, ast)

  # ── split costs (TOURNAMENT-AND-MONEY-RULINGS §3, Oct 3 2026) ─────────────
  #
  # Who paid what, who owes whom in the fewest payments, Mark paid on each:
  # the platform's Settlement over everyone going, placed by hand like the
  # poll and the bring list (it was a Mimi tile, so a host working by hand
  # could not add it at all – walk, Journey 34). A page that already logs
  # costs with who paid (a trip's budget) is split as it is; anything else
  # gets a costs list of its own above the settle-up.
  defp build("split_costs", key, ast), do: split_costs_design(key, ast)

  # ── the FAQ: the host's own questions, all words they write ──────────────

  defp build("faq", key, _ast) do
    {ke, kt, head_seeds} = faq_head(key)
    {pairs, seeds} = faq_pairs(key)

    {%{
       "type" => "Section",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" =>
         for {q, a} <- pairs do
           %{"type" => "Accordion", "title" => "$state.#{q}", "children" => [%{"type" => "Text", "content" => "$state.#{a}"}]}
         end
     }, Map.merge(head_seeds, seeds)}
  end

  defp build("faq.open", key, _ast) do
    {ke, kt, head_seeds} = faq_head(key)
    {pairs, seeds} = faq_pairs(key)

    rows =
      pairs
      |> Enum.map(fn {q, a} ->
        %{
          "type" => "Flex",
          "direction" => "column",
          "gap" => "xtight",
          "children" => [
            %{"type" => "Text", "content" => "$state.#{q}", "weight" => "semibold"},
            %{"type" => "Text", "content" => "$state.#{a}", "tone" => "muted"}
          ]
        }
      end)
      |> Enum.intersperse(%{"type" => "Divider"})

    {%{"type" => "Section", "eyebrow" => "$state.#{ke}", "title" => "$state.#{kt}", "children" => rows},
     Map.merge(head_seeds, seeds)}
  end

  defp build("faq.cards", key, _ast) do
    {ke, kt, head_seeds} = faq_head(key)
    {pairs, seeds} = faq_pairs(key)

    {%{
       "type" => "Section",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => [
         %{
           "type" => "Flex",
           "direction" => "row",
           "gap" => "normal",
           "align" => "start",
           "stack_mobile" => true,
           "children" =>
             for {q, a} <- pairs do
               %{
                 "type" => "Card",
                 "variant" => "surface",
                 "expanded" => true,
                 "children" => [
                   %{"type" => "Heading", "level" => 3, "content" => "$state.#{q}"},
                   %{"type" => "Text", "content" => "$state.#{a}", "tone" => "muted"}
                 ]
               }
             end
         }
       ]
     }, Map.merge(head_seeds, seeds)}
  end

  # Seeded `_c*` bindings rather than the `key_value` recipe's literals: a
  # KeyValue row's value is not a prop the event's-language table reads, so a
  # literal answer would stay English on a Spanish event. Tap-to-edit works
  # the same on either (the renderer edits the bound key).
  defp build("faq.short", key, _ast) do
    {ke, kt, head_seeds} = faq_head(key)
    {pairs, seeds} = faq_pairs(key)

    {%{
       "type" => "Section",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => [
         %{
           "type" => "KeyValue",
           "items" => for({q, a} <- pairs, do: %{"label" => "$state.#{q}", "value" => "$state.#{a}"})
         }
       ]
     }, Map.merge(head_seeds, seeds)}
  end

  defp build("availability", _key, ast) do
    # An independent availability poll does not settle the event's schedule.
    {section, seeds, extras} = build("group_pick_night", nil, ast)
    [grid] = section["children"]
    {Map.delete(grid, "slot_target"), Map.delete(seeds, grid["slot_target"]), extras}
  end

  defp build("map", _key, _ast), do: {%{"type" => "Map", "markers" => "$context.event.markers"}, %{}}
  defp build("countdown", _key, _ast), do: {%{"type" => "Countdown", "to" => "$context.event.date", "visible_when" => "$context.event.date"}, %{}}

  defp build(id, _key, ast) do
    Autogenesis.AuthoringRecipes.build(id, &unique_key(ast, &1), &unique_action(ast, &1))
  end


  # A readable, collision-free state key for the recipes whose binding the
  # owner will see and edit ("photos", "tags", "timeline"). The `_c<N>`
  # allocator is deliberately not reused here: those keys are the content
  # convention for tap-to-edit TEXT, and a `_c7` holding an array of photos
  # reads as a bug to everything downstream that assumes otherwise.
  #
  # Same crude-but-total scan as the content allocator: the whole encoded
  # document, base and every fork, because a fork carries its own state and a
  # key that is free in the base may not be free there.
  defp unique_key(ast, base) do
    doc = Jason.encode!(ast)

    if key_free?(doc, base) do
      base
    else
      Enum.find_value(2..99, "#{base}_new", fn n ->
        candidate = "#{base}#{n}"
        if key_free?(doc, candidate), do: candidate
      end)
    end
  end

  defp key_free?(doc, candidate) do
    not (String.contains?(doc, "\"#{candidate}\"") or String.contains?(doc, "$state.#{candidate}"))
  end

  # An action name nothing in the document already uses.
  defp unique_action(ast, base) do
    taken = Map.get(ast, "actions") || %{}

    if Map.has_key?(taken, base) do
      Enum.find_value(2..99, base <> "_new", fn n ->
        candidate = "#{base}#{n}"
        if Map.has_key?(taken, candidate), do: nil, else: candidate
      end)
    else
      base
    end
  end

  # ==========================================================================
  # READY DESIGNS — the shared halves
  # ==========================================================================

  defp faq_head(key) do
    ke = key.()
    kt = key.()
    {ke, kt, %{ke => "Good to know", kt => "Questions and answers"}}
  end

  defp faq_pairs(key) do
    Enum.map_reduce(@faq_starters, %{}, fn {q, a}, seeds ->
      kq = key.()
      ka = key.()
      {{kq, ka}, Map.merge(seeds, %{kq => q, ka => a})}
    end)
  end

  # ── bring list ────────────────────────────────────────────────────────────

  defp bring_design(look, key, ast) do
    w = bring_wiring(ast)
    ke = key.()
    kt = key.()
    kb = key.()

    list =
      case look do
        :cards ->
          %{
            "type" => "List",
            "data_source" => "$state.#{w.rows}",
            "gap" => "tight",
            "empty" => bring_empty(),
            "template" => %{
              "type" => "Card",
              "variant" => "surface",
              "padding" => "snug",
              "children" => [bring_row(w)]
            }
          }

        # The quieter looks use the platform's own list row, whose per-row
        # actions honour visible_when and own_only exactly like a Button.
        :rows ->
          %{
            "type" => "List",
            "variant" => "grouped",
            "data_source" => "$state.#{w.rows}",
            "empty" => bring_empty(),
            "template" => %{
              "type" => "ListRow",
              "title" => "$item.label",
              "subtitle" => "$item.claimed_by_name",
              "actions" => bring_actions(w)
            }
          }

        :progress ->
          %{
            "type" => "List",
            "data_source" => "$state.#{w.rows}",
            "gap" => "tight",
            "empty" => bring_empty(),
            "template" => %{
              "type" => "ListRow",
              "title" => "$item.label",
              "stripe" => true,
              "subtitle" => "$item.claimed_by_name",
              "actions" => bring_actions(w)
            }
          }
      end

    lead =
      case look do
        :progress ->
          [
            %{
              "type" => "ProgressBar",
              "source" => "$state.#{w.key}",
              "of" => "$state.#{w.key}",
              "where" => %{"claimed" => true},
              "tone" => "success"
            },
            %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted", "size" => "sm"}
          ]

        _ ->
          [%{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted"}]
      end

    section = %{
      "type" => "Section",
      "role" => "stuff",
      "title" => "$state.#{kt}",
      "children" => lead ++ [list, bring_host_form(w)]
    }

    # The simple list goes without the small label over its title – the
    # quietest of the three.
    {section, seeds} =
      if look == :rows,
        do: {section, %{kt => "What to bring", kb => "Claim something and everyone sees it's covered."}},
        else:
          {Map.put(section, "eyebrow", "$state.#{ke}"),
           %{ke => "Bring list", kt => "What to bring", kb => "Claim something and everyone sees it's covered."}}

    {section, Map.put(seeds, w.key, []), w.extras}
  end

  defp bring_empty do
    %{"icon" => "cart", "title" => "Nothing on the list yet", "subtitle" => "Add the first thing and guests can claim it."}
  end

  # One row: the thing, who has it, and the three buttons — claim while it is
  # free, hand it back when it is yours, take it off the list when you host.
  # The holder shows as a badge with their NAME and no sentence around it, so
  # there are no words here a Spanish event would get in English.
  defp bring_row(w) do
    # align start: the name badge hugs the name instead of stretching across.
    words = %{
      "type" => "Flex",
      "direction" => "column",
      "gap" => "xtight",
      "align" => "start",
      "expanded" => true,
      "children" => [
        %{"type" => "Text", "content" => "$item.label", "weight" => "semibold"},
        %{"type" => "Badge", "content" => "$item.claimed_by_name", "tone" => "success", "visible_when" => "$item.claimed"}
      ]
    }

    buttons = %{
      "type" => "Flex",
      "direction" => "row",
      "gap" => "tight",
      "align" => "center",
      "wrap" => true,
      "children" => [
        %{
          "type" => "Button",
          "label" => "I'll bring it",
          "variant" => "secondary",
          "size" => "sm",
          "action_id" => w.claim,
          "action_payload" => "$item.id",
          "hidden_when" => "$item.claimed"
        },
        %{
          "type" => "Button",
          "label" => "Hand it back",
          "variant" => "ghost",
          "size" => "sm",
          "action_id" => w.release,
          "action_payload" => "$item.id",
          "visible_when" => "$item.is_mine",
          "own_only" => true,
          "own_field" => "claimed_by"
        },
        %{
          "type" => "Button",
          "label" => "Remove",
          "variant" => "ghost",
          "size" => "sm",
          "action_id" => w.remove,
          "action_payload" => "$item.id",
          "visible_when" => "$context.is_host",
          "confirm" => "Take this off the list?"
        }
      ]
    }

    %{
      "type" => "Flex",
      "direction" => "row",
      "gap" => "snug",
      "align" => "center",
      "justify" => "between",
      "children" => [words, buttons]
    }
  end

  # The same three controls as ListRow actions, for the list-row looks. The
  # hosts' remove is a bin glyph here: a row's actions share under half its
  # width, and three worded pills broke "Remove" in two on a device.
  defp bring_actions(w) do
    [
      %{"label" => "I'll bring it", "action_id" => w.claim, "action_payload" => "$item.id", "hidden_when" => "$item.claimed"},
      %{
        "label" => "Hand it back",
        "action_id" => w.release,
        "action_payload" => "$item.id",
        "visible_when" => "$item.is_mine",
        "own_only" => true,
        "own_field" => "claimed_by"
      },
      %{
        "icon" => "trash",
        "label" => "Remove",
        "action_id" => w.remove,
        "action_payload" => "$item.id",
        "visible_when" => "$context.is_host",
        "confirm" => "Take this off the list?"
      }
    ]
  end

  defp bring_host_form(w) do
    %{
      "type" => "Flex",
      "direction" => "row",
      "gap" => "snug",
      "align" => "center",
      "visible_when" => "$context.is_host",
      "children" => [
        %{"type" => "TextInput", "bind" => "$local.#{w.draft}", "placeholder" => "Add something to bring", "expanded" => true},
        %{
          "type" => "Button",
          "label" => "Add",
          "icon" => "plus",
          "variant" => "secondary",
          "action_id" => w.add,
          "requires" => ["$local.#{w.draft}"]
        }
      ]
    }
  end

  defp bring_wiring(ast) do
    k = unique_key(ast, "bring_list")
    rows = unique_key(ast, k <> "_rows")
    draft = unique_key(ast, "new_bring_item")
    claim = unique_action(ast, "claim_" <> k)
    release = unique_action(ast, "release_" <> k)
    add = unique_action(ast, "add_to_" <> k)
    remove = unique_action(ast, "remove_from_" <> k)
    free = %{"claimed" => false, "claimed_by" => "", "claimed_by_name" => ""}

    extras = %{
      "local" => %{draft => ""},
      "derived_keys" => %{
        rows => %{
          "from" => "row_compute",
          "source" => k,
          "fields" => %{"is_mine" => "$item.claimed_by == $context.caller_id"}
        }
      },
      "actions" => %{
        # Compare-and-set: the row must still have no holder.
        claim => %{
          "type" => "array_update",
          "target" => k,
          "match" => %{"id" => "$action_payload", "claimed_by_name" => ""},
          "update_payload" => %{
            "claimed" => true,
            "claimed_by" => "$context.caller_id",
            "claimed_by_name" => "$context.caller_name"
          },
          "open_to" => "everyone"
        },
        release => %{
          "type" => "array_update",
          "target" => k,
          "match_key" => "id",
          "match_value" => "$action_payload",
          "update_payload" => free,
          "open_to" => "everyone",
          "own_only" => true,
          "own_field" => "claimed_by"
        },
        add => %{
          "type" => "array_push",
          "target" => k,
          "host_only" => true,
          "clear_bind" => "$local.#{draft}",
          "value_source" => Map.merge(%{"id" => "$generate_id", "label" => "$local.#{draft}"}, free)
        },
        remove => %{
          "type" => "array_remove",
          "target" => k,
          "host_only" => true,
          "match_key" => "id",
          "match_value" => "$action_payload"
        }
      },
      "pointers" => %{
        "claims" => %{"source" => k, "item" => "label", "holder" => "claimed_by_name", "holder_key" => "claimed_by"}
      }
    }

    %{key: k, rows: rows, draft: draft, claim: claim, release: release, add: add, remove: remove, extras: extras}
  end

  # ── poll ──────────────────────────────────────────────────────────────────

  defp poll_design(look, key, ast) do
    w = poll_wiring(ast)
    ke = key.()
    kt = key.()
    kb = key.()

    body =
      case look do
        :bars ->
          [
            %{"type" => "Poll", "data_source" => "$state.#{w.board}", "action_id" => w.vote, "empty" => poll_empty()},
            %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted", "size" => "sm"},
            poll_host_tools(w, true)
          ]

        :cards ->
          [
            %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted"},
            %{
              "type" => "List",
              "data_source" => "$state.#{w.board}",
              "gap" => "tight",
              "empty" => poll_empty(),
              "template" => poll_card(w)
            },
            poll_host_tools(w, false)
          ]

        :chips ->
          [
            %{"type" => "Text", "content" => "$state.#{kb}", "tone" => "muted"},
            %{
              "type" => "List",
              "direction" => "horizontal",
              "data_source" => "$state.#{w.board}",
              "gap" => "tight",
              "empty" => poll_empty(),
              "template" => %{
                "type" => "Chip",
                "label" => "$item.label ($item.votes)",
                "action_id" => w.vote,
                "action_payload" => %{"id" => "$item.id"},
                "selected" => "$item.my_pick"
              }
            },
            poll_host_tools(w, true)
          ]
      end

    {%{
       "type" => "Section",
       "role" => "updates",
       "eyebrow" => "$state.#{ke}",
       "title" => "$state.#{kt}",
       "children" => body
     },
     %{
       ke => "Quick vote",
       kt => "What do you think?",
       kb => "One vote each – tap it again to take it back.",
       w.options => [],
       w.votes => []
     }, w.extras}
  end

  defp poll_empty do
    %{"icon" => "bar_chart", "title" => "No choices yet", "subtitle" => "Add a few and everyone gets one vote."}
  end

  defp poll_card(w) do
    vote = fn label, variant ->
      %{
        "type" => "Button",
        "label" => label,
        "variant" => variant,
        "size" => "sm",
        "action_id" => w.vote,
        "action_payload" => %{"id" => "$item.id"}
      }
    end

    %{
      "type" => "Card",
      "variant" => "surface",
      "padding" => "snug",
      "children" => [
        %{
          "type" => "Flex",
          "direction" => "row",
          "gap" => "snug",
          "align" => "center",
          "justify" => "between",
          "children" => [
            %{
              "type" => "Flex",
              "direction" => "row",
              "gap" => "tight",
              "align" => "center",
              "expanded" => true,
              "children" => [
                %{"type" => "Text", "content" => "$item.label", "weight" => "semibold"},
                %{"type" => "Badge", "content" => "$item.votes", "tone" => "neutral"}
              ]
            },
            %{
              "type" => "Flex",
              "direction" => "row",
              "gap" => "tight",
              "align" => "center",
              "wrap" => true,
              "children" => [
                %{
                  "type" => "Match",
                  "value" => "$item.my_pick",
                  "cases" => %{"true" => vote.("Your pick", "primary"), "false" => vote.("Vote", "secondary")},
                  "default" => vote.("Vote", "secondary")
                },
                poll_remove_button(w)
              ]
            }
          ]
        }
      ]
    }
  end

  defp poll_remove_button(w) do
    %{
      "type" => "Button",
      "label" => "Remove",
      "variant" => "ghost",
      "size" => "sm",
      "action_id" => w.remove,
      "action_payload" => "$item.id",
      "visible_when" => "$context.is_host",
      "confirm" => "Take this choice and its votes off?"
    }
  end

  # The hosts' half: a box to add a choice, and — on the looks with no room
  # for a per-choice button — the choices again as chips with an ×.
  defp poll_host_tools(w, with_chips?) do
    add = %{
      "type" => "Flex",
      "direction" => "row",
      "gap" => "snug",
      "align" => "center",
      "children" => [
        %{"type" => "TextInput", "bind" => "$local.#{w.draft}", "placeholder" => "Add a choice", "expanded" => true},
        %{
          "type" => "Button",
          "label" => "Add",
          "icon" => "plus",
          "variant" => "secondary",
          "action_id" => w.add,
          "requires" => ["$local.#{w.draft}"]
        }
      ]
    }

    chips = %{
      "type" => "List",
      "direction" => "horizontal",
      "data_source" => "$state.#{w.options}",
      "gap" => "tight",
      "template" => %{
        "type" => "Chip",
        "label" => "$item.label",
        "tone" => "neutral",
        "remove_action" => w.remove,
        "action_payload" => "$item.id"
      }
    }

    %{
      "type" => "Flex",
      "direction" => "column",
      "gap" => "tight",
      "visible_when" => "$context.is_host",
      "children" => if(with_chips?, do: [add, chips], else: [add])
    }
  end

  defp poll_wiring(ast) do
    options = unique_key(ast, "poll_choices")
    votes = unique_key(ast, "poll_votes")
    tally = unique_key(ast, "poll_tally")
    tallied = unique_key(ast, "poll_results")
    board = unique_key(ast, "poll_board")
    draft = unique_key(ast, "new_poll_choice")
    vote = unique_action(ast, "vote_" <> options)
    add = unique_action(ast, "add_" <> options)
    remove = unique_action(ast, "remove_" <> options)

    extras = %{
      "local" => %{draft => ""},
      "derived_keys" => %{
        tally => %{"from" => "array_group_count", "source" => votes, "key" => "option_id"},
        tallied => %{
          "from" => "array_lookup_field",
          "source" => options,
          "source_key" => "id",
          "lookup_source" => tally,
          "lookup_key" => "label",
          "bring" => "value",
          "as" => "votes",
          "default" => 0
        },
        board => %{
          "from" => "array_annotate_exists",
          "source" => tallied,
          "lookup_source" => votes,
          "source_key" => "id",
          "lookup_key" => "option_id",
          "lookup_where" => [%{"field" => "created_by", "op" => "eq", "value" => "$context.caller_id"}],
          "as" => "my_pick"
        }
      },
      "actions" => %{
        vote => %{
          "type" => "vote",
          "target" => votes,
          "choice_field" => "option_id",
          "choice" => "$action_payload.id",
          "open_to" => "everyone"
        },
        add => %{
          "type" => "array_push",
          "target" => options,
          "host_only" => true,
          "clear_bind" => "$local.#{draft}",
          "value_source" => %{"id" => "$generate_id", "label" => "$local.#{draft}"}
        },
        # A choice goes with its votes, or the tally counts a ghost.
        remove => %{
          "type" => "sequence",
          "host_only" => true,
          "steps" => [
            %{"type" => "array_remove", "target" => options, "match_key" => "id", "match_value" => "$action_payload"},
            %{"type" => "array_remove", "target" => votes, "match_key" => "option_id", "match_value" => "$action_payload"}
          ]
        }
      },
      "pointers" => %{
        "poll" => %{"source" => options, "votes" => votes, "vote_key" => "option_id", "label" => "label"}
      }
    }

    %{options: options, votes: votes, board: board, draft: draft, vote: vote, add: add, remove: remove, extras: extras}
  end

  # ── split costs: the wiring ──────────────────────────────────────────────

  defp split_costs_design(key, ast) do
    settle = unique_key(ast, "settlements")
    record = unique_action(ast, "record_" <> settle)
    load = unique_action(ast, "load_" <> settle)
    ke = key.()
    kt = key.()
    kn = key.()

    {costs, cost_parts, cost_seeds, cost_extras} =
      case existing_costs(ast) do
        {:ok, src} -> {src, [], %{}, %{}}
        :none -> new_costs(ast)
      end

    settlement = %{
      "type" => "Settlement",
      "expenses_source" => "$state.#{costs}",
      "members_source" => "$rsvp.going",
      "member_name_field" => "name",
      "member_id_field" => "key",
      "amount_field" => "amount",
      "payer_field" => "paid_by",
      "settlements_source" => "$state.#{settle}",
      "settle_action" => record,
      "empty" => %{
        "icon" => "scale",
        "title" => "Nothing to settle yet",
        "subtitle" => "Log what you paid and everyone's balance – plus the fewest payments to clear it – shows up here."
      }
    }

    node = %{
      "type" => "Section",
      "role" => "money",
      "eyebrow" => "$state.#{ke}",
      "title" => "$state.#{kt}",
      "children" =>
        cost_parts ++
          [settlement, %{"type" => "Text", "size" => "sm", "tone" => "muted", "content" => "$state.#{kn}"}]
    }

    seeds =
      Map.merge(cost_seeds, %{
        ke => "Squaring up",
        kt => "Who owes who",
        kn => "Everyone going is in the split. Mark a payment done and it drops off the list for everyone.",
        settle => []
      })

    settle_actions = %{
      record => %{
        "type" => "sequence",
        "steps" => [
          %{
            "type" => "collection_insert",
            "collection" => settle,
            "value_source" => %{
              "id" => "$generate_id",
              "from" => "$action_payload.from",
              "to" => "$action_payload.to",
              "from_name" => "$action_payload.from_name",
              "to_name" => "$action_payload.to_name",
              "amount" => "$action_payload.amount",
              "recorded_by" => "$context.caller_name",
              "at" => "$now"
            }
          },
          %{"type" => "show_toast", "message" => "Squared up – balances updated.", "tone" => "success"}
        ]
      },
      load => %{
        "type" => "collection_query",
        "collection" => settle,
        "target" => settle,
        "order_by" => "created_at",
        "order" => "asc",
        "open_to" => "everyone"
      }
    }

    settle_schema = %{
      settle => %{
        "fields" => %{
          "from" => "text",
          "to" => "text",
          "from_name" => "text",
          "to_name" => "text",
          "amount" => "number",
          "recorded_by" => "text",
          "at" => "datetime"
        }
      }
    }

    extras =
      cost_extras
      |> Map.put("actions", Map.merge(Map.get(cost_extras, "actions", %{}), settle_actions))
      |> Map.put("on_mount", Map.get(cost_extras, "on_mount", []) ++ [load])
      |> Map.put("schemas", Map.merge(Map.get(cost_extras, "schemas", %{}), settle_schema))

    {node, seeds, extras}
  end

  # A page that already logs costs with who paid – an add whose row carries
  # an amount and a payer – is split as it is. The state key the costs live
  # under, or :none.
  defp existing_costs(ast) do
    ast
    |> Map.get("actions", %{})
    |> Map.values()
    |> Enum.flat_map(&cost_steps/1)
    |> Enum.find_value(:none, fn
      %{"type" => "array_push", "target" => t} when is_binary(t) -> {:ok, t}
      %{"type" => "collection_insert", "collection" => c} when is_binary(c) -> {:ok, query_target(ast, c)}
      _ -> nil
    end)
  end

  defp cost_steps(%{"steps" => steps}) when is_list(steps), do: Enum.flat_map(steps, &cost_steps/1)

  defp cost_steps(%{"type" => t, "value_source" => %{} = v} = step) when t in ["array_push", "collection_insert"] do
    if Map.has_key?(v, "amount") and Map.has_key?(v, "paid_by"), do: [step], else: []
  end

  defp cost_steps(_), do: []

  # Where a collection's rows land in state: the target of the page's own
  # query for it, else the collection's name.
  defp query_target(ast, collection) do
    ast
    |> Map.get("actions", %{})
    |> Map.values()
    |> Enum.find_value(collection, fn
      %{"type" => "collection_query", "collection" => ^collection, "target" => t} when is_binary(t) -> t
      _ -> nil
    end)
  end

  # A costs list of its own: what it was, how much, I paid this – and the
  # list, each row removable by whoever logged it.
  defp new_costs(ast) do
    costs = unique_key(ast, "costs")
    flagged = unique_key(ast, costs <> "_rows")
    desc = unique_key(ast, "cost_desc")
    amount = unique_key(ast, "cost_amount")
    add = unique_action(ast, "add_to_" <> costs)
    remove = unique_action(ast, "remove_from_" <> costs)

    parts = [
      %{
        "type" => "Card",
        "variant" => "surface",
        "children" => [
          %{"type" => "TextInput", "bind" => "$local.#{desc}", "placeholder" => "What was it?"},
          %{"type" => "NumberInput", "bind" => "$local.#{amount}", "min" => 0, "placeholder" => "Amount"},
          %{
            "type" => "Button",
            "label" => "I paid this",
            "icon" => "plus",
            "variant" => "primary",
            "action_id" => add,
            "requires" => ["$local.#{desc}", "$local.#{amount}"]
          }
        ]
      },
      %{
        "type" => "List",
        "data_source" => "$state.#{flagged}",
        "sort" => %{"by" => "at", "order" => "desc"},
        "iterator" => "c",
        "gap" => "snug",
        "paginate" => 8,
        "visible_when" => "$state.#{costs}",
        "template" => %{
          "type" => "ListRow",
          "icon" => "receipt",
          "title" => "$c.description",
          "subtitle" => "$c.paid_by_name paid",
          "trailing" => "$c.amount | currency",
          "actions" => [
            %{
              "label" => "Remove",
              "icon" => "trash",
              "tone" => "danger",
              "action_id" => remove,
              "action_payload" => "$c.id",
              "visible_when" => "$c.is_mine",
              "confirm" => "Take this cost out of the split?"
            }
          ]
        }
      }
    ]

    extras = %{
      "local" => %{desc => "", amount => ""},
      "derived_keys" => %{
        flagged => %{"from" => "row_compute", "source" => costs, "fields" => %{"is_mine" => "$item.paid_by == $context.caller_id"}}
      },
      "actions" => %{
        add => %{
          "type" => "sequence",
          "open_to" => "everyone",
          "steps" => [
            %{
              "type" => "array_push",
              "target" => costs,
              "value_source" => %{
                "id" => "$generate_id",
                "description" => "$local.#{desc}",
                "amount" => "$local.#{amount}",
                "paid_by" => "$context.caller_id",
                "paid_by_name" => "$context.caller_name",
                "at" => "$now"
              },
              "clear_bind" => ["$local.#{desc}", "$local.#{amount}"]
            },
            %{"type" => "show_toast", "message" => "In the split – balances update for everyone.", "tone" => "success"}
          ]
        },
        remove => %{
          "type" => "array_remove",
          "open_to" => "everyone",
          "target" => costs,
          "match_key" => "id",
          "match_value" => "$action_payload",
          "own_only" => true,
          "own_field" => "paid_by"
        }
      }
    }

    {costs, parts, %{costs => []}, extras}
  end
end
