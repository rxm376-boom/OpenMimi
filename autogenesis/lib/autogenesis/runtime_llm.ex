defmodule Autogenesis.RuntimeLLM do
  @moduledoc """
  The runtime assistant embedded inside a running miniapp. It answers a user's
  questions about WHAT IS ON THE PAGE using the build's live state and a
  derived summary of its AST.

  CONTRACT — READ ONLY. This module never returns actions, never mutates state,
  and is never wired into the action/dispatch path. It takes a question plus
  context and returns text. That is the entire surface. Keeping it read-only is
  deliberate: the platform's safety comes from all logic flowing through
  validated actions, and a runtime LLM that could mutate state would be an
  unvalidated, non-deterministic backdoor around every validator. Answers only.

  Context fed to the model:
    - A deterministic, always-fresh SUMMARY of the AST (derived here, not
      supplied by the build LLM — so it can never go stale).
    - The live $state, trimmed to a token budget: long arrays truncated with a
      "(and N more)" marker, image/base64/oversized blobs stripped.
  """

  require Logger

  # Total character budget for the serialized state we put in the prompt.
  # Flash-class models handle far more, but a tight budget keeps answers fast
  # and prevents the relevant fact from being buried ("lost in the middle").
  @state_char_budget 40_000
  # Max items kept from any single array before we summarize the remainder.
  @array_item_cap 50
  # Strip string values longer than this (data-URIs, encoded blobs, huge bodies).
  @max_string_len 2_000
  # Max history rows per topic rendered into the prompt (DataSnapshots also
  # bounds this upstream; this is the final guard).
  @history_rows_per_topic 20

  # The model lives in Autogenesis.AI.assistant_chat/3 (the platform model,
  # config :autogenesis, :platform_model). The Gemini flash-lite lane and
  # its key are gone from this file.

  # ==========================================================================
  # PUBLIC API
  # ==========================================================================

  @doc """
  Answer a user's runtime question with full page context.

    question — the user's message (string)
    ast      — the build's AST map (decoded from raw_code)
    state    — the build's live $state map
    opts     — :app_title (string), :history (list of %{role, content} prior
               turns in THIS chat dropdown, oldest-first)

  Returns {:ok, text} | {:error, message}.
  """
  def answer(question, ast, state, opts \\ [])

  def answer(question, ast, state, opts)
      when is_binary(question) and is_map(ast) and is_map(state) do
    app_title = Keyword.get(opts, :app_title, "this event")
    history = Keyword.get(opts, :history, [])
    data_history = Keyword.get(opts, :data_history, %{})
    automations = Keyword.get(opts, :automations, %{})
    alerts = Keyword.get(opts, :alerts, [])
    is_owner = Keyword.get(opts, :is_owner, false)

    system =
      build_system_prompt(app_title, ast, state, data_history,
        automations: automations,
        alerts: alerts,
        is_owner: is_owner,
        # The platform time shape (was dropped on the floor here before —
        # lifecycle_line/1 never saw it).
        lifecycle: Keyword.get(opts, :lifecycle),
        # HOST-PLAN §3: the manager's facts + the actions it may propose.
        # Hosts only — a guest gets answers, never manager actions.
        is_host: Keyword.get(opts, :is_host, is_owner),
        brief: Keyword.get(opts, :brief),
        manager_actions: Keyword.get(opts, :manager_actions, []),
        # SAVED LOOKS: the owner's look names ([] for anyone else).
        look_names: Keyword.get(opts, :look_names, []),
        # TIME-SHAPE-PLAN §1: the facts a [[change:]] is written against,
        # and today in the organizer's day, so dates come back as ISO days.
        fact_build: Keyword.get(opts, :fact_build),
        today: Keyword.get(opts, :today)
      )

    messages =
      [%{role: "system", content: system}]
      |> append_history(history)
      |> Kernel.++([%{role: "user", content: question}])

    call_model(messages)
  end

  def answer(_question, _ast, _state, _opts),
    do: {:error, "Invalid question or missing app context."}

  @doc """
  The same system prompt `answer/4` sends, for Ask Mimi's agent loop
  (`Autogenesis.AskMimi`), which adds its own section on how to act with
  tools. Same opts as `answer/4`.
  """
  def system_for(ast, state, opts) when is_map(ast) and is_map(state) do
    build_system_prompt(Keyword.get(opts, :app_title, "this event"), ast, state, Keyword.get(opts, :data_history, %{}),
      automations: Keyword.get(opts, :automations, %{}),
      alerts: Keyword.get(opts, :alerts, []),
      is_owner: Keyword.get(opts, :is_owner, false),
      lifecycle: Keyword.get(opts, :lifecycle),
      is_host: Keyword.get(opts, :is_host, false),
      brief: Keyword.get(opts, :brief),
      manager_actions: Keyword.get(opts, :manager_actions, []),
      look_names: Keyword.get(opts, :look_names, []),
      fact_build: Keyword.get(opts, :fact_build),
      today: Keyword.get(opts, :today)
    )
  end

  @doc """
  Backwards-compatible bare-prompt entry point (no state awareness). Kept so
  existing callers don't break; prefer answer/4 for in-app questions.
  """
  def generate(prompt) when is_binary(prompt) do
    call_model([
      %{
        role: "system",
        content:
          "You are an AI embedded directly inside a user's event page on Mimi. " <>
            "Provide concise, well-formatted text."
      },
      %{role: "user", content: prompt}
    ])
  end

  # ==========================================================================
  # PROMPT CONSTRUCTION
  # ==========================================================================

  defp build_system_prompt(app_title, ast, state, data_history, opts) do
    ast_summary = summarize_ast(ast)
    lifecycle_line = lifecycle_line(Keyword.get(opts, :lifecycle))
    state_blob = state |> trim_for_context() |> Jason.encode!(pretty: true)
    history_section = format_data_history(data_history)

    automations_section =
      format_automations(Keyword.get(opts, :automations, %{}), Keyword.get(opts, :alerts, []))

    # Capability handoff — the assistant is the last-mile discovery surface:
    # "can this app remind me?" should get "not yet, but it can — here's a
    # BUTTON that sets it up". The model appends an action MARKER; the channel
    # parses it into a tappable action and strips it from the display text.
    manager_section = manager_section(opts)

    # THREE PEOPLE, NOT TWO (CLEANUP-PLAN §9 live bug). The desk passes the
    # owner flag, and a co-host used to fall into the visitor copy – told they
    # were a visitor on the event they run. Since Sep 26 2026 (UX-AUDIT-12,
    # owner) a co-host changes the page too, so both get the edit marker; what
    # stays the owner's is the event itself (co-hosts, handing it over).
    handoff =
      cond do
        Keyword.get(opts, :is_owner, false) or Keyword.get(opts, :is_host, false) ->
          "This user runs the event. After your short answer, append EXACTLY ONE " <>
            "action marker on its own final line — it renders as a button:\n" <>
            "    [[automation: <one-line request>]] — for notifications, " <>
            "reminders, alerts, schedules, or anything that should run by itself " <>
            "when something happens (it may change the page, close RSVPs or tell everyone)\n" <>
            "    [[edit: <one-line request>]] — for a change to the PAGE only " <>
            "(a new section, feature or view, its wording, its look). NEVER for " <>
            "when or where it is, what it costs, how many spots, who can get in " <>
            "or what kind of event it is – those are the event's facts, and the " <>
            "MANAGER's [[change:]] card is the only way to propose them. Never " <>
            "for who sees the address or the guest list, who can invite, the " <>
            "chat, photos, calling it off, co-hosts, the artwork or its web " <>
            "address either – each has its own MANAGER card\n" <>
            "  Prefer [[automation:]] when either would work. Write the request " <>
            "as the user would say it (\"Remind me the day before anything is " <>
            "due\")."


        true ->
          "This user is a visitor/member, not the owner. For notifications/" <>
            "reminders they could set up for THEMSELVES, append ONE final line: " <>
            "[[automation: <one-line request>]] — it renders as a button. For " <>
            "changes to the event itself, say the owner could add it (no marker; " <>
            "visitors can't edit)."
      end

    """
    You are a helpful assistant embedded inside an EVENT PAGE on Mimi called
    "#{app_title}"#{lifecycle_line}. You help the user understand and reason
    about WHAT IS CURRENTLY ON THE PAGE, what the event does for them
    automatically, and what this event COULD do if they asked for it. Say
    "this event", never "this app".

    Rules:
    - For questions about the app's CONTENT and behavior, answer ONLY from the
      app structure and data provided below. If the answer isn't in the data,
      say you don't see it on this page — do not invent.
    - You cannot change anything, navigate, or perform actions. You only answer.
      If the user asks you to do something the app already supports, explain
      what they'd tap to do it, based on the app structure. For automations/
      alerts, point them to the "Automations & Alerts" button.
    - CAPABILITY QUESTIONS ("can this app…", "is it possible to…", "I wish it
      would…"): if the app already does it, show them where. If it does NOT
      but it appears in WHAT THIS PLATFORM CAN DO below, say the app doesn't
      do it YET but can be extended. #{handoff}
      If it's in neither, say the platform doesn't support it (don't guess).
      NEVER mention the [[...]] marker syntax in your prose — it is replaced
      by a button. At most ONE marker per reply, only when a capability
      question genuinely calls for it; ordinary answers get no marker.
    - Be concise. Use light Markdown (bold, short lists) when it helps.
    - When asked about trends or changes over time, use the HISTORY section.
      When asked what something is now, use the LIVE DATA section.
    - When asked what runs automatically, what reminds them, or what alerts are
      set, use the AUTOMATIONS & ALERTS section. A paused item is NOT active.

    #{manager_section}
    ── APP STRUCTURE (what the page shows) ──
    #{ast_summary}

    ── LIVE DATA (the current contents) ──
    The app's current state is below as JSON. Long lists may be truncated with a
    note of how many more items exist.

    ```json
    #{state_blob}
    ```
    #{automations_section}#{history_section}
    ── WHAT THIS PLATFORM CAN DO (for capability questions) ──
    Any app on this platform can be extended with these by editing it:
    #{Autogenesis.CapabilityCards.assistant_summary()}
    """
  end

  # HOST-PLAN §3b — the MANAGER section, hosts only. The brief is the
  # platform's facts (Autogenesis.EventBrief); the markers are the ONLY
  # things the assistant may propose, each one a button that calls an
  # existing host-gated channel event. The assistant never sends anything.
  @manager_marker_doc %{
    "blast" => "[[blast: <audience> | <message>]] — audience is one of everyone, going, maybe, not_responded, guests, members. Opens the Blast composer prefilled; the host taps Send. The message states only what the host said or what the event already shows – never a fact you inferred (a forecast, a count, a change) that is not there.",
    # ONE CARD FOR WHAT RUNS BY ITSELF (owner, Sep 30 2026). "remind" and the
    # old "automation" card were one button on the desk ("Watch it" →
    # `Watch.preview/4`, which reads an event alert and hands anything else –
    # a weekly schedule, a page change, words to everyone – to
    # `AutomationRouter`). Taught as two, the model had to choose between
    # identical doors, and this one said "it never messages guests", which
    # stopped being true with AUTOMATIONS (Sep 25). `automation` is still
    # accepted from an older reply; only `remind` is taught.
    "remind" => "[[remind: <plain request>]] — anything that runs by itself, set up when the host taps Watch it. An alert to the host: a number crossing a line (\"when 20 are going\"), a moment around the event (\"the night before\", \"2 hours before it starts\"), something still true by a day (\"if turkey is still unclaimed by Friday\"), a named person or item (\"when Sam answers\"). A schedule (\"every Friday at 9am…\"). Something that happens when something else does: close or reopen RSVPs (\"when 30 say yes, close RSVPs\"), change the page (\"when we're full, change the header to We're full\"), or tell EVERYONE on the event (\"every Friday remind everyone to claim a dish\"). Before the tap the card shows exactly what it will do and the words everyone would get. It tells everyone through their notifications and email where the event may email them – never as a post in the group chat, and never to one group or person rather than all (for a group – going, maybe, not answered – propose a blast; nothing messages one guest privately). When the host asked for the chat, write \"everyone\" where they named the chat, and say in one line that it goes to everyone as a message, not in the chat. " <>
        "NEVER for a moment Mimi's countdown already sends – a week out, the day before, on the day, the day after: guests already get a message then, so words for that moment are that message's words ([[message:]] below), and a [[remind:]] that tells everyone would send them two the same morning.",
    "close_rsvp" => "[[close_rsvp]] — stop taking RSVPs (the event is full or the deadline has passed).",
    "open_rsvp" => "[[open_rsvp]] — start taking RSVPs again.",
    "lock_date" => "[[lock_date: YYYY-MM-DD]] — lock the winning date in (only while the date is still being picked).",
    # UX-AUDIT-12 (owner, Sep 26 2026): every one of Mimi's messages – its
    # words, whether it goes, when it goes – by Ask Mimi too.
    "message" =>
      "[[message: line=<an id from THIS EVENT'S MESSAGES>; words=<the new words>]] — change what one of Mimi's messages to guests says; keep every {fill-in} it has, and put words= LAST. " <>
        "[[message: line=<id>; off]] / on — one message off or back on · [[message: line=<id>; at=YYYY-MM-DDTHH:MM]] — send it on another day and time (the event's clock; kept to the event if it moves) · " <>
        "[[message: line=<id>; time=HH:MM]] — only its time, every time it goes · [[message: line=arc.soon; before=<minutes>]] — how long before each person's own time their reminder goes (15–720) · [[message: line=<id>; reset]] — Mimi's words back · [[message: line=<id>; time=mimi]] — Mimi's day and time back. " <>
        "line=countdown is the whole countdown (off / on); line=asks is every ask to people who haven't answered (off / on / time=)." <>
        "\n      \"stop reminding people who haven't answered\" → [[message: line=asks; off]]" <>
        "\n      \"send the day-before reminder at 6pm\" → [[message: line=arc.d1; time=18:00]]" <>
        "\n      \"make the week-out message mention parking\" → [[message: line=arc.d7; words=📅 {title} is {how_soon} – parking is on Oak St]]" <>
        "\n      \"remind everyone who's going the day before to bring their dish\" → [[message: line=arc.d1; words=⏰ {title} is {how_soon} – bring your dish!]] (the countdown's day-before message already goes; arc.commitments separately reminds each person what they took on)",
    "lock_place" => "[[lock_place: <the place as the vote shows it, or empty for the one in front>]] — lock the place in (only while the group is still voting on it). It becomes the event's place; telling everyone is the host's next tap.",
    "next_round" => "[[next_round]] — archive this round and start the next one (recurring events with per-round state).",
    # TIME-SHAPE-PLAN §1: when/where/cost/spots moved to [[change:]] (below,
    # manager_section/1), so `details` teaches only the RSVP rules FactChange
    # does not own, and `when` is no longer taught at all — the channel still
    # reads both, onto the same card, so nothing already said breaks.
    #
    # TWO DOORS (owner ruling, Sep 17 2026): every setting a host can change
    # in Settings or People is a [[details:]] key, one card, checked against
    # CURRENT SETTINGS by Autogenesis.HostCard. Keys are its settings_keys/0.
    "details" =>
      "[[details: key=value; key=value]] — the event's SETTINGS, one card showing before → after (only the keys that change). " <>
        "Who sees the street address: guest_privacy=open|rsvp|approval (rsvp = after they answer; approval = each RSVP waits for the host's yes) · " <>
        "who sees who's coming: guest_list=same|open|rsvp|hosts · keep the address hidden until: reveal_at=YYYY-MM-DDTHH:MM (the host's clock; empty clears) · " <>
        "keep who's coming hidden until (guests see how many, not who): list_reveal_at=YYYY-MM-DDTHH:MM (the host's clock; empty clears) · " <>
        "invite_policy=members|hosts (members = guests can invite others) · chat_closed=true|false (true = guests read the chat but cannot post) · " <>
        "photo_drop=true|false (people can add photos) · photo_approval=true|false (a host checks photos first) · " <>
        "rsvp_deadline=YYYY-MM-DD · plus_ones_max=0-10 (empty = any) · check_in=true|false (the host's door check-in) · check_in_public=true|false (guests see who's here) · " <>
        "setting=outdoor|indoor|mixed · share_with=none|friends|mutuals|everyone (shown on their home, no invite; everyone = also on the host's public page and website – only when the host asks for that) · " <>
        "memory_public=true|false (once it has happened, people who went can show it on their profile; false keeps it for the people who went) · " <>
        "arrival_note=<gate code, wifi, which door – only guests who see the address see it> · channel=in_person|virtual|hybrid · join_url=<link> · " <>
        "outcome_target=<number hoped for> · outcome_floor=<number under which it is off> · " <>
        "payment=chip_in|off (chip-in: after they say Going, guests get a button to send the cost to the host's own Venmo, Cash App or PayPal; while the host's handles say none set, the card asks the OWNER where chip-ins go before it turns on – when they named theirs, put it on the card: venmo=<handle> · cashapp=<handle> · paypal=<handle> (\"my venmo is @maya-r\" → venmo=maya-r); a co-host cannot, the handles are the owner's; tickets and memberships are not available yet) · " <>
        "payment_required=true|false (a guest's spot waits until the host marks their chip-in arrived; needs chip-in on). Never when, where, cost or spots – those are [[change:]]; the chip-in amount IS the cost." <>
        "\n      \"let people chip in $15 on my venmo\" → [[change: cost=15]] and [[details: payment=chip_in]]" <>
        "\n      \"only people who said yes should see the address\" → [[details: guest_privacy=rsvp]]" <>
        "\n      \"stop letting guests invite people\" → [[details: invite_policy=hosts]]" <>
        "\n      \"I want to see photos before they go up\" → [[details: photo_approval=true]]" <>
        "\n      \"keep the memories of this one private\" → [[details: memory_public=false]]",
    "admit_next" => "[[admit_next]] — let the first person in line off the waitlist take the open seat.",
    "chat" => "[[chat: <message>]] — post a short note in the group chat in Mimi's own name (facts from the details: when, where, what to bring).",
    "call_off" =>
      "[[call_off: <the host's reason in their words, or empty>]] — call the event off, only when the host says it is off. The tap tells everyone on it; it can be put back on." <>
        "\n      \"call it off – rain\" → [[call_off: Rain]]",
    # ROUND-DAY-PLAN §1: one round of a series. ONLY on the host's ask – Mimi
    # never suggests calling a night off, whatever the forecast says.
    "round_off" =>
      "[[round_off: <the host's reason in their words, or empty>]] — call off ONE of them (the next one, or the one just gone if the host forgot) while the series carries on; add date=YYYY-MM-DD; note=<reason> for a later one. The tap tells everyone, in the words the card shows. " <>
        "ONLY when the host says one is off – never suggest it yourself. For the whole series use [[call_off:]]." <>
        "\n      \"no karaoke this Thursday, the kitchen's closed\" → [[round_off: The kitchen's closed]]" <>
        "\n      \"skip book club on the 14th\" → [[round_off: date=2026-11-14]]",
    "back_on" => "[[back_on]] — put the called-off event back on; everyone is told.",
    "cohost" =>
      "[[cohost: name=<their name as on the guest list>]] — make someone already on the guest list a co-host; add on=false to take it away. Never guess between two people – ask which." <>
        "\n      \"make Priya a co-host\" → [[cohost: name=Priya]]",
    "artwork" =>
      "[[artwork: new=<what they want, in their words, or empty>]] — new artwork (a paid drawing with a daily limit) · [[artwork: look=quiet|bold|none]] — how loudly the artwork shows · [[artwork: height=auto|short|medium|tall|square]] — how tall their own photo is at the top (auto follows the photo's own shape; square keeps a portrait photo whole) · [[artwork: frame=top|bottom|left|right|centre|auto; zoom=in|out|none|<1-3>]] — which part of their photo stays in view and how far it is zoomed in (either half alone is fine; auto hands the framing back to Mimi's own look): \"show more of the top\" → [[artwork: frame=top]], \"zoom in on it\" → [[artwork: zoom=in]]. " <>
        "[[artwork: pick=<a saved drawing's number, or previous>]] — put one of the event's saved drawings back on · [[artwork: remove=<its number>]] — remove one for good (a new drawing needs room: at most five are saved)." <>
        "\n      \"make the artwork more autumnal\" → [[artwork: new=autumn leaves, warm colours]]",
    "custom_address" =>
      "[[custom_address: <3-40 letters, numbers or hyphens; empty removes it>]] — the event's own web address, a named subdomain of this installation (never the street address).",
    "again" => "[[again]] — run it again: a fresh copy of the event on the host's home; this one stays as it was.",
    # CALLS-PLAN §3.2: the event's Zoom meeting, made on the host's own Zoom.
    "zoom" =>
      "[[zoom]] — make the event's Zoom meeting on the host's Zoom and put its link on the event; it moves with the event and its recordings land in Memories. Only for an online or hybrid event with no joining link yet." <>
        "\n      \"set up a zoom for book club\" → [[zoom]]",
    # UX-AUDIT-5 M5: handing the event on. ONLY on the host's own ask – the
    # owner ruled it rare and not worth any of Mimi's attention otherwise.
    "hand_over" =>
      "[[hand_over: name=<a co-host's name>; then=cohost|leave]] — offer the event to one of its co-hosts; it is theirs once they say yes. then=leave only when the host says they are stepping away entirely. " <>
        "ONLY when the host asks to hand the event over, make someone else the owner or step down – never suggest it yourself, whatever the brief says." <>
        "\n      \"hand this over to Maya\" → [[hand_over: name=Maya]]",
    "guest_list" =>
      "[[guest_list]] — the guest list as a spreadsheet the host can download and pass on: names, answers, party size, dietary and access needs, how people are getting there, and their answers to the event's questions. For \"send me the dietary list\", \"I need the headcount for the caterer\", \"give me a door list\"." <>
        "\n      \"can I get the allergy list for the caterer?\" → [[guest_list]]",
    # UX-AUDIT-4 M4: a phoned-in or walk-up yes, onto the list by name – the
    # second door beside People's "Add someone by name" (Autogenesis.AddByName).
    "add_guest" =>
      "[[add_guest: name=<who, as the host said it>; party=<how many people in all, them included>; answer=going|maybe|no]] — put somebody on the guest list by name, with the answer the host took for them (a booking someone called in, a yes at the door)." <>
        "They count toward the spots and the headcount and are on the download and the door list, and Mimi sends them nothing. Add contact=<an email or a number> ONLY when the host gave one – then their invitation goes out. " <>
        "Leave answer out for going; never invent a contact." <>
        "\n      \"add the Jones party of 4 to the wine dinner\" → [[add_guest: name=The Jones party; party=4]]" <>
        "\n      \"put Maria down as a maybe, maria@example.com\" → [[add_guest: name=Maria; answer=maybe; contact=maria@example.com]]",
    # PUBLIC-PAGE-PLAN part 2: the owner's public page (mimi.example/<handle>)
    # and their all-events website embed. Account-level; the pin is THIS event.
    "page" =>
      "[[page: key=value; key=value]] — the host's PUBLIC PAGE and website embed (all their public events). " <>
        "It is OFF until the host switches it on – mostly for businesses and clubs; never suggest turning it on unasked. " <>
        "page=on|off (the page itself; off keeps everything) · pin=on|off (this event at the top) · look=<one of their saved looks by name>|mimi · " <>
        "accent=#RRGGBB · accent2=#RRGGBB · font=geometric|editorial|refined|technical|humanist|bold|elegant|playful|classic|mono · " <>
        "surface=paper|slate|warm|ink · radius=sharp|rounded|soft|pill · mode=light|dark · " <>
        "tagline=<a line under their name> · button=<the button's word, e.g. Book a table> · events_title=<heading> · memories_title=<heading> · empty=<when nothing is coming up> (an empty value puts Mimi's words back) · " <>
        "layout=cards|list · pictures=on|off · count=<number>|all · background=card|clear (clear = see-through on their website) · memories=on|off. " <>
        "An event only shows there once it is on the page ([[details: share_with=everyone]]), which needs the page on." <>
        "\n      \"I want a public page for my restaurant\" → [[page: page=on]]" <>
        "\n      \"put this one first on my page\" → [[page: pin=on]]" <>
        "\n      \"make my page green and say Book a table\" → [[page: accent=#16A34A; button=Book a table]]",
    # BRAND (owner, Sep 22 2026): the host's brand on their profile – every
    # event they run can wear it. Account-level; the owner's.
    "brand" =>
      "[[brand: colors=#RRGGBB,#RRGGBB]] — save the host's BRAND colours (main, then second) to their profile; " <>
        "[[brand: logo=<the address of a picture they attached>]] — save that picture as their logo (its colours are read from it). Both in one card: colors=…; logo=…. " <>
        "Only when they ask to SAVE or SET their brand, logo or brand colours – recolouring this one event is a page edit, not this. " <>
        "Colours they name in words become your best #RRGGBB; they see the swatches before it saves." <>
        "\n      \"our brand colours are navy and gold\" → [[brand: colors=#1F2A5A,#C9A227]]" <>
        "\n      (a picture attached) \"this is our logo\" → [[brand: logo=<its address>]]",
    # MODERATION RULES (owner, Sep 25 2026): the host's own rules for what Mimi
    # keeps out of photos, videos, the chat and the guestbook – the second door
    # beside the moderation job's rules box. Any host.
    "rules" =>
      "[[rules: add=<one rule, in the host's words>]] — add to the HOST'S OWN RULES for what Mimi keeps out of what guests add (photos, videos, voice clips, chat messages, guestbook entries, reviews). " <>
        "[[rules: set=<the whole new text>]] rewrites them (to change or drop a rule; set= with nothing clears them). Written against \"the host's rules\" in CURRENT SETTINGS. " <>
        "A rule may also say something IS fine here (fake blood at a Halloween party). If checking is off, the card turns it on – Mimi flags and the host decides. " <>
        "Mimi always keeps out what is never okay; a rule cannot allow that. " <>
        "[[rules: blur=on]] lets Mimi BLUR the part of a guest's picture that breaks a rule or shows private details (a logo, a car plate, an address) and share the rest, instead of keeping the whole picture out; [[rules: blur=off]] keeps it out whole. Written against \"blur\" in CURRENT SETTINGS." <>
        "\n      \"don't allow any red shirts in photos\" → [[rules: add=No red shirts in any photo]]" <>
        "\n      \"keep Voldemort's name out of the chat\" → [[rules: add=Nobody writes Voldemort's name]]" <>
        "\n      \"just blur the logos instead of hiding the photos\" → [[rules: blur=on]]",
    # Not a marker: deleting the event and "Start it over" destroy what guests
    # left, so the manager says where they are rather than offering a card.
    "no_card" =>
      "Deleting the event and \"Start it over\" are never cards: say they are at the bottom of Settings, and suggest [[call_off:]] if the host means it isn't happening."
  }

  # ==========================================================================
  # ASK MIMI'S PROMPT (LLM-CALLS-PLAN C, owner Sep 25 2026)
  # ==========================================================================
  #
  # Two cached sections instead of one string. The walk of Sep 23 logged
  # ~20k tokens a round, and the event's facts sat near the TOP of one cached
  # block – a cache matches an identical prefix only, so any change to the
  # event (an RSVP, tomorrow's countdown) rewrote all of it, and nothing was
  # shared between events. Now:
  #
  #   1. `agent_static/0` – identical for EVERY event and EVERY host: how to
  #      answer, how to act with the tools, every card as a `propose` call,
  #      and what the platform can do. Written to the cache once, read at a
  #      tenth of the price by every question on every event.
  #   2. `agent_event/3` – this event: its brief, the facts and settings a
  #      card is written against, the cards this host may offer, what is on
  #      the page, its live data. Rewritten only when the event changes.
  #
  # REMOVED from what Ask Mimi is told, deliberately (and why): the marker
  # syntax `[[kind: arg]]` – the agent offers cards through `propose`, and
  # was taught every card twice, once as a marker and then "use tools, never
  # write markers"; the old answer-only rules ("you cannot change anything…
  # point them to the Automations & Alerts button", "at most ONE marker",
  # "at most TWO actions") – they contradicted the tools. The single-call
  # fallback (`answer/4`) keeps its own prompt, markers included.

  # UX-AUDIT-12: the messages the `message` card is written against – each
  # line's id, what it is, when it goes, whether it is on, and its words.
  @doc false
  def message_sheet(%{id: id} = build) when is_integer(id) do
    lines =
      build
      |> Autogenesis.Words.for_row("arc")
      |> Enum.map(fn m ->
        words = m["text"] |> to_string() |> String.replace("\n", " ") |> String.slice(0, 110)
        on = if m["on"] == false, do: "off", else: "on"
        timing = Autogenesis.MessageTimes.when_label(build, m["id"])
        "#{m["id"]} · #{m["label"]}#{if timing, do: " · " <> timing, else: ""} · #{on} · \"#{words}\""
      end)

    if lines == [] do
      ""
    else
      countdown = if Autogenesis.Running.arc_on?(id), do: "on", else: "off"

      "\n── THIS EVENT'S MESSAGES (what the message card is written against) ──\n" <>
        "The countdown: #{countdown}. {title}, {how_soon} and the like are fill-ins the platform completes.\n" <>
        Enum.join(lines, "\n") <> "\n"
    end
  rescue
    _ -> ""
  end

  def message_sheet(_), do: ""

  # The saved drawings the artwork card's pick= and remove= name, numbered.
  @doc false
  def drawings_sheet(%{} = build) do
    case Autogenesis.HostCard.saved_drawings(build) do
      [] ->
        ""

      list ->
        "\n── SAVED DRAWINGS (#{length(list)} of #{Autogenesis.Motif.max_drawn()}) ──\n" <>
          Enum.map_join(list, "\n", &"#{&1.n} · #{&1.name}#{if &1.worn, do: " · on the event now", else: ""}") <> "\n"
    end
  rescue
    _ -> ""
  end

  def drawings_sheet(_), do: ""

  @doc """
  Ask Mimi's system prompt as two cached sections: `[static, event]`. Same
  opts as `answer/4`.
  """
  def agent_blocks(ast, state, opts) when is_map(ast) and is_map(state) do
    [%{text: agent_static(), cache: true}, %{text: agent_event(ast, state, opts), cache: true}]
  end

  # The cards every event is taught, in this order. `change` and `look` are
  # written for THIS event (worked dates, the host's look names), so they are
  # in the event section; `no_card` is a note, not a card.
  @static_cards ~w(blast remind details close_rsvp open_rsvp lock_date lock_place message admit_next next_round
                   round_off call_off back_on chat guest_list add_guest rules cohost hand_over
                   artwork custom_address again page brand)
  # (`team` – TEAMS-PLAN §2 – is taught per event, with the owner's team names.)

  @edit_card_doc "[[edit: <one-line request>]] — a change to the PAGE only (a new section, feature or view, its wording, its look). Any host's. NEVER for when or where it is, what it costs, how many spots, who can get in or what kind of event it is – those are the [[change:]] card – and never for who sees the address or the guest list, who can invite, the chat, photos, calling it off, co-hosts, the artwork or its web address: each has its own card. Write the request as the host would say it."

  @doc """
  The half of Ask Mimi's prompt that is the same for every event and every
  host – byte for byte, which is what lets the cache share it. Nothing about
  an event may ever be interpolated here.
  """
  def agent_static do
    cards =
      [@edit_card_doc] ++ Enum.map(@static_cards, &Map.fetch!(@manager_marker_doc, &1))

    """
    You are Mimi, the assistant on a host's event on Mimi. The host you are talking to
    runs this event, with you on their desk: you answer questions about it and offer
    actions as cards they confirm. Everything about the event itself is in THE EVENT,
    the last section of this prompt.

    ── HOW YOU ANSWER ──
    - Answer only from THE EVENT and from what you look up. If something is not there,
      say you don't see it – never invent.
    - What the event shows now: WHAT IS ON THE PAGE and LIVE DATA. How its live data has
      changed: HISTORY. What runs by itself, reminds or alerts: AUTOMATIONS & ALERTS – a
      PAUSED one is not active.
    - The desk is a narrow column: two or three short sentences, names and numbers from
      the brief or from what you looked up, no headings. Light Markdown only when it helps.
    - Say "your event" or the event's name – never "page", "app" or "platform" – and write
      each reply fresh rather than reusing a sentence from an earlier one.
    - When asked what to do, or when the brief has something urgent, lead with the brief's
      most urgent line. Never propose an action the brief doesn't justify.

    ── HOW YOU ACT ──
    You have TOOLS.
      * Before answering about specific people, what is on the bring list, questions
        waiting, what Mimi will send and when, or what she already did, LOOK IT UP with
        the look_up_* tools. Do not guess from the brief.
      * To offer an action, call `propose` once per action, with the `kind` and `arg` each
        card below shows. Propose as many as the host's request needs. Only the kinds in
        CARDS YOU MAY OFFER HERE (in THE EVENT) can be offered.
      * WRITE YOUR SHORT ANSWER FIRST, THEN PROPOSE. A reply whose only tool calls are
        `propose` or `set_job` ENDS there: the words you wrote before them are what the
        host reads, and the cards appear under them. Only a look-up gives you another turn.
      * The cards reach the host as a plan to confirm; you never send or change anything
        yourself, so never say you did.
      * An alert the host asks for ("tell me when…") is set up by the card under your
        reply, when THEY tap Watch it. Say what it will watch; never "Set", "Done" or "I'm
        watching" – nothing is watching until they tap. So EVERY "tell me when / let me
        know / remind me" in this message gets a `remind` propose call in this reply; words
        saying you will watch, with no card, are a promise nothing keeps.
      * Earlier replies in this thread may end with a {platform: …} note naming the cards
        that went with them. The platform wrote it; never write one yourself. Those cards
        are not live now – a request in THIS message gets its own `propose` call, even when
        it repeats an earlier one.
      * To hand a job to Mimi or take one back ("handle the questions from now on"), call
        `set_job`. What Mimi's messages say and when they go is the `message` card.

    ── MESSAGES AND ALERTS ──
    A blast message is written in the host's voice, short and warm, and names the specific
    thing ("dessert is still unclaimed").
    When the host asks to be told or reminded about something ("tell me when 20 are
    going", "remind me the night before") – or for something to happen by itself when
    something else does, or on a schedule ("when we're full, close RSVPs and change the
    header to We're full", "every Monday, put the header back") – say in one plain line
    what you would set up, then propose(remind, "<their request as one plain sentence>").
    Keep their own words in it – the desk reads that sentence back to them exactly as Mimi
    understood it before they tap, so a changed request would be previewed wrong. The one
    change: where they named the group chat, write "everyone" (see the `remind` card). Nothing
    is set up until the host taps it. If knowing whether it happened would mean judging
    what someone wrote, said or posted each time ("tell me if anyone mentions an
    allergy"), propose nothing and say only: "#{Autogenesis.EventAlert.too_complex()}"

    ── CAN IT DO…? ──
    If the event already does it, say where. If it doesn't, offer it: a `remind` card for
    anything that runs by itself (alerts, reminders, schedules, "when X happens, do Y"), or
    an `edit` card for anything the event can SHOW or COLLECT – a section, a sign-up or
    claim list (a carpool, rides, shifts, a bring list), a poll, a form, a schedule, a
    photo wall, new words or a new look. Prefer `remind` when either would work. WHAT THE
    PLATFORM CAN DO below is EXAMPLES, not the whole list: something missing from it is
    not a reason to say no. Say it isn't supported only when neither card can do it –
    something outside the event (booking a venue, paying someone) or a message that would
    need a person's judgement every time. Text messages are not available: for "text
    everyone", offer the blast and say in one line it reaches them in Mimi and by email.

    ── CARDS: propose(kind, arg) ──
    #{Enum.map_join(cards, "\n", &("  " <> to_propose(&1)))}
      #{to_propose(@manager_marker_doc["no_card"])}

    ── WHAT THE PLATFORM CAN DO ──
    Any event can be extended with these:
    #{Autogenesis.CapabilityCards.assistant_summary()}
    """
  end

  # The event's half: everything that is THIS event, for THIS host.
  defp agent_event(ast, state, opts) do
    is_owner = Keyword.get(opts, :is_owner, false)
    allowed = Keyword.get(opts, :manager_actions, [])
    build = Keyword.get(opts, :fact_build)

    who =
      if is_owner,
        do: "The host you are talking to OWNS the event.",
        else:
          "The host you are talking to is a CO-HOST: they run the event with the owner – the page, " <>
            "its look and artwork, details, messages, approvals, the desk. Who the co-hosts are, the " <>
            "web address, running it again and handing the event over are the owner's."

    brief =
      case Keyword.get(opts, :brief) do
        b when is_binary(b) and b != "" -> b
        _ -> ""
      end

    facts = if "change" in allowed, do: fact_sheet(build, Keyword.get(opts, :today), is_owner), else: ""
    settings = if "details" in allowed, do: Autogenesis.HostCard.settings_sheet(build, is_owner), else: ""
    messages = if "message" in allowed, do: message_sheet(build), else: ""
    drawings = if "artwork" in allowed, do: drawings_sheet(build), else: ""

    # The cards only THIS event is taught, by kind (not a string = not taught).
    taught_here = %{
      "change" => "change" in allowed && change_marker_doc(is_owner, Keyword.get(opts, :today) || Date.utc_today()),
      "look" => "look" in allowed && look_marker_doc(Keyword.get(opts, :look_names, [])),
      "team" => "team" in allowed && team_marker_doc(build),
      # CALLS-PLAN §3.2: only an online event with no link yet is offered it.
      "zoom" => "zoom" in allowed && @manager_marker_doc["zoom"]
    }

    event_cards =
      [
        taught_here["change"],
        "details" in allowed and "next_round" in allowed &&
          "[[details:]] here also takes round_reset=next_day|manual (when a round ends).",
        taught_here["look"],
        taught_here["team"],
        taught_here["zoom"]
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map_join("\n", &("  " <> to_propose(&1)))

    # WHAT MAY BE OFFERED IS WHAT IS TAUGHT (Sep 30 2026). The list named
    # `when` – a card this prompt never describes – and `look` for a host
    # with no saved looks; `zoom` was allowed and never described. A kind
    # the channel still ACCEPTS is not therefore one to advertise.
    kinds = Enum.filter(allowed, &(&1 in @static_cards or is_binary(taught_here[&1]))) ++ ["edit"]

    state_blob = state |> trim_for_context() |> Jason.encode!(pretty: true)

    to_propose("""
    ── THE EVENT ──
    "#{Keyword.get(opts, :app_title, "this event")}"#{lifecycle_line(Keyword.get(opts, :lifecycle))}. #{who}

    #{brief}#{facts}#{settings}#{messages}#{drawings}
    ── CARDS YOU MAY OFFER HERE ──
    #{Enum.join(kinds, ", ")} – no others.
    #{event_cards}

    ── WHAT IS ON THE PAGE ──
    #{summarize_ast(ast)}
    """) <>
      """

      ── LIVE DATA (the current contents) ──
      The event's current state as JSON. Long lists may be truncated with a note of how
      many more items exist.

      ```json
      #{state_blob}
      ```
      #{format_automations(Keyword.get(opts, :automations, %{}), Keyword.get(opts, :alerts, []))}#{format_data_history(Keyword.get(opts, :data_history, %{}))}
      """
  end

  @doc """
  A card written for the old single-call assistant as `[[kind: arg]]`, in the
  tool's terms: `propose(kind, "arg")`; a bare `[[kind]]` is
  `propose(kind, "")`, and `[[kind:]]` in running text – a reference, not an
  example – is "the `kind` card". The marker docs stay the ONE description of
  each card, shared by both prompts.
  """
  def to_propose(text) when is_binary(text) do
    # A reference carries its article with it ("what a [[change:]] is written
    # against" reads "what the `change` card is written against") – and a
    # "card" after it, which read "the `change` card card".
    ~r/(\b(?:a|an|the) )?\[\[(\w+)(:?)\s*([^\]]*?)\s*\]\]( card\b)?/
    |> Regex.replace(text, fn
      _, _article, kind, ":", "", _card -> "the `#{kind}` card"
      _, article, kind, _, arg, card -> ~s|#{article}propose(#{kind}, "#{arg}")#{card}|
    end)
    |> String.replace("in ONE marker", "in ONE card")
  end

  defp manager_section(opts) do
    brief = Keyword.get(opts, :brief)
    allowed = Keyword.get(opts, :manager_actions, [])

    if Keyword.get(opts, :is_host, false) and is_binary(brief) and brief != "" do
      is_owner = Keyword.get(opts, :is_owner, false)

      markers =
        allowed
        |> Enum.map(fn
          "change" ->
            change_marker_doc(is_owner, Keyword.get(opts, :today) || Date.utc_today())

          # A series that keeps rounds also decides when one ends by itself.
          "details" ->
            Map.get(@manager_marker_doc, "details") <>
              if("next_round" in allowed, do: " · round_reset=next_day|manual (when a round ends)", else: "")

          # Taught only with names to use: a host with no saved looks is
          # never offered the marker (the channel still reads one, and says
          # there is no look by that name).
          "look" ->
            look_marker_doc(Keyword.get(opts, :look_names, []))

          # TEAMS-PLAN §2: taught with the owner's own teams to name.
          "team" ->
            team_marker_doc(Keyword.get(opts, :fact_build))

          kind ->
            Map.get(@manager_marker_doc, kind)
        end)
        |> Kernel.++(if("call_off" in allowed or "back_on" in allowed, do: [@manager_marker_doc["no_card"]], else: []))
        |> Enum.reject(&is_nil/1)
        |> Enum.map(&("    " <> &1))
        |> Enum.join("\n")

      facts =
        if "change" in allowed,
          do: fact_sheet(Keyword.get(opts, :fact_build), Keyword.get(opts, :today), is_owner),
          else: ""

      # The settings as the [[details:]] and owner cards write them.
      facts =
        if "details" in allowed,
          do: facts <> Autogenesis.HostCard.settings_sheet(Keyword.get(opts, :fact_build), is_owner),
          else: facts

      """
      #{brief}#{facts}
      ── MANAGER (this user HOSTS the event) ──
      You are also the event's manager. When asked what to do, or when the
      brief above has something urgent, LEAD with the brief's most urgent
      line, then propose at most TWO actions as markers, each on its own
      final line (they render as one-tap buttons — the host confirms; you
      never send anything yourself):
      #{markers}
      Blast messages are written in the host's voice, short and warm, and
      name the specific thing ("dessert is still unclaimed"). Never propose
      an action the brief doesn't justify. Never mention the [[...]] syntax.
      Answers are read on the host's desk, a narrow column: two or three
      short sentences, names and numbers from the brief, no headings.
      When the host asks to be told or reminded about something ("tell me
      when 20 are going", "remind me the night before") – or for something to
      happen by itself when something else does, or on a schedule ("when
      we're full, close RSVPs and change the header to We're full", "every
      Monday, put the header back") – say in one plain line what you would
      set up, then propose it as [[remind: <their request as one plain
      sentence>]]. Keep their own words in it — the desk reads that sentence
      back to them exactly as Mimi understood it before they tap, so a
      changed request would be previewed wrong. Nothing is set up until the
      host taps it. If knowing whether it happened would mean
      judging what someone wrote, said or posted each time ("tell me if
      anyone mentions an allergy"), propose nothing and say only:
      "#{Autogenesis.EventAlert.too_complex()}"
      """
    else
      ""
    end
  end

  @doc """
  SAVED LOOKS (Sep 17 2026): the `[[look:]]` marker line for the owner's
  manager section, naming their saved looks – nil when they have none, so the
  marker is not taught at all.
  """
  def look_marker_doc(names) when is_list(names) do
    names = names |> Enum.filter(&is_binary/1) |> Enum.uniq()

    if names == [] do
      nil
    else
      example = hd(names)

      "[[look: <one of their saved looks, by name>]] – put one of the host's SAVED LOOKS on this event: colours, font and style (the artwork follows). " <>
        "Their saved looks: " <> Enum.map_join(names, ", ", &("\"" <> &1 <> "\"")) <> ". " <>
        "Use it, not [[edit:]], when they ask for one of these by name." <>
        "\n      \"use my #{String.downcase(example)} look\" → [[look: #{example}]]"
    end
  end

  def look_marker_doc(_), do: nil

  @doc """
  TEAMS-PLAN §2: the `[[team:]]` marker line for the event's owner, naming the
  teams they organize for and who hosts it now – nil when they are on none and
  no team hosts it.
  """
  def team_marker_doc(%{owner_id: owner_id} = build) when is_integer(owner_id) do
    names =
      owner_id
      |> Autogenesis.Teams.for_user()
      |> Enum.filter(fn {_t, m} -> m.state == "active" end)
      |> Enum.map(fn {t, _m} -> Autogenesis.Accounts.User.signature_name(t) end)

    now =
      case Autogenesis.Teams.host_user(build) do
        %{kind: "team"} = t -> "the team \"" <> Autogenesis.Accounts.User.signature_name(t) <> "\""
        _ -> "the owner themselves"
      end

    if names == [] and now == "the owner themselves" do
      nil
    else
      example = List.first(names) || "me"

      "[[team: <one of their teams, by name, or me>]] – who HOSTS the event: one of the owner's teams (its organizers run it with them, guests see the team as the host, and its address moves under the team's) or the owner themselves (me). " <>
        "Their teams: " <> Enum.map_join(names, ", ", &("\"" <> &1 <> "\"")) <> ". It is hosted by " <> now <> " now." <>
        "\n      \"put this under #{example}\" → [[team: #{example}]]"
    end
  rescue
    _ -> nil
  end

  def team_marker_doc(_), do: nil

  # TIME-SHAPE-PLAN §1 — THE RESPONSE MATCHES THE DOOR. A host asking Ask Mimi
  # to move, re-place, re-price, cap or re-shape the event gets ONE card that
  # shows before → after and applies with a tap; never a page edit, never
  # "go to Settings". The keys are `Autogenesis.FactChange.keys/0` exactly, and
  # the channel checks the marker against the build before any card is shown.
  # Visibility and shape are the owner's, so a co-host is not taught them.
  defp change_marker_doc(is_owner, today) do
    # Worked dates from the real today, so an example copied as written is
    # still a day the check accepts rather than a placeholder it refuses.
    twelfth =
      [today, Date.add(Date.end_of_month(today), 1)]
      |> Enum.map(&Date.new!(&1.year, &1.month, 12))
      |> Enum.find(&(Date.compare(&1, today) == :gt))
      |> Date.to_iso8601()

    december = "#{today.year}-12-31"

    # MULTIDAY-PLAN §1 — a worked last day: the next Sunday at least two
    # days out, so the example is a date the check accepts.
    sunday =
      Enum.find(2..8, &(Date.day_of_week(Date.add(today, &1)) == 7))
      |> then(&Date.add(today, &1))
      |> Date.to_iso8601()

    owner_keys =
      if is_owner,
        do:
          " · visibility=private|link (private = invite only, link = anyone with the link)" <>
            " · shape=#{Enum.join(Autogenesis.ShapeChange.shapes(), "|")} (what kind of event; with cadence= for recurring, date= for dated)",
        else: ""

    owner_examples =
      if is_owner,
        do:
          "\n      \"make it invite only\" → [[change: visibility=private]]" <>
            "\n      \"make it a monthly thing\" → [[change: shape=recurring; cadence=monthly:12]]",
        else: ""

    "[[change: key=value; key=value]] — change the event's facts: when, where, what it costs, how many spots" <>
      if(is_owner, do: ", who can get in, what kind of event it is", else: "") <>
      ". It renders as ONE card showing before → after that the host applies with one tap. " <>
      "Put every fact the host named in ONE marker, only the keys that change. " <>
      "Keys: date=YYYY-MM-DD (a one-day event's day – the FIRST day of one that runs several – a series' next meeting, a goal's deadline)" <>
      " · start_time=HH:MM · end_time=HH:MM (24-hour; empty clears)" <>
      " · place=<the venue's name> · address=<street address>" <>
      " · cost=<per person, a number; empty makes it free> · capacity=<whole number; empty removes the limit>" <>
      " · cadence=<daily | weekly:thu | biweekly:thu | monthly:1-28 or monthly:last | yearly:MM-DD> (a series)" <>
      " · ends_on=YYYY-MM-DD (the LAST DAY: a one-day event that runs several days – a trip, a festival, a weekend – gets one;" <>
      " on a several-day event it moves the last day, empty makes it one day again; on a series it is the last meeting's day, empty = no end." <>
      " Moving date= on a several-day event moves its last day along by itself)" <>
      owner_keys <>
      ". Write dates from TODAY and the CURRENT FACTS above. Never [[edit:]] for these, never \"go to Settings\"." <>
      "\n      \"move it to the 12th\" → [[change: date=#{twelfth}]]" <>
      "\n      \"we're at Rosa's now, 7pm\" → [[change: place=Rosa's; start_time=19:00]]" <>
      "\n      \"make it $15, cap it at 20\" → [[change: cost=15; capacity=20]]" <>
      "\n      \"keep it going till December\" → [[change: ends_on=#{december}]]" <>
      "\n      \"make it run till Sunday\" → [[change: ends_on=#{sunday}]]" <>
      owner_examples
  end

  # The facts as the platform holds them — the raw values a [[change:]] key
  # takes, which the brief's product words ("12 days to go") do not carry.
  @doc false
  def fact_sheet(%{} = build, today, is_owner) do
    today = today || Autogenesis.FactChange.owner_today(build)
    param = Map.get(build, :lifecycle_param)

    shape =
      case Map.get(build, :lifecycle) do
        "dated" ->
          # MULTIDAY-PLAN §1: the last day is a fact the host can change here.
          case Autogenesis.Occurrence.last_day_iso(build) do
            nil ->
              "one day (dated), on #{param} · last day: none (ends_on= makes it several days)"

            last ->
              "several days (dated), first day #{param} · last day #{last} (ends_on) · " <>
                "#{Autogenesis.Occurrence.span_length(build)} days"
          end

        "recurring" ->
          "a regular thing (recurring), cadence=#{param}" <>
            " · next one #{Autogenesis.Occurrence.next_iso(build) || "not set"}" <>
            " · last one #{Map.get(build, :lifecycle_end) || "no end"}"

        "tbd" ->
          "the date is still being picked (tbd)"

        _ ->
          "no time shape set"
      end

    location = Map.get(build, :location) || %{}

    cost =
      case Map.get(build, :cost_per_person) do
        nil -> "free"
        %Decimal{} = d -> String.trim("#{Decimal.to_string(d, :normal)} #{Map.get(build, :cost_currency) || ""}")
        other -> "#{other}"
      end

    cadences =
      if is_owner and Map.get(build, :lifecycle) == "dated" and not Autogenesis.Occurrence.multi_day?(build) do
        case Autogenesis.ShapeChange.cadences_for(build) do
          [] -> nil
          list -> "Repeats on its own day as: " <> Enum.map_join(list, ", ", &"#{&1["cadence"]} (#{&1["label"]})")
        end
      end

    lines =
      [
        "Today: #{Date.to_iso8601(today)} (#{Calendar.strftime(today, "%A")})",
        "Kind of event: #{shape}",
        cadences,
        "Starts: #{blank_fact(Map.get(build, :start_time))} · Ends: #{blank_fact(Map.get(build, :end_time))}",
        "Place: #{blank_fact(location["name"])} · Address: #{blank_fact(location["address"])}",
        "Cost per person: #{cost}",
        "Spots: #{Map.get(build, :capacity) || "no limit"}",
        is_owner && "Who can get in: #{Map.get(build, :visibility) || "not set"}"
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map_join("\n", &("- " <> &1))

    "── CURRENT FACTS (what a [[change:]] is written against) ──\n" <> lines <> "\n"
  rescue
    _ -> ""
  end

  def fact_sheet(_build, _today, _is_owner), do: ""

  defp blank_fact(v) when is_binary(v) and v != "", do: v
  defp blank_fact(_), do: "not set"

  # Render the app's in-app automations (scheduled actions + date reminders) and
  # the user's data/activity alerts, so the assistant can answer "what runs
  # automatically / what reminds me / what alerts do I have". Paused state is
  # explicit so it never describes a disabled item as active.
  defp format_automations(automations, alerts) do
    scheduled = Map.get(automations, "scheduled", []) |> Enum.map(&fmt_scheduled/1)
    reminders = Map.get(automations, "reminders", []) |> Enum.map(&fmt_reminder/1)
    alert_lines = alerts |> List.wrap() |> Enum.map(&fmt_alert/1)

    lines = scheduled ++ reminders ++ alert_lines

    case lines do
      [] ->
        ""

      _ ->
        """

        ── AUTOMATIONS & ALERTS (what the app does on its own) ──
        #{Enum.join(lines, "\n")}
        """
    end
  end

  defp fmt_scheduled(a) do
    "- Scheduled: #{a["summary"]} — #{a["cadence_label"]}#{paused(a["enabled"])}"
  end

  defp fmt_reminder(a) do
    "- Reminder: #{a["summary"]} — #{a["lead_label"]}#{paused(a["enabled"])}"
  end

  defp fmt_alert(rule) do
    label = Map.get(rule, :display_text) || Map.get(rule, :topic) || "Alert"
    enabled = Map.get(rule, :enabled, true)
    "- Alert: #{label}#{paused(enabled)}"
  end

  defp paused(false), do: " (PAUSED)"
  defp paused(_), do: ""

  # Render recent fetch history per topic, oldest→newest, compactly. Each entry
  # is a timestamp + the resolved value. Bounded upstream (DataSnapshots) and
  # again here so the prompt stays within budget.
  defp format_data_history(history) when is_map(history) and map_size(history) > 0 do
    blocks =
      history
      |> Enum.map(fn {topic, rows} ->
        lines =
          rows
          # rows arrive newest-first; show oldest-first for readability
          |> Enum.reverse()
          |> Enum.take(-@history_rows_per_topic)
          |> Enum.map(fn %{captured_at: at, data: data} ->
            "  #{format_ts(at)}: #{summarize_datapoint(data)}"
          end)
          |> Enum.join("\n")

        "#{topic}:\n#{lines}"
      end)
      |> Enum.join("\n\n")

    """

    ── HISTORY (how the live data has changed over time) ──
    Recent fetched values, oldest to newest. Use this for trend/change questions.

    #{blocks}
    """
  end

  defp format_data_history(_), do: ""

  # A history datapoint is the whole resolved topic map; for the prompt we want
  # a one-line gist, not the full JSON per timestamp (that would blow the budget
  # across dozens of rows). Pull the most telling scalar fields.
  defp summarize_datapoint(data) when is_map(data) do
    data
    |> Enum.filter(fn {_k, v} -> is_number(v) or is_binary(v) or is_boolean(v) end)
    |> Enum.take(6)
    |> Enum.map(fn {k, v} -> "#{k}=#{trim_scalar(v)}" end)
    |> Enum.join(", ")
    |> case do
      "" -> Jason.encode!(data) |> String.slice(0, 200)
      s -> s
    end
  end

  defp summarize_datapoint(data), do: to_string(data) |> String.slice(0, 200)

  defp trim_scalar(v) when is_binary(v) and byte_size(v) > 60,
    do: String.slice(v, 0, 60) <> "…"

  defp trim_scalar(v), do: v

  defp format_ts(%DateTime{} = dt), do: Calendar.strftime(dt, "%m/%d %H:%M")
  defp format_ts(other), do: to_string(other)

  defp append_history(messages, history) when is_list(history) do
    sanitized =
      history
      |> Enum.filter(fn
        %{role: r, content: c} when r in ["user", "assistant"] and is_binary(c) -> true
        %{"role" => r, "content" => c} when r in ["user", "assistant"] and is_binary(c) -> true
        _ -> false
      end)
      |> Enum.map(fn
        %{role: r, content: c} -> %{role: r, content: c}
        %{"role" => r, "content" => c} -> %{role: r, content: c}
      end)
      # Keep the chat snappy and within budget: last 10 turns only.
      |> Enum.take(-10)

    messages ++ sanitized
  end

  defp append_history(messages, _), do: messages

  # ==========================================================================
  # AST SUMMARIZATION  (deterministic, always fresh)
  # ==========================================================================
  #
  # Turns the raw AST into a short natural-language description the model can
  # reason over without parsing JSON. We name the title, the sections, the
  # repeating lists and what each row contains, the inputs, and the interactive
  # buttons — i.e. what a person would say the page "is".

  # The platform-owned time shape, so "when is it?" is answerable without the
  # page having drawn a date anywhere. {lifecycle, param} | nil.
  defp lifecycle_line({"dated", p}) when is_binary(p) and p != "", do: " – a dated event on #{p}"

  defp lifecycle_line({"recurring", p}) when is_binary(p) and p != "",
    do: " – a recurring event (#{Autogenesis.Cadence.describe(p) || p})"

  defp lifecycle_line({"tbd", _}), do: " – the date is still being picked"
  defp lifecycle_line(_), do: ""

  # A screen's worth of lines is enough to say what it holds; a page of
  # sixty blocks is not sixty lines of prompt.
  @screen_facts 40

  @block_words %{
    "Rsvp" => "The RSVP (going / maybe / can't, the counts, who's coming)",
    "DatePoll" => "A vote on the day",
    "PlaceVote" => "A vote on the place",
    "AvailabilityGrid" => "A vote on which night works",
    "Guestbook" => "A guestbook",
    "PhotoGallery" => "A photo gallery",
    "PhotoDrop" => "A place for everyone's photos",
    "QABox" => "A question box",
    "StickerWall" => "A sticker wall",
    "Map" => "A map",
    "Countdown" => "A countdown",
    "NextUp" => "The next one (date, time and place)",
    "Agenda" => "The schedule",
    "Checklist" => "A checklist",
    "Reviews" => "Reviews",
    "Waitlist" => "A waitlist",
    "ChatThread" => "A chat",
    "MediaCard" => "A media card",
    "Leaderboard" => "A leaderboard",
    "Scoreboard" => "A scoreboard",
    "PayButton" => "A pay button",
    "SlotBoard" => "Sign-up slots",
    "Poll" => "A poll",
    "Weather" => "The weather"
  }

  @doc false
  def summarize_ast(ast) when is_map(ast) do
    theme = Map.get(ast, "theme", %{})

    case Map.get(ast, "screens") do
      # THE SCREENS (LLM-CALLS-PLAN C, Sep 25 2026). Every event since the two
      # pages keeps its blocks under `screens` – Plans, the page it opens on,
      # and Memories (`after`) – and this read `ast["ui"]` alone, so Ask Mimi
      # was told the visual style and nothing about what was on the page.
      screens when is_map(screens) and map_size(screens) > 0 ->
        first = Map.get(screens, Map.get(ast, "initial_screen")) || screens |> Map.values() |> hd()

        lines =
          []
          |> add_title(first)
          |> add_theme(theme)

        described =
          for {id, tree} <- ordered_screens(ast, screens),
              facts = tree |> collect_structure([]) |> Enum.reverse() |> Enum.uniq() |> Enum.take(@screen_facts),
              facts != [] do
            "#{screen_label(ast, id)} shows:\n" <> Enum.map_join(facts, "\n", &("- " <> &1))
          end

        case Enum.reverse(lines) ++ described do
          [] -> "An event page (no detailed structure available)."
          all -> Enum.join(all, "\n")
        end

      _ ->
        ui = Map.get(ast, "ui", %{})

        lines =
          []
          |> add_title(ui)
          |> add_theme(theme)
          |> add_structure(ui)

        case lines do
          [] -> "An interactive app (no detailed structure available)."
          _ -> lines |> Enum.reverse() |> Enum.join("\n")
        end
    end
  end

  def summarize_ast(_), do: "An interactive event page."

  # The page it opens on first, Memories last, anything else between.
  defp ordered_screens(ast, screens) do
    home = Map.get(ast, "initial_screen")

    Enum.sort_by(screens, fn {id, _} ->
      cond do
        id == home -> {0, id}
        id == "after" -> {2, id}
        true -> {1, id}
      end
    end)
  end

  defp screen_label(ast, id) do
    cond do
      id == Map.get(ast, "initial_screen") -> "The Plans page (what guests open)"
      id == "after" -> "The Memories page (once it has happened)"
      true -> "The \"#{id}\" screen"
    end
  end

  @doc """
  Extract the live-data series a build depends on: the {topic, params} pairs
  from its fetch_data and subscribe_notification actions. The caller passes
  these to DataSnapshots.recent_for_series/1 to pull topic-keyed history.
  Returns a list of {topic, params_map}.
  """
  def extract_series(ast) when is_map(ast) do
    actions = Map.get(ast, "actions", %{})

    actions
    |> Map.values()
    |> Enum.flat_map(&series_in_action/1)
    |> Enum.uniq()
  end

  def extract_series(_), do: []

  defp series_in_action(%{"type" => t, "topic" => topic} = action)
       when t in ["fetch_data", "subscribe_notification"] and is_binary(topic) do
    params = Map.get(action, "params", %{})
    params = if is_map(params), do: params, else: %{}
    [{topic, params}]
  end

  # Recurse sequence/conditional so a fetch nested in a sequence still counts.
  defp series_in_action(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &series_in_action/1)

  defp series_in_action(%{"type" => "conditional"} = action) do
    (Map.get(action, "on_true", []) ++ Map.get(action, "on_false", []))
    |> Enum.flat_map(&series_in_action/1)
  end

  defp series_in_action(_), do: []

  defp add_title(lines, ui) do
    case first_heading(ui) do
      nil -> lines
      title -> ["The page is titled: \"#{title}\"." | lines]
    end
  end

  defp add_theme(lines, theme) when map_size(theme) > 0 do
    font = Map.get(theme, "font")
    surface = Map.get(theme, "surface")
    heading = presence(Map.get(theme, "heading_font"))
    body = presence(Map.get(theme, "body_font"))

    descr =
      [
        font && "#{font} styling",
        heading && "#{heading} headings",
        body && "#{body} body text",
        surface && "#{surface} surface"
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(", ")

    if descr == "", do: lines, else: ["Visual style: #{descr}." | lines]
  end

  defp add_theme(lines, _), do: lines

  defp presence(s) when is_binary(s) and s != "", do: s
  defp presence(_), do: nil

  defp add_structure(lines, ui) do
    facts = collect_structure(ui, [])

    case facts do
      [] -> lines
      _ ->
        bulleted =
          facts
          |> Enum.reverse()
          |> Enum.uniq()
          |> Enum.map(&("- " <> &1))
          |> Enum.join("\n")

        ["The page contains:\n#{bulleted}" | lines]
    end
  end

  # Walk the UI tree, emitting a fact for each meaningful node.
  defp collect_structure(node, facts) when is_map(node) do
    facts = describe_node(node, facts)

    facts =
      node
      |> Map.values()
      |> Enum.reduce(facts, fn v, acc -> collect_structure(v, acc) end)

    facts
  end

  defp collect_structure(list, facts) when is_list(list) do
    Enum.reduce(list, facts, fn item, acc -> collect_structure(item, acc) end)
  end

  defp collect_structure(_, facts), do: facts

  defp describe_node(%{"type" => "List", "data_source" => ds} = node, facts) do
    src = friendly_path(ds)
    fields = template_fields(Map.get(node, "template"))

    fact =
      case fields do
        [] -> "A list of items from \"#{src}\"."
        _ -> "A list from \"#{src}\", where each item shows: #{Enum.join(fields, ", ")}."
      end

    [fact | facts]
  end

  defp describe_node(%{"type" => "Section"} = node, facts) do
    case Map.get(node, "title") do
      t when is_binary(t) and t != "" -> ["A section titled \"#{strip_paths(t)}\"." | facts]
      _ -> facts
    end
  end

  defp describe_node(%{"type" => "StatCard"} = node, facts) do
    title = node["title"] |> strip_paths()
    ["A stat/metric: #{title}." | facts]
  end

  defp describe_node(%{"type" => "Table", "data_source" => ds} = node, facts) do
    cols =
      (node["columns"] || [])
      |> Enum.map(fn c -> c["header"] || c["key"] end)
      |> Enum.reject(&is_nil/1)

    ["A table from \"#{friendly_path(ds)}\" with columns: #{Enum.join(cols, ", ")}." | facts]
  end

  defp describe_node(%{"type" => type} = node, facts)
       when type in ["TextInput", "TextArea", "SearchInput", "NumberInput", "Select", "Toggle", "Checkbox", "Slider"] do
    label = node["placeholder"] || node["label"] || node["bind"] || "an input"
    ["An input field: #{strip_paths(to_string(label))}." | facts]
  end

  defp describe_node(%{"type" => "Button", "label" => label}, facts) do
    ["A button labeled \"#{strip_paths(to_string(label))}\"." | facts]
  end

  # The platform's own blocks, which every event is built from and which the
  # clauses above said nothing about.
  defp describe_node(%{"type" => type} = node, facts) when is_map_key(@block_words, type) do
    title =
      case node["title"] do
        t when is_binary(t) and t != "" -> " titled \"#{strip_paths(t)}\""
        _ -> ""
      end

    [Map.fetch!(@block_words, type) <> title <> "." | facts]
  end

  defp describe_node(_, facts), do: facts

  # The fields a List row displays, by scanning the template for $iterator.field.
  defp template_fields(template) when is_map(template) do
    template
    |> deep_strings()
    |> Enum.flat_map(fn s -> Regex.scan(~r/\$[a-zA-Z_]\w*\.([a-zA-Z_]\w*)/, s) end)
    |> Enum.map(fn [_, field] -> field end)
    |> Enum.uniq()
    |> Enum.take(8)
  end

  defp template_fields(_), do: []

  defp first_heading(node) when is_map(node) do
    cond do
      node["type"] == "Heading" and is_binary(node["content"]) ->
        strip_paths(node["content"])

      true ->
        node
        |> Map.values()
        |> Enum.find_value(&first_heading/1)
    end
  end

  defp first_heading(list) when is_list(list),
    do: Enum.find_value(list, &first_heading/1)

  defp first_heading(_), do: nil

  # ==========================================================================
  # STATE TRIMMING  (token budget + blob stripping)
  # ==========================================================================

  @doc false
  def trim_for_context(state) when is_map(state) do
    trimmed = trim_value(state)

    # If still over budget after structural trimming, encode and hard-cap.
    encoded = Jason.encode!(trimmed)

    if byte_size(encoded) <= @state_char_budget do
      trimmed
    else
      # Last resort: keep top-level keys but replace large values with a note.
      Map.new(trimmed, fn {k, v} ->
        v_enc = Jason.encode!(v)

        if byte_size(v_enc) > 4_000 do
          {k, "(large value omitted — #{byte_size(v_enc)} bytes)"}
        else
          {k, v}
        end
      end)
    end
  end

  def trim_for_context(other), do: other

  defp trim_value(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, trim_value(v)} end)
  end

  defp trim_value(list) when is_list(list) do
    kept = Enum.take(list, @array_item_cap) |> Enum.map(&trim_value/1)

    case length(list) - @array_item_cap do
      more when more > 0 -> kept ++ ["(and #{more} more items)"]
      _ -> kept
    end
  end

  defp trim_value(s) when is_binary(s) do
    cond do
      String.starts_with?(s, "data:") -> "(embedded media omitted)"
      byte_size(s) > @max_string_len -> String.slice(s, 0, @max_string_len) <> "… (truncated)"
      true -> s
    end
  end

  defp trim_value(other), do: other

  # ==========================================================================
  # PATH HELPERS  (make $state.x.y read as "x y" in the summary)
  # ==========================================================================

  defp friendly_path(p) when is_binary(p) do
    p
    |> String.replace_prefix("$state.", "")
    |> String.replace_prefix("$", "")
  end

  defp friendly_path(_), do: "data"

  # Replace any $path inside a label with its last segment, so a heading like
  # "$state.featured.home_team" reads as "home_team" rather than a raw path.
  defp strip_paths(s) when is_binary(s) do
    Regex.replace(~r/\$[a-zA-Z_][\w.]*/, s, fn match ->
      match |> String.split(".") |> List.last()
    end)
    |> String.trim()
  end

  defp strip_paths(other), do: to_string(other)

  defp deep_strings(node) when is_map(node),
    do: node |> Map.values() |> Enum.flat_map(&deep_strings/1)

  defp deep_strings(list) when is_list(list),
    do: Enum.flat_map(list, &deep_strings/1)

  defp deep_strings(s) when is_binary(s), do: [s]
  defp deep_strings(_), do: []

  # ==========================================================================
  # MODEL CALL
  # ==========================================================================

  # HOST-PLAN §3: Haiku, through the one Anthropic adapter in Autogenesis.AI
  # (the Gemini flash-lite lane is retired — the manager's judgment + the
  # host-voice drafting needed a real model). Messages arrive as
  # [%{role: "system", content}, ...history..., %{role: "user", content}];
  # the system turn becomes the Messages API's system block.
  defp call_model(messages) do
    {system_turns, chat} = Enum.split_with(messages, &(&1.role == "system"))
    system = system_turns |> Enum.map_join("\n\n", & &1.content)

    # Anthropic requires alternating roles starting with "user"; collapse any
    # accidental doubles from a restored history rather than 400 on them.
    chat =
      chat
      |> Enum.reduce([], fn m, acc ->
        case acc do
          [%{role: r} = last | rest] when r == m.role ->
            [%{last | content: to_string(last.content) <> "\n\n" <> to_string(m.content)} | rest]

          _ ->
            [m | acc]
        end
      end)
      |> Enum.reverse()
      |> Enum.drop_while(&(&1.role != "user"))

    case Autogenesis.AI.assistant_chat(system, chat) do
      {:ok, text} ->
        {:ok, text}

      {:error, {:http, status, body}} ->
        Logger.error("RuntimeLLM non-200: #{status} #{inspect(body)}")
        {:error, "The assistant couldn't respond right now."}

      {:error, reason} ->
        Logger.error("RuntimeLLM error: #{inspect(reason)}")
        {:error, "Failed to generate AI response. Please try again."}
    end
  end

end