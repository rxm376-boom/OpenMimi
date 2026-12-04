defmodule Autogenesis.ComponentReference do
  @moduledoc """
  Canonical, code-grounded prop schema for every renderable component, plus the
  action / derivation / effect vocabulary (delegated to CapabilityRegistry).

  WHY THIS EXISTS: the generation prompt used to hand-list components, so an
  optional prop that lived only in the Dart renderer (e.g. Gauge `size`,
  Table `sortable`, Select `options_source`) was unreachable — the model was
  never told it existed. `reference_block/0` renders THIS data into the cached
  catalog, so the prompt can no longer drift behind the renderer.

  PRINCIPLE: this is a DECLARATIVE vocabulary. Every prop is data the renderer
  paints; none introduce arbitrary control flow or computation. Renderer-owned
  gates and lookups remain declarative. Logic lives in actions and derived_keys.
  We describe an AST-driven engine, not a Turing-complete interpreter.

  The rows below were extracted from the renderer's component methods (the keys
  each `node['...']` actually reads) and merged with RequiredPropsValidator.
  When you add a prop to a renderer component, add it here too.

  ## THE RULE THIS MODULE EXISTS TO ENFORCE

  A CONTRACT LIVES IN A TABLE THAT RENDERS INTO THE PROMPT. Prose in a comment
  is not a contract, and neither is prose in the doctrine heredoc.

  There are four such tables here and they all work the same way — ONE
  declaration, read by BOTH the prompt and a validator, so the thing the model
  is told and the thing it is judged against cannot come apart:

      @components    every prop the renderer honours  → reference_block/0
                                                      + RequiredPropsValidator
      @either_or     "needs one of these"             → the rendered line
                                                      + RequiredPropsValidator
      @prop_enums    closed value sets                → the rendered line
                                                      + ThemeTokenValidator
      @action_payloads  what a component SENDS its    → payload_suffix/1
                        action                        + PayloadContractValidator
      @icon_names    the glyph vocabulary             → the rendered block
                                                      + ThemeTokenValidator

  WHY THE RULE, in one story. In June 2026 a doctrine compression pass
  (1d20059) deleted 39 of the 42 worked component examples from `ai.ex` —
  including the only line that said Spinner's `is_loading` takes a
  `"$state.loading"` binding rather than a literal `true`. This module arrived
  21 commits later and restored the prop NAMES for all 180 components, so the
  loss was invisible: nothing was broken, the model was simply told less.
  Nobody noticed for eight months.

  A contract in a table survives that. Prose does not. When you find yourself
  writing a rule in a comment — "Bracket sends a map", "this prop wants a
  binding" — it belongs in one of the tables above, or in a new one built the
  same way.

  ## BEFORE ADDING ANYTHING HERE: is it a component at all?

  The platform has FOUR ways to declare something, and the question of which
  one a new capability wants comes up every few passes (seating charts, floor
  plans, questionnaires, FAQs; then section roles). The test is WHO NEEDS TO
  READ IT:

      the PAGE draws it                  → a COMPONENT (this table)
      the MANAGER reads it across the
        tree                             → a POINTER (claims / agenda / poll /
                                           pulse — a fact, not a block)
      the SERVER must own the write      → a PRIMITIVE (Rsvp, DatePoll,
                                           motif — identity, permissions and
                                           audience are never generated)
      it LABELS a node and the platform
        reads the label                  → a DECLARED PROP (phase, role, asks,
                                           needs, transport)

  THE RULE, IN ONE PLACE (DAYS-AND-SLOTS-PLAN §D, Sep 29 2026). SKELETON-PLAN
  points here; this is the text to keep.

    1. A pointer exists ONLY for a mechanic built out of generic components
       and actions. A platform component or action that names its own data
       IS the declaration (Settlement, DatePoll, Rsvp, a SlotBoard's
       `data_source`, a `checkout`'s `stock`), and a second declaration over
       it would be a second reader that can disagree.
    2. That declaration is only half the job. A component or action that
       holds WHAT PEOPLE TOOK ON, or counts something the host watches, is
       not finished until Mimi can READ it – and it must declare WHO as an
       identity field (`holder_key`, `via.who_key`, a board's `who_key`),
       never a display name matched back to the roster. Readers so far:
       `Claims.specs/1` (the bring lists and every appointment board, as
       commitments), `Stock` (the checkout's stock), `SettleUp`.
    3. Pointers are named after the QUESTION Mimi asks, not after a block:
       who took what and when (`claims` – a dish, a shift, a bed, a seat),
       what happens when (`agenda`), what is being decided (`poll`), the one
       headline (`pulse`). Each is ONE DECLARATION WITH OPTIONAL FIELDS, a
       map or a list of maps – `claims` and `poll` take several – not "one
       line".
    4. The schedule is the one component that keeps a pointer beside it: the
       Agenda component names its LIST, not which fields hold the time and
       the title, so the `agenda` pointer is what the d0 push and the .ics
       read.
    5. A pointer the page no longer draws stops being read (`Pointers`), the
       headline stat included. The `memories` declaration is exempt: the
       platform draws the memory itself.

  The fourth is the newest and the easiest to get wrong. A declared prop is
  read TOLERANTLY and validated NOWHERE — an unknown value reads as absent,
  the same way `phase` and `role` behave. That is deliberate: `ValidatorSuite`
  has no advisory concept (`run/1`'s tuple is destructured positionally), so a
  hint that fails a build would be a hint that breaks one. Do not add a
  validator lane for one.

  AND BEFORE YOU CONCLUDE SOMETHING IS NOT TAUGHT: read the assembled prompt.
  `mix run scripts/dump_prompt.exs` writes it out. Reading the source and
  guessing produced three wrong "this isn't taught" conclusions in a single
  session — the icon list, `$generate_id` and `@either_or` are all taught, and
  all three were proposed as missing.
  """

  # ====================================================================
  # ENUM-VALUED PROPS — the TYPED layer of the reference.
  #
  # Every value set below is CODE-GROUNDED: extracted from the renderer's
  # switch statements (variants.dart buttonColors/cardDecoration/badge/alert/
  # inputDecoration/justify/crossAlign/textAlign, design_tokens.dart
  # toneColor/space, and the _band/_flex builders). The renderer silently
  # falls back to a default on any unknown value, so a hallucinated
  # "variant":"primary-outline" ships as "works but wrong" with zero errors —
  # these sets close that gap twice: they render into the prompt (the model
  # stops guessing) and they drive PropEnumRepair (near-misses snap
  # mechanically; no fix_code roundtrip).
  #
  # When the renderer gains/renames an enum value, update it here — the
  # prompt and the repair both follow automatically.
  # ====================================================================

  @space_scale ~w(none xtight tight snug normal relaxed loose xloose section)
  # `light` is white – words over a photograph (walk, Journey 35).
  @tones ~w(accent primary accent2 secondary success warning danger info muted neutral light)

  # Closed formatter-pipe menu (mirrors the Dart Formatters.names). DEFINED
  # HERE, above reference_block/0, because that function's preamble
  # interpolates `length(@formatter_names)` and `Enum.join(@formatter_names,
  # ...)`: a module attribute read inside a function resolves to its value AT
  # THE POINT THE FUNCTION IS COMPILED, so defining it further down the file
  # (where it used to live) made both reads see `nil` — `length(nil)` raised
  # "1st argument: not a list" at runtime and crashed EVERY build in the
  # cached-catalog assembly. Same attribute-before-use rule the executor and
  # notifications modules document. When a formatter is added to the Dart
  # side, add it here in the same commit; this list is the SINGLE Elixir-side
  # source (both the doctrine's "THE MENU IS CLOSED" block and this preamble
  # interpolate it). Aliases are real menu entries: `relative` ≡
  # relative_time; `count` / `array_count` / `length` are three spellings of
  # collection length.
  @formatter_names ~w(currency number percent round date relative_time relative
                      truncate pluralize uppercase lowercase capitalize count
                      array_count length duration)

  # FORMATTER ARGUMENTS — the half the names table never carried, and the
  # reason a wrong one is invisible: Formatters.apply/2 splits the spec on ":"
  # and each formatter reads its own args, so an argument it does not know is
  # not an error — it falls through to a default. "date:full" renders a medium
  # date, "duration:h" reads seconds, "percent:two" rounds to zero places.
  # Every check in the pipeline passed, because every check only ever read the
  # NAME before the colon.
  #
  # {name, arg shape, what the values are}. Interpolated into the doctrine and
  # read by UiExpressionValidator, so the prompt and the gate cannot disagree —
  # the same single-source rule @formatter_names carries for the names.
  # Grounded in state_resolver.dart's switch, argument by argument; when the
  # Dart side gains an argument, add it here in the same commit.
  @formatter_args [
    {"currency", "[:code][:decimals]",
     "currency · currency:EUR · currency:USD:0. NO CODE MEANS THE EVENT'S OWN CURRENCY (the host's, from their locale), falling back to the viewer's for an event that declares none — which is the right default, because every money number on an event page is the EVENT's money: a per-head cost, a target, a settlement, a price. It is also what the pulse, the desk and the share card already format in, so one number reads the same on the page and on the card. Name a code only for a number that is genuinely in some other currency"},
    {"number", "[:decimals]", "number · number:2"},
    {"percent", "[:decimals]", "percent · percent:1 (decimals default 0)"},
    {"round", "[:decimals]", "round · round:1 (decimals default 0)"},
    {"date", ":short | :medium | :time | :weekday | :weekday_date",
     "date:medium \"Sep 5, 2026\" (the default) · date:short \"9/5/2026\" · date:time \"7:00 PM\" · date:weekday \"Thursday\" · date:weekday_date \"Thu, Sep 10\", all localized. date:time reads a CLOCK – an instant or \"19:00\"; a bare date has none and draws nothing, so the event's start is \"$context.event.start_time | date:time\", never $context.event.date. Reach for the weekday forms whenever the question is WHICH DAY rather than which date — a rota, a duty roster, a repeating slot. THERE IS NO LONGER FORM: \"date:long\" is accepted and renders EXACTLY as medium"},
    {"relative_time", "(none)", "\"just now\", \"12 min\", \"3 days\" — `relative` is the same formatter"},
    {"truncate", ":chars", "truncate:120 (defaults to 80)"},
    {"pluralize", ":singular:plural", "pluralize:dish:dishes — emits the NUMBER and the word (\"1 dish\", \"3 dishes\"). Omit the plural half and it just appends \"s\" (\"3 dishs\"), so always give both"},
    {"duration", "[:s | :m]",
     "the value is a count of SECONDS by default (\"12m 34s\", \"1h 05m\"); duration:m reads it as minutes"},
    {"uppercase", "(none)", ""},
    {"lowercase", "(none)", ""},
    {"capitalize", "(none)", ""},
    {"count", "(none)", "length of a bound list — `array_count` and `length` are the same formatter"}
  ]

  # Formatters whose argument set is CLOSED — the ones where a wrong value is
  # silently swallowed rather than passed through. Everything else takes an
  # open value (a currency code, a word) or a number.
  @formatter_enum_args %{
    # "long" is a legal spelling that renders as medium. Kept legal on purpose:
    # 57 corpus bindings use it, every one of them rendering correctly today,
    # and rejecting it would be inventing a defect. It is simply not taught.
    "date" => ~w(short medium long time weekday weekday_date),
    "duration" => ~w(s m)
  }

  # Formatters whose argument is a COUNT — a non-integer there means the author
  # thought they were passing something else.
  @formatter_int_args %{
    "number" => 1,
    "percent" => 1,
    "round" => 1,
    "truncate" => 1,
    # currency's FIRST arg is a code, its second the decimals.
    "currency" => 2
  }

  # ==========================================================================
  # FORM FIELD TYPES — per component, because they are NOT the same set.
  # ==========================================================================
  # CollectionForm, FormCard and ContactCapture share ONE mapping in the
  # renderer (_cfInputType). The plain Form has its own chain, which is
  # smaller — and the difference is silent, because both families fall back to
  # a one-line text box for anything they do not recognise. So a "place" field
  # on a FormCard is a text box with no geocoder and no lat/lon fill, and
  # "boolean" / "stepper" / "multiselect" / "reference" on a Form are text
  # boxes. Nothing errors; the form renders and submits a string.
  #
  # The doctrine got this wrong twice from opposite directions — first "the
  # SAME set as CollectionForm", then "CollectionForm's set PLUS stepper and
  # multiselect, the two it does not have" — while listing `place` for a family
  # that has never handled it. Both readings were written from prose rather
  # than from the renderer. form_field_parity_test now reads BOTH Dart switches
  # and holds them against this table.
  @form_field_types [
    {:cf, "CollectionForm · FormCard · ContactCapture",
     [
       {~w(text email), "TextInput"},
       {~w(number), "NumberInput"},
       {~w(stepper), "Stepper"},
       {~w(textarea), "TextArea"},
       {~w(select reference), "Select — reference points options_source at another collection"},
       {~w(multiselect multi_select), "MultiSelect — drafts a LIST, not a string"},
       {~w(toggle boolean), "Toggle"},
       {~w(checkbox), "Checkbox"},
       {~w(date), "DatePicker"},
       {~w(datetime), "DatePicker in date+time mode — ONE ISO datetime, which is what an Agenda row's \"at\" needs"},
       {~w(photo image file), "FileInput — submits the hosted URL string"}
     ]},
    {:form, "Form",
     [
       {~w(text), "single-line input"},
       {~w(number), "an input with a numeric keyboard"},
       {~w(textarea), "a 4-line input"},
       {~w(select), "Select"},
       {~w(toggle checkbox), "a switch"},
       {~w(date), "DatePicker"},
       {~w(place), "geocoder type-ahead — stores the address, fills sibling lat/lon"},
       {~w(photo image file), "FileInput"}
     ]}
  ]

  @doc "Form field types per family: [{key, label, [{aliases, input}]}]."
  def form_field_types, do: @form_field_types

  @doc """
  Read one DatePoll candidate against `date_poll_option_forms/0` (defined
  beside the table, which has to precede @prop_shapes):

      "2026-10-03"            -> {:ok, {:day, ~D[2026-10-03], nil}}
      "2026-10-03/2026-10-05" -> {:ok, {:range, ~D[2026-10-03], ~D[2026-10-05]}}

  `{:error, message}` for anything else — a message a person can read, since
  the channel replies with it. A range must end after it starts and run at
  most `Build.max_span_days/0` days (the lifecycle's own ceiling), so a poll
  can never offer a span its lock-in would refuse.
  """
  def date_poll_option(s) when is_binary(s) do
    case String.split(String.trim(s), "/") do
      [one] ->
        case Date.from_iso8601(one) do
          {:ok, d} -> {:ok, {:day, d, nil}}
          _ -> {:error, "That isn't a date."}
        end

      [a, b] ->
        max = Autogenesis.Sandbox.Build.max_span_days()

        with {:ok, first} <- Date.from_iso8601(a),
             {:ok, last} <- Date.from_iso8601(b) do
          cond do
            Date.compare(last, first) != :gt -> {:error, "A range has to end after it starts."}
            Date.diff(last, first) + 1 > max -> {:error, "An event can run at most #{max} days."}
            true -> {:ok, {:range, first, last}}
          end
        else
          _ -> {:error, "That isn't a date."}
        end

      _ ->
        {:error, "That isn't a date."}
    end
  end

  def date_poll_option(_), do: {:error, "That isn't a date."}

  @doc "The form field-type table rendered for the prompt."
  def form_field_block do
    Enum.map_join(@form_field_types, "\n", fn {_key, label, rows} ->
      body =
        Enum.map_join(rows, "\n", fn {aliases, input} ->
          "        " <> String.pad_trailing(Enum.join(aliases, " · "), 28) <> "→ " <> input
        end)

      "      " <> label <> "\n" <> body
    end)
  end

  @input_variants ~w(outline filled underline)
  @input_sizes ~w(sm md lg)
  @text_align ~w(left center right)

  # Props whose value set is the same wherever they appear (all route through
  # one DesignTokens lookup). Applied to ANY component carrying the key.
  @shared_prop_enums %{
    "tone" => @tones,
    "gap" => @space_scale,
    "padding" => @space_scale,
    "spacing" => @space_scale,
    "pad_x" => @space_scale,
    "pad_y" => @space_scale
  }

  # Component-specific enum props. "align" is deliberately NOT shared: on text
  # components it's text alignment, on Flex it's cross-axis alignment.
  # ====================================================================
  # VALUE-SHAPED PROPS — the half the June 2026 compression pass took.
  #
  # @prop_enums says WHICH values a prop may take when the set is closed.
  # This says what SHAPE a value has when it is not an enum but is also not
  # free — the props where a literal silently half-works where a binding was
  # meant. Spinner's `is_loading` is the case that started this: the doctrine
  # line teaching `"is_loading": "$state.loading"` was deleted, the generated
  # index restored the prop NAME, and "is_loading: true" has read as
  # reasonable ever since.
  #
  # EVERY ENTRY IS GROUNDED, not guessed — either from the deleted doctrine
  # line or from unanimous corpus usage (markers 25/25 bindings, `to` 43/43,
  # `of` 4/4). Props the corpus genuinely uses both ways (`max`, `value`) are
  # deliberately absent: a shape hint that is wrong half the time is worse
  # than none. Grow this when you find the next one.
  # ====================================================================

  # DATEPOLL OPTION SHAPES (MULTIDAY-PLAN §5). A candidate is one ISO day or
  # one ISO interval — the group picking a WEEKEND rather than a day. ONE
  # table, three readers: the prompt's component line (the @prop_shapes entry
  # below is built from it), DatePollValidator (a seeded candidate in neither
  # form, or a range the platform would refuse) and the channel (a vote on,
  # or a lock-in of, anything else is refused), all through
  # date_poll_option/1. The range's ceiling is the lifecycle's own
  # (`Build.max_span_days/0`), so the poll can never offer a span the lock
  # would then refuse to write.
  @date_poll_option_forms [
    {:day, "YYYY-MM-DD"},
    {:range, "YYYY-MM-DD/YYYY-MM-DD"}
  ]

  # A SECTION'S PHASE (PHASE-PLAN §1) — when it leads. The platform's three
  # phases plus "always". Retired from the prompt (COMPONENT-CONTRACT-PLAN §9);
  # PropEnumRepair still reads the set so an old value snaps or drops.
  @section_phases ~w(before during after always)

  @date_poll_options_shape "$state list of " <>
                             Enum.map_join(@date_poll_option_forms, " | ", fn {_kind, form} -> ~s("#{form}") end) <>
                             " (a range is first/last day, inclusive)"

  # ====================================================================
  # PLATFORM PARTS: A CORE, A PRESET AND SLOTS (COMPONENT-CONTRACT-PLAN §4).
  #
  # A part the platform draws (the Rsvp first) keeps its CORE – every state
  # the host's settings depend on – and opens two things around it: a PRESET,
  # a named look for the whole part that never changes behaviour or data, and
  # SLOTS, role-named areas that take display blocks (a crest, a picture, a
  # line of the host's words). Every preset draws every slot, so changing the
  # look never drops what the host put there.
  #
  # ONE table, five readers: the prompt (`part_contract_block/0`), the enum
  # repair (the "preset" set in @prop_enums is built from it, so an unknown
  # preset snaps or drops to the default), `PartSlotValidator` (slot names
  # and what may go in), `AstWalker` (slot contents are ordinary nodes every
  # validator and repair visits) and the renderer and edit sheet, which draw
  # exactly these names.
  # ====================================================================
  #
  # The photo drop takes a header and footer around its native gallery.
  # Parts with no display slots still expose their preset selector. Ordinary
  # polls are built from regular blocks plus the poll pointer.
  #
  # THE PLACE VOTE (owner, Sep 25 2026: "make place poll designed after date
  # poll") takes the date vote's looks and slots; "cards" is its calendar –
  # each place a tile, side by side.
  @part_contracts %{
    "Rsvp" => %{
      default: "card",
      presets: [
        {"card", "the full answer card: the question, the answer buttons, the party-size step and who's coming (the default)"},
        {"compact", "just the buttons and one line – \"12 going · See who's coming\" – for an Rsvp inside the opening Band"},
        {"poster", "an invitation: the question large, big answer buttons, the count prominent – a party, a launch, a night out"},
        {"list", "who's coming first, the answer under it – a small dinner or a club, where the names are the point"}
      ],
      slots: [
        {"header", "above the question – a crest, a picture, a line in the host's words"},
        {"aside", "beside the answer, under it on a narrow screen – a picture or a short line"},
        {"footer", "under the part – a small note"}
      ]
    },
    "DatePoll" => %{
      default: "list",
      presets: [
        {"list", "the days as rows, each with its count and who picked it (the default)"},
        {"calendar", "each day a calendar tile, the date large, side by side – a handful of days to choose from"},
        {"poster", "the question large on the event's colour, the day in the lead called out above the days"},
        {"compact", "tight rows with no card around them – for a vote inside a section with its own heading"}
      ],
      slots: [
        {"header", "above the question – a picture, a line in the host's words"},
        {"aside", "beside the days, under them on a narrow screen – a picture or a short line"},
        {"footer", "under the part – a small note"}
      ]
    },
    "PlaceVote" => %{
      default: "list",
      presets: [
        {"list", "the places as rows, each with its count and who picked it (the default)"},
        {"cards", "each place a tile, its name large, side by side – a handful of places to choose from"},
        {"poster", "the question large on the event's colour, the place in the lead called out above the list"},
        {"compact", "tight rows with no card around them – for a vote inside a section with its own heading"}
      ],
      slots: [
        {"header", "above the question – a picture, a line in the host's words"},
        {"aside", "beside the places, under them on a narrow screen – a picture or a short line"},
        {"footer", "under the part – a small note"}
      ]
    },
    "NextUp" => %{
      default: "card",
      presets: [
        {"card", "the date on a spine beside the countdown, the time and the place (the default)"},
        {"ticket", "a ticket: the date on a stub in the event's colour, the details beside it"},
        {"banner", "the countdown large and centred on the event's colour, the date and place under it"},
        {"line", "one quiet line with no card – the date, time, place and countdown – for a page that leads with something else"}
      ],
      slots: [
        {"header", "above the date – a picture, a line in the host's words"},
        {"aside", "beside the date, under it on a narrow screen – a picture or a short line"},
        {"footer", "under the part – a small note"}
      ]
    },
    # The platform's photo drop, as a block (COMPONENT-CONTRACT-PLAN §5):
    # the photos and clips guests add, the host's approval gate, saving,
    # hearts – all the platform's. Only the look is the page's.
    "PhotoDrop" => %{
      default: "sheet",
      presets: [
        {"sheet", "a contact sheet: small square photos, three or more across (the default)"},
        {"wall", "big photos, two across – a night that was mostly pictures"},
        {"strip", "one row that scrolls sideways – the photos as a ribbon under the words"}
      ],
      slots: [
        {"header", "above the photo drop – a heading, picture or invitation to share"},
        {"footer", "below the photo drop – a caption or a note from the host"}
      ]
    },
    "Guestbook" => %{
      default: "card",
      presets: [
        {"card", "a card with the sign button above the notes (the default)"},
        {"notes", "each note on its own slip, side by side where there is room – a party, a leaving do"},
        {"open", "no card: the notes as a running list with a rule between them – a memorial, a thank-you page"}
      ],
      slots: []
    },
    "QABox" => %{
      default: "open",
      presets: [
        {"open", "the ask box, then each answered question on its own card (the default)"},
        {"card", "the whole box in one card"},
        {"list", "answered questions as a plain list, the question in bold and the answer under it"}
      ],
      slots: []
    },
    "StickerWall" => %{
      default: "scatter",
      presets: [
        {"scatter", "stickers scattered across a wall, each at its own angle (the default)"},
        {"grid", "stickers in tidy rows"},
        {"band", "the wall on the event's colour, stickers scattered large"}
      ],
      slots: []
    },
    "PayButton" => %{
      default: "button",
      presets: [
        {"button", "a button in the event's colour with the amount on it (the default)"},
        {"card", "a small card: the amount large, what it is for, and the button"},
        {"link", "a quiet line of words to tap – for a page where paying is a footnote"}
      ],
      slots: []
    },
    "Countdown" => %{
      default: "number",
      presets: [
        {"number", "the number large with its words under it (the default)"},
        {"tile", "the number in a tile of the event's colour"},
        {"line", "one line of words – \"3 days to go\""}
      ],
      slots: []
    },
    "ProfileHeader" => %{
      default: "banner",
      presets: [
        {"banner", "the host on a band of the event's colour (the default)"},
        {"poster", "a full-bleed poster, the host's picture and name large"},
        {"polaroid", "the host's picture as a tilted photo print"},
        {"minimal", "the name in type and nothing else"},
        {"centered", "the picture and name centred on the page"},
        {"compact", "a small picture and the name on one line"},
        {"split", "the picture on one side, the words on the other"}
      ],
      slots: []
    },
    "WeatherCard" => %{
      default: "card",
      presets: [
        {"card", "the conditions and the days around the event on a soft card (the default)"},
        {"strip", "one line: the sky, the temperature and the words"},
        {"big", "the temperature large and centred, the days under it"}
      ],
      slots: []
    },
    "AirQualityCard" => %{
      default: "card",
      presets: [
        {"card", "the reading, what it means and the detail on a card (the default)"},
        {"strip", "one line: the reading and what it means"},
        {"big", "the reading large and centred"}
      ],
      slots: []
    },
    "Scoreboard" => %{
      default: "cards",
      presets: [
        {"cards", "each match on its own card (the default)"},
        {"rows", "one line per match – a round of fixtures"},
        {"hero", "the first match large, the rest as lines under it – the game everyone is watching"}
      ],
      slots: []
    },
    "Map" => %{
      default: "card",
      presets: [
        {"card", "the map in a rounded card (the default)"},
        {"wide", "a short, wide strip – for one place"},
        {"tall", "a tall map – for a route or a day of stops"}
      ],
      slots: []
    }
  }

  # What a slot may hold: DISPLAY blocks only (COMPONENT-CONTRACT-PLAN §4).
  # Nothing a guest can tap sits beside the Going button, where it would read
  # as part of answering. Flex and Container only arrange these same blocks.
  @slot_blocks ~w(Text Heading Overline Markdown EditInline Image Icon Avatar Badge Divider Spacer Countdown Callout Flex Container)

  @rsvp_presets Enum.map(@part_contracts["Rsvp"].presets, &elem(&1, 0))

  @rsvp_slots_shape "{" <>
                      Enum.map_join(@part_contracts["Rsvp"].slots, " | ", &elem(&1, 0)) <>
                      ": [display blocks]}"

  @prop_shapes %{
    "Rsvp" => %{"slots" => @rsvp_slots_shape},
    "PhotoDrop" => %{
      "slots" => "{" <> Enum.map_join(@part_contracts["PhotoDrop"].slots, " | ", &elem(&1, 0)) <> ": [display blocks]}"
    },
    "NextUp" => %{
      "slots" => "{" <> Enum.map_join(@part_contracts["NextUp"].slots, " | ", &elem(&1, 0)) <> ": [display blocks]}"
    },
    "Spinner" => %{"is_loading" => "$state bool"},
    "Modal" => %{"is_open" => "$state bool"},
    "Map" => %{"markers" => "$state list, or $context.event.markers"},
    "Countdown" => %{"to" => "$context.event.date, or a $state date"},
    "ProgressBar" => %{"of" => "$state list"},
    "DatePoll" => %{
      "options" => @date_poll_options_shape,
      "slots" => "{" <> Enum.map_join(@part_contracts["DatePoll"].slots, " | ", &elem(&1, 0)) <> ": [display blocks]}"
    },
    "PlaceVote" => %{
      "slots" => "{" <> Enum.map_join(@part_contracts["PlaceVote"].slots, " | ", &elem(&1, 0)) <> ": [display blocks]}"
    }
  }

  @doc "Binding and object shapes for the props that require a structured value."
  def binding_shapes(name), do: Map.get(@prop_shapes, name, %{})

  @doc "When a Section may lead: the platform's three phases plus \"always\"."
  def section_phases, do: @section_phases

  @doc "The accepted DatePoll candidate forms: [{kind, form}] (MULTIDAY-PLAN §5)."
  def date_poll_option_forms, do: @date_poll_option_forms

  @doc "Every platform part with a preset and slots: %{type => %{default, presets, slots}}."
  def part_contracts, do: @part_contracts

  @doc "The part contract for a component type, or nil."
  def part_contract(type) when is_binary(type), do: Map.get(@part_contracts, type)
  def part_contract(_), do: nil

  @doc "A part's preset names, default first in the table's order; [] for anything else."
  def presets_for(type), do: (part_contract(type) || %{presets: []}).presets |> Enum.map(&elem(&1, 0))

  @doc "A part's default preset, or nil."
  def default_preset(type), do: (part_contract(type) || %{})[:default]

  @doc "A part's slot names; [] for anything else."
  def slots_for(type), do: (part_contract(type) || %{slots: []}).slots |> Enum.map(&elem(&1, 0))

  @doc "The component types a slot may hold."
  def slot_blocks, do: @slot_blocks

  @doc """
  The prompt's block for the platform parts: each part's presets and slots,
  and what a slot may hold. Rendered from @part_contracts.
  """
  def part_contract_block do
    parts =
      @part_contracts
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join("\n\n", fn {type, c} ->
        presets = Enum.map_join(c.presets, "\n", fn {name, desc} -> "      #{name} – #{desc}" end)
        slots = Enum.map_join(c.slots, "\n", fn {name, desc} -> "      #{name} – #{desc}" end)
        head = "    #{type}\n    \"preset\" (default #{c.default}):\n#{presets}"
        if c.slots == [], do: head <> "\n    no slots", else: head <> "\n    \"slots\":\n#{slots}"
      end)

    """
    PLATFORM PARTS – A PRESET AND SLOTS. The platform draws these parts and
    every state the host's settings depend on; YOU choose how the part looks
    and what surrounds it, never how it works. Pick a "preset" by name to suit
    the occasion – a preset changes the look only, never what the part does,
    shows the host or stores – and, on a part that has them, put decoration
    INSIDE it through "slots" – a map from slot name to a list of display
    blocks (#{Enum.join(@slot_blocks, ", ")}). Nothing a guest taps goes in a
    slot. Never rebuild a part's buttons or lists yourself.

    #{parts}
    """
  end

  @prop_enums %{
    "Section" => %{"phase" => @section_phases, "title_size" => ~w(sm md lg xl), "treatment" => ~w(plain paper accent)},
    # Who sees who did it (Autogenesis.GuestNames reads the same sets).
    "QABox" => %{"identity" => ~w(anonymous hosts everyone)},
    "StickerWall" => %{"identity" => ~w(hosts everyone)},
    # Who records a winner (Autogenesis.BracketGate): the two sides playing
    # and the hosts (players, the default), everybody, or the hosts alone.
    "Bracket" => %{"recorded_by" => ~w(players anyone hosts)},
    # …and who sees the names on a PEOPLE LIST (a sign-up sheet, who's
    # bringing what, a date poll's voters, a grid's marks). guest_list, the
    # default, follows the event's guest-list setting; the host overrides it
    # on the block. Only meaningful on a block showing such a list.
    "DatePoll" => %{"identity" => ~w(guest_list hosts everyone)},
    "PlaceVote" => %{"identity" => ~w(guest_list hosts everyone)},
    "AvailabilityGrid" => %{"identity" => ~w(guest_list hosts everyone)},
    "Table" => %{"identity" => ~w(guest_list hosts everyone)},
    # value_format: how the scores read – a plain number (the default) or the
    # event's money ("currency"), for a board that sums prices or bids.
    "Leaderboard" => %{"identity" => ~w(guest_list hosts everyone), "value_format" => ~w(number currency)},
    "Button" => %{
      "variant" => ~w(primary secondary subtle ghost outlined danger gradient dashed),
      "size" => ~w(sm md lg xl),
      # Horizontal placement of a content-width (non-full_width) button within
      # its column. Default start (left); a bad value falls back to start.
      "align" => ~w(start center end)
    },
    "Card" => %{
      "variant" => ~w(surface elevated outlined ghost inset accent gradient tile bordered glass)
    },
    # The renderer's own switches (Variants.imageFit / imageRadius). "fill"
    # stretches the picture out of shape and is not offered; an unknown
    # radius used to fall silently to the card radius, which is what absent
    # means.
    "Image" => %{
      "fit" => ~w(cover contain),
      "radius" => ~w(none small large full),
      "width" => ~w(small medium large full),
      "align" => ~w(start center end)
    },
    # A Spacer's size is a SPACE step (Divider's spacing is the shared one).
    "Spacer" => %{"size" => @space_scale},
    "Icon" => %{"size" => ~w(sm md lg xl)},
    "Avatar" => %{"size" => ~w(sm md lg xl)},
    # "grouped" = one shared card holding flat rows (favorite spots, settings,
    # a compact reference list). Default (absent) = a stack of row-cards, one
    # per row, which is what an actionable list wants.
    "List" => %{"variant" => ~w(grouped), "identity" => ~w(guest_list hosts everyone)},
    "Badge" => %{"variant" => ~w(soft solid outlined)},
    "Alert" => %{"variant" => ~w(soft solid outlined)},
    "MediaCard" => %{
      # What a typed phrase means. "auto" lets the resolver decide from the link.
      "kind" => ~w(music video auto),
      # The only live source today. Absent = an owner-filled slot via "bind".
      "source" => ~w(now_playing),
      # hero = big art on top (a song of the moment); row = compact art-left
      # line (a sidebar/list context).
      "variant" => ~w(hero row)
    },
    # COVER-PLAN §1 "fill": what is behind the OPENING banner's words when the
    # event has a cover – "page" (the default: the page background, the
    # cover's own blur) or "own" (its `background`). Read only on the opening
    # banner; anywhere else a Band always wears its background.
    # COVER-PLAN §4 "cover_layout" / "cover_size": where the OPENING banner's
    # cover sits against its words (top | left | right | card | over | none;
    # absent = Auto; "over" lays the words on the picture's lower part, over
    # a shade the platform draws) and how big it is (small | medium | large |
    # full; absent = Auto).
    # The picture keeps its shape at every size – a smaller one is narrower,
    # never a new crop. Read only on the opening banner, like "fill".
    "Band" => %{
      "background" => ~w(none surface alt inset accent accent-soft),
      "fill" => ~w(page own),
      "cover_layout" => ~w(top left right card over none),
      "cover_size" => ~w(small medium large full)
    },
    # GUESTS §1. "off" (the default) is the bare stepper; "optional" asks for
    # a name per head and takes a number when one is not known yet;
    # "required" means nobody comes unnamed and the party size IS the names.
    # "layout" compact (EVENT-PAGE-PLAN §3): the answer inside the opening
    # banner – buttons and one line, the list a tap away.
    # "preset" (COMPONENT-CONTRACT-PLAN §4) is the part's look, from
    # @part_contracts; "layout" is its older spelling (full | compact), read
    # while shells and exemplars still carry it.
    "Rsvp" => %{"guest_names" => ~w(off optional required), "layout" => ~w(full compact), "preset" => @rsvp_presets, "when_full" => ~w(waitlist closed)},
    "Flex" => %{
      # col/vertical are accepted spellings the renderer folds into column.
      "direction" => ~w(row column col vertical),
      "justify" => ~w(start center end between around evenly),
      "align" => ~w(start center end stretch)
    },
    # "weight" absent is regular; the renderer knows these three and reads
    # anything else as regular too.
    "Text" => %{"align" => @text_align, "weight" => ~w(medium semibold bold)},
    "Heading" => %{"align" => @text_align},
    # SIZE, BOTH DOORS (journey 10, Oct 1 2026): a host could size a Text and
    # a Heading from the block's style sheet, and not the two lines every
    # event's top band is made of – its name (an EditInline) and the small
    # line above it (an Overline). An Overline's "size" is a type step; an
    # EditInline's "variant" is the heading role it draws in (absent: body
    # text at its "size"). "display" and "heading" are spellings 100+
    # exemplars carry, drawn as h1 and h2 (the nearest steps; the renderer's
    # EditInline) – kept so nothing stored is repaired away.
    "Overline" => %{"align" => @text_align, "size" => ~w(sm md lg xl)},
    "EditInline" => %{
      "align" => @text_align,
      "variant" => ~w(h4 h3 h2 h1 display2 display1 display heading overline)
    },
    "Countdown" => %{"align" => @text_align},
    "SpinWheel" => %{"variant" => ~w(wheel bottle)},
    # Layout variants are the header's visual-DNA lever: poster is the
    # full-bleed hero, polaroid the tilted photo print, minimal pure type.
    "ProfileHeader" => %{
      "layout" => ~w(banner poster polaroid minimal centered compact split)
    },
    "TextInput" => %{"variant" => @input_variants, "size" => @input_sizes},
    "TextArea" => %{"variant" => @input_variants, "size" => @input_sizes},
    "Select" => %{"variant" => @input_variants, "size" => @input_sizes},
    "NumberInput" => %{"variant" => @input_variants, "size" => @input_sizes},
    "SearchInput" => %{"variant" => @input_variants, "size" => @input_sizes}
  }

  # COMPONENT-CONTRACT-PLAN §5: every platform part's "preset" set comes from
  # @part_contracts, so a part added to the table is an enum here – the
  # model is taught it, PropEnumRepair holds it and the host's style door
  # takes exactly it, with no second list to keep.
  @prop_enums Enum.reduce(@part_contracts, @prop_enums, fn {type, c}, acc ->
                names = Enum.map(c.presets, &elem(&1, 0))
                Map.update(acc, type, %{"preset" => names}, &Map.put(&1, "preset", names))
              end)

  # The renderer's FULL icon vocabulary (every `case` in _iconData, aliases
  # included). An unknown name renders a neutral dot, so this set feeds (a) the
  # generated ICON NAMES prompt section, (b) PropEnumRepair's SNAP-ONLY icon
  # pass — near-misses snap ("trash_can" → "trash"), everything else is left
  # untouched, because icon props legally take emojis and the dot placeholder
  # beats guessing — and (c) ThemeTokenValidator's @icons, which derives from
  # this list rather than keeping a second copy.
  #
  # THIS LIST IS THE SINGLE SOURCE. It used to be one of three, and the three
  # disagreed in both directions: the last twelve names on the list below
  # (inventory…past) were advertised to the model and resolved by the renderer,
  # but absent from the validator's set — so repair_icon DELETED them, and a
  # shop app that asked for "store" got a blank dot. Meanwhile the pets /
  # medication / water names the validator accepted were never advertised, so
  # the model had no way to learn they existed. Every name here is verified
  # against _iconData in ast_renderer.dart.
  #
  # KEEP THIS AS WIDE AS THE RENDERER. The same drift recurred a second time in
  # the other direction: the renderer resolved crown / winner / rocket / target
  # / lightbulb / briefcase and a dozen more that were never listed here, so
  # repair_icon — whose contract is "anything not known is dropped" — deleted
  # icons the renderer paints perfectly. The parity test now asserts BOTH
  # directions, so a `case` added to _iconData without a name added here fails
  # the build. A narrow vocabulary has no upside: an unresolved name costs a
  # visibly missing affordance, an extra entry costs one word.
  @icon_names ~w(
    check check_circle done x close cancel user person profile account users
    people group star favorite trophy award gift reward heart like search plus
    add new minus remove trash delete edit pencil settings gear cog menu more
    more_vert kebab overflow more_horiz arrow arrow_forward chevron_right next
    arrow_back back chevron_left prev up arrow_up trending_up down arrow_down
    trending_down home link share external open clock time schedule bell
    notification alert calendar date event chart bar_chart analytics dollar
    money payment cash cart shopping bag tag label location pin map place mail
    email envelope phone call camera photo image lock secure private info
    warning flag list grid filter refresh sync play pause chat message messages
    comment inbox scale balance receipt invoice bill restaurant food dining
    board kanban folder directory book journal notebook diary read note notes
    memo icecream ice_cream dessert treat inventory stock box package supplies
    store shop storefront market history recent past
    pets paw dog cat animal
    medication pill pills meds med vaccine vaccines syringe
    water water_drop droplet
    external-link
    crown winner champion rocket launch target goal bulb idea lightbulb
    briefcase work portfolio log arrow_right arrow-right
    copy duplicate clone download export upload import send submit print
    printer sort reorder key password shield security protected unlock
    lock_open eye view visible preview eye_off hidden invisible bookmark save
    saved globe world web public help question faq error problem
    fire flame streak hot bolt zap lightning energy power
    run running walk fitness exercise workout bike bicycle cycling car drive
    vehicle commute bus coach plane flight travel trip ball sport sports game
    sun sunny weather day moon night sleep cloud forecast temperature
    thermometer thermostat leaf plant eco garden coffee cafe drink bed rest
    music song audio video movie film mic microphone voice record
    wallet bank savings ticket pass admission smile mood happy trending growth
    expand collapse
  )

  # EITHER-OR requirements: "at least ONE of these". Distinct from a component's
  # required list, which means "all of these".
  #
  # These lived only inside RequiredPropsValidator as nine hand-written `if`
  # blocks, so they were invisible three ways at once: the model was never told
  # them (this reference renders required props, and these were not in it),
  # CapabilityParityTest could not see them (it diffs the @required_props MAP),
  # and no repair covers them. Prose in the catalog happened to backstop eight
  # of the nine — Banner was the exception, and the catalog also carried a
  # Banner example with neither `content` nor `title`, so the one component the
  # prose missed was also the one being actively taught wrong.
  #
  # The map is the single source now: this module renders it into the prompt and
  # RequiredPropsValidator enforces it. `msg` is the validator's message when a
  # generic one would be unhelpful.
  @either_or %{
    "Image" => {~w(src query), nil},
    "AudioPlayer" =>
      {~w(src url bind),
       "Component 'AudioPlayer' needs 'src'/'url' (a track to play) or 'bind' (an owner-fillable song slot)."},
    "MediaCard" =>
      {~w(bind source),
       "Component 'MediaCard' needs 'bind' (an owner-fillable song/video slot — a bare $state key) or 'source':'now_playing' (the owner's connected Spotify)."},
    "PhotoGallery" => {~w(bind data_source), nil},
    # An IMPORT-ONLY FileInput has nothing to bind: the picked CSV goes straight
    # to the server, the collection refreshes for everyone, and the renderer
    # reads `node['bind'] ?? ''`. The doctrine's own RUNTIME DATA IMPORT recipe
    # is {"accept":"csv","import_to":"<collection>"} with no bind — so requiring
    # it rejected the platform's recommended spelling and failed a route-test
    # build for following the recipe. Same shape as the List/CollectionForm
    # either-ors above.
    "FileInput" =>
      {~w(bind import_to),
       "Component 'FileInput' needs 'bind' (the $local key the hosted URL lands in) or " <>
         "'import_to' (a collection to bulk-load a CSV into, which the server writes itself)."},
    # A durable-collection List needs no data_source: the renderer falls back to
    # `node['data_source'] ?? '$state.<collection>'`, and the canonical CRUD
    # one-liner the catalog teaches — {"type":"List","collection":"ideas",
    # "manage":true,…} — deliberately omits it. Requiring it outright rejected
    # the platform's own recommended spelling; job-hunt and price-watch both
    # ship it today.
    "List" =>
      {~w(data_source collection),
       "Component 'List' needs 'data_source' (a $state/$local array path) or 'collection' " <>
         "(a durable collection, whose rows the renderer binds for you)."},
    # ManagedListRepair.collect_managed/1 matches `node["type"] in ~w(List Table)`
    # and default_data_source/1 fills "$state.<collection>" for both, so the
    # doctrine's "put collection and manage:true on a List (or Table)" holds for
    # Table too. It was listed to the builder as hard-requiring data_source anyway.
    "Table" =>
      {~w(data_source collection),
       "Component 'Table' needs 'data_source' (a $state/$local array path) or 'collection' " <>
         "(a durable collection, whose rows the renderer binds for you)."},
    # Same shape one component over: with a "collection", the managed-list macro
    # wires the insert/update, so submit_action is the ESCAPE HATCH for a custom
    # submit, not a requirement. The catalog's own CollectionForm example omits
    # it; job-hunt and portfolio-hq follow that example and were rejected for it.
    "CollectionForm" =>
      {~w(submit_action collection),
       "Component 'CollectionForm' needs 'collection' (the macro wires submit for you) or " <>
         "'submit_action' (your own handler)."},
    "Banner" => {~w(content title), nil},
    "CodeBlock" => {~w(content code), nil},
    "SlotPicker" => {~w(data_source generate), nil},
    "FormCard" =>
      {~w(submit submit_action action_id),
       "Component 'FormCard' needs a submit action: 'submit' (or 'submit_action'/'action_id')."},
    "AsyncContent" => {~w(source data_source), nil},
    "SpinWheel" => {~w(options options_source), nil},
    "Bracket" =>
      {~w(entrants entrants_source from_rsvp),
       "Component 'Bracket' needs a field: 'entrants' (a literal list of names in seed order), 'entrants_source' (a binding to names or {name} rows) or 'from_rsvp': true (everyone going)."},
    # The option components carry the same shape, but the validator additionally
    # requires the list to be NON-EMPTY (a present-but-empty options list is as
    # dead as a missing one). Listed here so the model SEES the requirement; the
    # emptiness check stays in the validator, which owns the message for them.
    "Select" => {~w(options options_source), :non_empty},
    "RadioGroup" => {~w(options options_source), :non_empty},
    "SegmentedControl" => {~w(options options_source), :non_empty},
    "MultiSelect" => {~w(options options_source), :non_empty},
    # THE SERIES CONSUMERS. Each takes either a pre-aggregated `data_source`
    # (a derived_key) or an inline `source` it aggregates itself. Neither is
    # required alone; one of them is, because a series component with no rows
    # at all renders nothing and reports nothing.
    # `series` belongs in Chart's group: a multi-series chart carries its rows
    # on each series entry and legitimately has neither top-level prop. Leaving
    # it out rejected the very shape the catalog's own comparison example
    # teaches — the same catalog-contradicts-the-validator failure the Banner
    # rule above was written to fix.
    "Chart" =>
      {~w(data_source source series),
       "Component 'Chart' needs rows: 'source' (aggregate inline — \"source\":\"$state.logs\",\"group_by\":\"user_name\",\"sum\":\"distance\"), 'data_source' (a pre-aggregated [{label,value}] key), or 'series' (a list of either of those, one per line/bar group). Prefer 'source': a single-use derived key feeding one chart is the shape that silently blanks when it is renamed."},
    "Leaderboard" =>
      {~w(data_source source),
       "Component 'Leaderboard' needs rows: 'source' (aggregate inline — \"source\":\"$state.logs\",\"group_by\":\"user_name\",\"sum\":\"distance\") or 'data_source' (a pre-aggregated [{label,value}] key)."},
    "Funnel" =>
      {~w(data_source source),
       "Component 'Funnel' needs stages: 'source' (aggregate inline — \"source\":\"$state.deals\",\"group_by\":\"stage\",\"sum\":\"value\",\"labels\":[…] to pin the stage order) or 'data_source' (a pre-aggregated [{label,value}] key)."},
    "Sparkline" =>
      {~w(data_source source),
       "Component 'Sparkline' needs points: 'source' (aggregate inline — \"source\":\"$state.readings\",\"bucket\":\"day\",\"date_field\":\"at\",\"avg\":\"value\") or 'data_source' (a list of numbers or {value} rows)."}
  }

  @doc """
  Components requiring at least one of a set of props: `%{name => {props, msg}}`.
  Rendered into the prompt as `<a|b>` and enforced by RequiredPropsValidator.
  """
  def either_or, do: @either_or

  @doc "The either-or rule for one component, or nil."
  def either_or(name), do: Map.get(@either_or, name)

  @doc "Every icon name the renderer resolves (aliases included)."
  def icon_names, do: @icon_names

  @doc "Component-specific enum props (for prompt rendering / tooling)."
  def prop_enums, do: @prop_enums

  # These properties select a field on each row. Even a field named "neutral"
  # is a field name in this position, never a literal display tone.
  @row_selectors %{
    "Agenda" => ~w(date_field time_field title subtitle image tone),
    "Timeline" => ~w(title subtitle time_field)
  }

  def row_selectors(type), do: Map.get(@row_selectors, type, [])

  @doc "Cross-component enum defaults, before applying row-selector contracts."
  def shared_prop_enums, do: @shared_prop_enums

  @doc """
  Every enum-valued prop for a component type — shared sets merged under the
  component-specific ones. Drives PropEnumRepair.
  """
  def enum_props_for(type) when is_binary(type),
    do: @shared_prop_enums |> Map.merge(Map.get(@prop_enums, type, %{})) |> Map.drop(row_selectors(type))

  def enum_props_for(_), do: @shared_prop_enums

  # {name, group, required_props, optional_props}
  @components [
    # No max_width: the renderer collapses every declared width onto the one
    # shared platform column (astSnapContentWidth), the catalog explicitly says
    # "Do NOT set max_width", and no template sets it. Advertising it here was
    # the catalog contradicting the doctrine three pages later, and the model
    # believing the catalog.
    {"Page", :layout, [], ~w(children layout gap present)},
    {"Band", :layout, [],
     ~w(background children content_width pad_x pad_y background_image background_fit scrim fill)},
    {"Container", :layout, [], ~w(children padding)},
    # Section: the page's own chapters. Two DECLARATIONS on it, both optional
    # and both read by the platform rather than drawn: `phase` (before |
    # during | after | always — when this section leads, PHASE-PLAN §1) and
    # `role` (what it is ABOUT, OCCASION-PLAN §1). `role` is one of
    # location | transport | schedule | food | stuff | money | people |
    # memories | updates, and it earns the section a chip in the page's jump
    # bar and lets the manager read what the page HAS instead of guessing
    # from what it contains. Declare the DOMINANT one; a section about two
    # things declares neither. Undeclared is always fine. Which PAGE it is on
    # is the screen it sits in (EventPages), never a prop.
    #
    # `title_size` (owner, Sep 30 2026) is how big its title is drawn – sm |
    # md | lg | xl, absent = md, the step below the page title. The HOST's
    # lever: the doctrine keeps display type scarce, so the builder leaves it
    # absent unless the person asks for bigger or smaller section titles.
    {"Section", :layout, [], ~w(anchor children eyebrow phase role spacing title title_size treatment)},
    # Grid is the ONE layout container that repeats: `data_source` + `template`
    # renders the template once per row into CELLS (List does the same into
    # full-width ROWS). It is the answer to "N composed cards side by side" —
    # the shape generators used to fake by hanging a data_source off a Card,
    # which renders one static copy and nulls every $item inside it.
    {"Grid", :layout, [],
     ~w(children columns gap mobile_columns data_source template iterator where sort empty)},
    {"Flex", :layout, [], ~w(align children direction gap justify scroll stack_mobile wrap)},
    # A tappable Card is a modal launcher like Button/Fab/Tile — _card reads
    # opens_modal/closes_modal off its OWN node. (Containers further down that
    # merely FORWARD the pair from a nested action spec — ListRow, DetailView,
    # StickyBar — correctly do NOT list it: there it belongs to the spec.)
    {"Card", :layout, [],
     ~w(children padding tone variant action_id action_payload opens_modal closes_modal)},
    {"Divider", :layout, [], ~w(spacing)},
    {"Modal", :layout, [], ~w(children id is_open size)},
    {"Spacer", :layout, [], ~w(size)},
    # PER-TEXT FONT (owner, Sep 20 2026): `font` on the three text components
    # the renderer honours it on. An exact Google Fonts family ("Pacifico") for
    # one piece of text, or one of the theme's ten pairing tokens, which
    # resolves to that pairing's display face on a Heading/Overline and its
    # body face on a Text. ABSENT MEANS INHERIT THE PAGE'S FONT, which is what
    # almost every node should do — see the doctrine's restraint rule and
    # FontFamilyValidator's cap.
    #
    # Markdown deliberately has none: it renders a block of mixed styles from
    # one string, so a single face over the whole of it is not a thing a host
    # would ask for.
    {"Heading", :text, [], ~w(align content display font level tone)},
    {"Text", :text, [], ~w(align content font size tone weight)},
    {"Markdown", :text, [], ~w(content)},
    {"Overline", :text, [], ~w(align content font size tone)},
    # "bind" is the SELF-SAVE form: a durable "$state.<path>" whose owner-gated
    # update_state AstRepair synthesizes (synthesize_editinline_saves), which
    # also mirrors bind -> value so the field still displays. "roles":["owner"]
    # keeps that synthesized gate the owner's; by default any host may save.
    # action_payload is honored as an alias for payload (the universal
    # spelling; models author it constantly and it used to be silently dead).
    # "align" (Sep 23 2026): every shell's hero centres its label and date and
    # carries its title and pitch as EditInlines, which had no align – so a
    # centred column stretched them and they read left, and all 52 heroes that
    # centre their text drew one block in two alignments (the create walk).
    {"EditInline", :text, ~w(value),
     ~w(action_id action_payload align bind field multiline payload placeholder roles size variant)},
    # SIZING (owner, Sep 22 2026): "width" is a share of the column (small |
    # medium | large; absent = the full column) and "align" places a narrower
    # picture (start | center | end). "src_dark" is the version of the
    # picture for a DARK page — a logo drawn for one background — and, when a
    # node carries it, the renderer sets whichever version is missing on a
    # plate so a black wordmark never vanishes into a dark page.
    {"Image", :media, [], ~w(src src_dark query kind seed alt aspect fit radius width align)},
    {"Icon", :media, [], ~w(name size tone)},
    {"Avatar", :media, [], ~w(fallback size src tone)},
    {"ImageViewer", :media, ~w(src), ~w(height)},
    {"PdfViewer", :media, ~w(src), ~w(height title)},
    {"FileInput", :media, [], ~w(bind accept label import_to import_mode)},
    {"BarcodeScanner", :inputs, [], ~w(bind action_id height)},
    {"SignaturePad", :inputs, ~w(bind), ~w(height)},
    {"Map", :media, ~w(markers), ~w(action_id height style tone preset)},
    # opens_modal/closes_modal are the zero-plumbing modal triggers: name a
    # Modal's id and the renderer wires open/close with no $local flag.
    {"Button", :action, ~w(label),
     ~w(action_id action_payload agent_interaction confirm disabled disabled_when disabled_when_empty requires full_width align icon size variant own_only own_field opens_modal closes_modal navigate_to)},
    {"Link", :action, [], ~w(action_id label)},
    # Phase-0 payments: opens the OWNER's own payment link (default binding
    # "$state.payment_link") with amount/note embedded where the provider's
    # URL format supports it. Owners get an inline set-up card until the link
    # is pasted; customers see nothing until then. See GETTING PAID doctrine.
    {"PayButton", :action, [], ~w(link amount note label currency full_width preset)},
    {"Accordion", :action, [], ~w(bind children default_open title toggle_action collapse_on_action)},
    {"TextInput", :inputs, ~w(bind),
     ~w(error error_message helper placeholder rows size variant multiline
        required min max min_length max_length pattern email write_action)},
    {"SearchInput", :inputs, ~w(bind),
     ~w(error error_message helper placeholder rows size variant
        required min max min_length max_length pattern email write_action)},
    {"NumberInput", :inputs, ~w(bind),
     ~w(error error_message helper placeholder rows size variant
        required min max min_length max_length pattern email write_action)},
    {"TextArea", :inputs, ~w(bind),
     ~w(error error_message helper placeholder rows size variant
        required min max min_length max_length pattern email write_action)},
    {"Checkbox", :inputs, ~w(bind), ~w(label tone write_action)},
    {"Toggle", :inputs, ~w(bind), ~w(label tone write_action)},
    {"Select", :inputs, ~w(bind),
     ~w(action_id all_option option_label option_value options options_source placeholder variant write_action)},
    {"RadioGroup", :inputs, ~w(bind),
     ~w(label option_label option_value options options_source tone write_action)},
    {"MultiSelect", :inputs, ~w(bind),
     ~w(label option_label option_value options options_source tone write_action)},
    {"Slider", :inputs, ~w(bind), ~w(max min tone write_action)},
    {"CustomFields", :inputs, [], ~w(action_id data_source fields record_id values)},
    {"Stepper", :inputs, ~w(bind), ~w(label max min step tone write_action)},
    # Counter is Stepper's ROW-SCOPED twin. Stepper takes `bind` and can only
    # write a named $state/$local key; Counter READS any path (including
    # "$item.life") and FIRES an action, so the number it moves can live on a
    # record. Use it for every per-row tally — life, score, reps, stock, points
    # — instead of hand-building Flex + Button + Stat + Button.
    {"Counter", :inputs, ~w(value action_id),
     ~w(action_payload label max min size step steps tone)},
    # Matrix is a value per PAIR of records (row × column), backed by a FLAT
    # array of {row_key, col_key, value_field} records. Commander damage,
    # head-to-head, ratings between members. NOT for derived pair results —
    # "who owes whom" from a ledger of expenses is Settlement, which computes
    # net balances and the minimal transfer set for you.
    {"Matrix", :data, ~w(rows_source),
     ~w(action_id action_payload col_id_field col_key col_label_field cols_source
        corner_label empty highlight_at id_field label_field max min row_id_field
        row_key row_label_field row_total self step steps tone value_field values_source)},
    {"DatePicker", :inputs, ~w(bind), ~w(placeholder mode minute_interval min_time max_time write_action)},
    {"Rating", :inputs, ~w(bind), ~w(max readonly tone value write_action)},
    {"SegmentedControl", :inputs, ~w(bind),
     ~w(action_id all_option option_label option_value options options_source write_action)},
    # searchable/filter/paginate are RENDERER-OWNED data controls (view state,
    # never synced): searchable:true = substring search box; filter:{"key":x}
    # = chips derived from the data; paginate:N = a pager. Prefer these over a
    # SearchInput + $local + derived array_filter when nothing else needs to
    # read the query/filter.
    # where/sort are the AUTHOR's row shaping (see @row_shaping in the prompt
     # header); searchable/filter are the VIEWER's. They compose.
    {"List", :data, ~w(template),
     ~w(data_source where sort collection manage direction empty gap iterator swipe_action reorder_action searchable filter paginate editable variant identity group_by keep_on_no)},
    # data_source is NOT required: it is half of an @either_or with "collection"
    # (see below), exactly as on List — a managed Table gets its rows from
    # ManagedListRepair's synthesized "$state.<collection>". Leaving it in the
    # REQUIRED tuple while RequiredPropsValidator stopped demanding it is what
    # CapabilityParityTest exists to catch, and did.
    {"Table", :data, ~w(columns),
     ~w(data_source where sort collection manage bulk_actions columns_source edit_action_id empty fields_editable filterable row_action_id selectable sortable total_row variant searchable paginate identity)},
    {"MediaRow", :data, [], ~w(action_id action_payload eyebrow image meta thumb_size title)},
    # title accepts a STRING or ONE inline component node — the rename-in-row
    # pattern (an EditInline as the title so a roster row edits in place). The
    # renderer mounts a node title through the ordinary child path (full row
    # $item scoping + action wiring); anything else stays a scalar slot.
    # BADGES: when "badge_when" is declared it gates BOTH the trailing_badge
    # pill and the badge_icon mark for that row ({trailing_badge: "Solved",
    # badge_when: "$item.won"} shows the pill only on won rows); without
    # badge_when the pill is unconditional. badge_icon defaults to "crown".
    {"ListRow", :data, ~w(title),
     ~w(subtitle meta icon image trailing progress tone action_id action_payload
        stripe checkable checked check_action trailing_image trailing_badge
        badge_when badge_icon actions disabled_when navigate_to)},
    {"Match", :data, ~w(value cases), ~w(default)},
    {"MemberPicker", :inputs, [], ~w(bind placeholder action_id)},
    {"PlaceInput", :inputs, ~w(bind), ~w(placeholder action_id value_field write_action)},
    {"StatCard", :data, [], ~w(icon title tone trend trend_tone value variant sparkline source from where sum)},
    {"StatRow", :data, ~w(items), ~w(gap)},
    # StatCluster: the whole dashboard KPI header as ONE card — a responsive row
    # of FLAT stat cells split by hairline dividers, plus an OPTIONAL trailing
    # gauge. Each stat is a full StatCard superset: {label, value?,
    # source?/where?/sum? (inline count like StatCard), tone?, icon?, caption?
    # (small context line under the value), trend?, trend_tone?, sparkline? (a
    # per-stat mini trend list)}. "gauge" is a Gauge spec
    # ({value, label, min, max, unit, tone}). Cells wrap 2-up on phones; the
    # gauge sits beside on wide, below on narrow. THE KPI-strip-in-a-card —
    # prefer over a Grid of separate StatCards + a Gauge Card (which scatters
    # into loose tiles and stacks full-width on phones).
    {"StatCluster", :data, ~w(stats), ~w(gauge title variant gap)},
    # ONE chart component, many views. "variant" is the STARTING view, not the
    # only one: the renderer puts a spreadsheet-style view switcher on every
    # Chart and offers every view the data can honestly support (part-to-whole
    # is withheld from negative or >12-category data; scatter needs x/y). The
    # viewer's choice is renderer-ephemeral — no path, never synced, unreadable
    # from the AST — so there is nothing to declare and nothing to wire.
    # INLINE AGGREGATION is the preferred spelling — see @series_props. It
    # replaced 44 single-use derived keys across the shipped corpus, each one a
    # stringly-typed bind that rendered BLANK, with no error anywhere, the
    # moment it was renamed or an edit dropped it.
    {"Chart", :data, [],
     ~w(data_source source where group_by bucket date_field sum avg max min
        labels sort limit
        action_id empty height series title tone variant stacked target target_label)},
    {"KeyValue", :data, [], ~w(items)},
    {"EmptyState", :data, [], ~w(empty_when icon subtitle title)},
    {"Stat", :data, [], ~w(caption delta label value)},
    # Timeline names its row fields like Agenda: "title"/"subtitle" are FIELD
    # names, "time_field" the row's date or clock (MANUAL-LIFECYCLE-AUDIT F88).
    {"Timeline", :data, [], ~w(data_source where sort title subtitle time_field)},
    {"DefinitionList", :data, [], ~w(items tone tone_map tone_source)},
    # remove_action turns the chip into a removable token (adds a × that fires it).
    # "icon" (a known glyph, e.g. plus) and "selected" (a truthy path for the
    # filled/active look) are read by the renderer and taught by the doctrine;
    # they were missing from this row (template sweep, Sep 2026).
    {"Chip", :data, [], ~w(action_id action_payload label remove_action icon selected tone)},
    {"ChipGroup", :data, [], ~w(children items placeholder tone)},
    # StatusToggle: a one-tap status switcher — segmented pills over "options"
    # ({value, label, tone} maps or bare strings), the current one highlighted
    # by "value" (bind it to the record's status field). Tapping fires
    # action_id with {...action_payload, value: <tapped>} — wire an
    # array_update/collection_set_field on it. THE control for status fields
    # (open/closed, todo/doing/done); don't hand-build it from Buttons.
    {"StatusToggle", :inputs, [], ~w(options value action_id action_payload tone)},
    # StatusButton: the SINGLE-ROW status advancer — a toned badge showing the
    # current state that, when tapped, advances to the next one. "states" is the
    # closed machine: [{value, label, tone, next?}] (omitted next = the following
    # state in declared order; last = terminal, renders as a static badge).
    # Bind "value" to the record's status field and pass the row as
    # action_payload; the tap fires action_id with {...action_payload,
    # value: <next>} — wire ONE array_update / collection_set_field to it.
    # Use inside a List/Table row where StatusFlow (the whole-pipeline node) is
    # too much. This kills the dangerous dual write (status:"ready" AND a
    # parallel ready:true boolean): there is exactly ONE status field. "states"
    # is what makes it render (the renderer accepts "options" as an alias and
    # draws NOTHING if both are absent) — declared optional here for the same
    # reason as ReactionBar: two spellings feed it, so hard-requiring one would
    # reject a working build.
    {"StatusButton", :inputs, [], ~w(states options value action_id action_payload)},
    # StatusFlow: the whole STATUS PIPELINE over a collection in ONE node —
    # per-stage count strip, renderer-owned filter chips, and the rows each
    # with a toned stage badge + an advance button that walks the stages IN
    # ORDER. "stages" is the closed vocabulary: [{value, label, tone, next?}]
    # (or bare strings; omitted next = the following stage; last = terminal).
    # status_field defaults to "status". Advancing fires advance_action with
    # {id, value: <next>, from: <current>, at_field: "<next>_at"} — wire ONE
    # action for every transition (see the STATUS PIPELINE pattern: a
    # sequence of collection_update on status + collection_set_field stamping
    # $action_payload.at_field to $now). Terminal moves auto-confirm. Advance
    # buttons show per advance_visible_to (owner|members|all; default owner).
    # Optional "template" renders each row like a List row ($item); omitted =
    # a built-in title + badge row. NEVER hand-build this from per-stage
    # actions, operator gates, or a parallel boolean per stage.
    {"StatusFlow", :data, ~w(data_source stages),
     ~w(status_field advance_action advance_visible_to template iterator title
        title_field subtitle_field empty show_counts)},
    # OpenSign: the OPEN/CLOSED mechanic in ONE node over one well-named
    # $state boolean ("taking_orders", "accepting_bookings") — bind is the
    # BARE key. Renders the toned OPEN/CLOSED badge, a warning banner with
    # closed_message for visitors while closed, and (owner only) the
    # Pause/Resume toggle — closing asks confirm. The write is the platform's
    # owner-gated field path: NEVER wire open/close actions or inputs. Gate
    # order/booking/request sections "visible_when" the same boolean; closed
    # ≠ dead — read-only content (menu, info, Reviews) stays, and a Waitlist
    # pairs well where scarcity fits.
    {"OpenSign", :data, ~w(bind),
     ~w(open_label closed_label closed_message title confirm)},
    # CategoryField: a category input + its live chip cloud in one node —
    # renders a Select bound to "bind" (options from "items") above a
    # ChipGroup of the same items. For pick-or-browse category UX in forms.
    {"CategoryField", :inputs, [], ~w(items bind label placeholder tone)},
    {"Steps", :data, [], ~w(current steps)},
    {"Gauge", :data, ~w(value), ~w(label max min size tone unit)},
    {"Kanban", :data, ~w(data_source columns group_key template), ~w(where sort action_id)},
    {"Calendar", :data, ~w(data_source), ~w(where sort action_id date_field subtitle title variant)},
    # "align" (Sep 23 2026), for the same reason EditInline gained it: every
    # shell's centred hero ended on a countdown pinned left.
    {"Countdown", :data, ~w(to), ~w(align label tone preset)},
    {"Quiz", :data, ~w(data_source), ~w(bind)},
    # GAME MECHANICS — components that OWN a whole game's move logic in the
    # renderer (the Quiz precedent applied to classic games). Mechanics,
    # boards, and animation are renderer-owned and deliberately unaddressable
    # from the AST; ONLY outcomes cross the boundary — action_id fires the
    # pinned payload (see @action_payloads) when a round finishes, bind
    # mirrors the headline number/flag into $local/$state. NEVER hand-build
    # these from Grid + Match + llm_prompt: a hand-rolled move engine is the
    # most common way a game ships broken (build 133 shipped "2048" on a
    # rate-limited llm_prompt move engine — one wrong, token-billed,
    # seconds-latency model call per arrow tap).
    #   SlideMergeGrid  2048-family slide-and-merge board. size 3-6 (default
    #                   4), win_value default 2048. Swipe + arrow keys.
    #   WordGuess       Wordle/hangman family. "word" is the TARGET and is
    #                   bindable — "$state.daily_word" refreshed by a
    #                   scheduled llm_prompt is the daily-puzzle recipe. No
    #                   dictionary: any letters of the right length count.
    #   MemoryGrid      pair matching. data_source rows ({id, emoji|image|
    #                   label}) skin the deck; without one, a built-in set.
    #   DiceRoller      N dice, M sides; allow_hold for Yahtzee-family holds.
    #   CardDeck        shuffle/draw. data_source rows make custom decks
    #                   (prompt decks, tarot, flashcards); without one, the
    #                   standard 52. count = cards per draw.
    #   MULTIPLAYER SHAPES: in an own_devices or open_guests app, each device
    #   runs its OWN board — competition is the shared results array + a
    #   leaderboard, with rows stamped $context.caller_name (logging by someone
    #   who came by the link needs "open_to":"everyone" on the log action). TicTacToe and
    #   ConnectFour additionally take an optional "bind" to a $state key: with
    #   it, the BOARD ITSELF is shared — two members play one game from their
    #   own phones (the component reads the bound game map, claims seats, and
    #   writes moves through the ordinary input path; spectators see it live).
    #   Without "bind" they are pass-and-play on one device like the rest.
    {"SlideMergeGrid", :data, [], ~w(size win_value title action_id bind)},
    {"WordGuess", :data, ~w(word), ~w(max_guesses keyboard action_id bind)},
    {"MemoryGrid", :data, [], ~w(data_source pairs columns action_id bind)},
    {"DiceRoller", :data, [], ~w(dice sides allow_hold label tone action_id bind)},
    {"CardDeck", :data, [], ~w(data_source count reshuffle title action_id bind)},
    {"TicTacToe", :data, [], ~w(bind x_label o_label action_id)},
    {"ConnectFour", :data, [], ~w(bind x_label o_label action_id)},
    {"Minesweeper", :data, [], ~w(rows cols mines action_id bind)},
    {"SlidingPuzzle", :data, [], ~w(size action_id bind)},
    {"Scoreboard", :data, ~w(data_source), ~w(action_id action_payload preset)},
    {"ReactionBar", :feedback, [], ~w(reactions set data_source post_id reactions_enabled toggle_action action_id action_payload)},
    # CommentThread: threaded comments over a comments collection, in ONE node.
    # Batteries-included — it owns its composer input, builds the reply tree by
    # parent_field, and renders own/owner delete affordances itself. Posting
    # fires action_id with {post_id, parent_id, body}; deleting fires
    # delete_action with the bare comment id. Wire those two to collection_insert
    # / collection_delete. post_id scopes the thread to one parent record (omit
    # to show every comment in the source). Field names default to
    # post_id/parent_id/name/body — override only if your records differ.
    # NEVER hand-build this from a List + TextInput + Button: the nesting, the
    # caller stamp and the delete gating are all renderer-owned here.
    {"CommentThread", :data, ~w(data_source),
     ~w(post_id post_field parent_field name_field body_field action_id
        delete_action placeholder)},
    {"ChatThread", :data, ~w(data_source), ~w(me)},
    {"Leaderboard", :data, [],
     ~w(data_source source where group_by label_by bucket date_field sum avg max min
        labels sort limit me empty identity value_format)},
    {"Poll", :data, ~w(data_source), ~w(action_id empty)},
    {"Sparkline", :data, [],
     ~w(data_source source where group_by bucket date_field sum avg max min
        labels sort limit height tone)},
    {"TickerStrip", :data, ~w(data_source), []},
    # Scannable QR of text/URL the APP itself owns (a menu URL, wifi join string,
    # ticket/coupon code). NOT for sharing the app — the platform Share button
    # already gives every build an external link + QR. Do not encode
    # $context.public_url here.
    {"QRCode", :data, ~w(data), ~w(size caption)},
    {"Funnel", :data, [],
     ~w(data_source source where group_by bucket date_field sum avg max min
        labels sort limit empty)},
    {"WeatherCard", :data, ~w(data_source), ~w(preset)},
    # AirQualityCard: the air_quality topic OBJECT in one node — big AQI +
    # category-toned badge + dominant/PM2.5/UV/pollen chips, built-in fetching
    # state. NEVER hand-build an AQI panel from the raw fields.
    {"AirQualityCard", :data, ~w(data_source), ~w(title empty preset)},
    # StandingsTable: the sports standings payload (mode:"standings") in one
    # node — rank, badge + team, P/GD/Pts, W-D-L form chips, zone-toned rank
    # stripe. "me" highlights a team. NEVER hand-build a standings Table with
    # hand-picked columns over the raw fields.
    {"StandingsTable", :data, ~w(data_source), ~w(title me empty limit)},
    # MarketCard: ONE symbol's markets-topic quote in one node — symbol/name,
    # big price, direction-toned change pill, market state, built-in fetching
    # state. Watchlist strip → TickerStrip; trend line → pair with a Sparkline
    # on the history fetch. NEVER hand-build a quote panel from the raw fields.
    {"MarketCard", :data, ~w(data_source), ~w(title empty)},
    {"LocalTime", :data, ~w(data_source), ~w(label format show_date tone)},
    {"Carousel", :layout, [], ~w(children data_source template iterator empty where sort)},
    {"Form", :inputs, ~w(fields), ~w(action_id submit_label values)},
    {"CollectionForm", :inputs, ~w(fields),
     ~w(submit_action title submit_label record reset_on_submit delete_action delete_label collection)},
    # FormCard: the $state-array twin of CollectionForm — declares its fields
    # once (each a `bind` to an author-named $local draft) and fires the whole
    # typed field map to ONE action (an array_add that owns id-gen, attribution,
    # clearing, toast, navigate). "submit" (aliases submit_action/action_id)
    # names that action. Prefer it over hand-rolled draft-inputs + array_push +
    # per-field clear.
    {"FormCard", :inputs, ~w(fields),
     ~w(submit submit_action action_id submit_label title reset_on_submit)},
    # ContactCapture: name + contact details for a viewer who is NOT signed in
    # (an RSVP, a quote request, a waitlist). Same fields-array contract as the
    # other form composites — the doctrine has taught it since day one, but it
    # had no registry entry, so the GENERATED prop table (which the prompt calls
    # the exhaustive list) never described it.
    # ContactCapture is BIND-ONLY: its fields write through their binds
    # (__input_update__) and a separate action reads the $local keys — the
    # renderer draws no submit button and fires no action. It carried
    # `submit submit_label action_id` here for a long time, which taught the
    # model (and let PayloadContractValidator bless) a submit flow that
    # silently never fired. The doctrine's worked example was always the
    # bind-reading shape; now the catalog agrees with it.
    {"ContactCapture", :inputs, ~w(fields), ~w(title)},
    # PageHeader: the standardized page HERO in one node — overline/eyebrow +
    # heading + supporting text + a trailing row of FULL buttons ("actions").
    # Replaces the hand-laid Band -> Overline+Heading+Text+buttons stack.
    {"PageHeader", :layout, [],
     ~w(overline eyebrow title subtitle text description actions back tone)},
    # CheckRow: the "mark done / ✓ done — undo" row as ONE node. A tappable row
    # with a checkbox reflecting "checked"; tapping fires action_id when
    # unchecked and reverse_action_id (alias undo_action_id) when checked.
    {"CheckRow", :data, ~w(checked action_id),
     ~w(reverse_action_id undo_action_id action_payload title subtitle trailing)},
    # AsyncContent: skeleton -> content -> empty tri-state around ONE async
    # target (source|data_source). Reuses the auto-pending signal the data
    # lists read, so authors stop hand-wiring a parallel "<x>_pending" flag.
    {"AsyncContent", :data, [],
     ~w(source data_source template children empty skeleton_rows)},
    {"Checklist", :data, ~w(data_source), ~w(where sort action_id keep_on_no)},
    # SlotPicker: static slots (data_source) OR a business-hours "generate"
    # spec the renderer expands from the clock (never-stale booking grids;
    # pairs with unique_by claims — see BOOKINGS doctrine).
    {"SlotPicker", :inputs, [],
     ~w(data_source generate booked_source booked_key action_id bind empty)},
    # SlotBoard: the whole booking/appointment board in ONE node, bound to a
    # slots array (each {id, label, available, ...booking fields}). Role-aware:
    # participants see open slots + a Book button (book_action fires with {id};
    # gate on $local inputs via "requires"), the owner sees ALL slots with the
    # booking's fields (booked_fields), "Free up" (free_action), "Delete"
    # (delete_action), and an inline add-opening row (add_action + add_bind).
    # "mode":"book"|"manage" forces a view; default auto by $context.is_owner.
    # Replaces the SlotPicker + book button + hand-built owner list combo.
    # DAYS-AND-SLOTS-PLAN §B8: `who_key` names the row field holding who
    # booked as an IDENTITY ($context.caller_id), `at_key` the row's time –
    # together they make a booking a commitment the platform reads
    # (`Claims.board_specs/1`): the desk's open slots, a reminder before it.
    # With who_key a participant also sees THEIR OWN bookings ("Yours"), and
    # `release_action` (own_only on who_key) is their "Cancel booking" for
    # that one slot (MANUAL-LIFECYCLE-AUDIT F30). `per_person` (with who_key)
    # is the host's limit on slots one person holds; absent = no limit (F31).
    {"SlotBoard", :data, [],
     ~w(data_source label_key available_key book_action free_action delete_action
        booked_action booked_action_label booked_fields add_action add_bind mode requires
        slot_icon who_key at_key release_action release_label per_person book_label
        going_only keep_on_no empty)},
    # AvailabilityGrid: the "when works for everyone" scheduling poll
    # (when2meet / Doodle) in ONE node. "days" are the columns; optional
    # "times" adds rows (day-only grids are a single strip of chips). Cells
    # shade by how many people marked them, the caller's own marks are
    # outlined, and the renderer surfaces the best slot ("Fri · 7pm — 4/5").
    # Tapping a cell fires mark_action when the caller has NOT marked it and
    # unmark_action when they have — each stays a one-step array op because
    # the payload carries a composite "mark_id" (slot|caller) to push/remove
    # by. Marks are rows {id, slot, name, member} in a $state array or
    # collection. NEVER hand-build an availability poll from Table/Grid +
    # per-cell Buttons — the toggle wiring is index-brittle and unshaded.
    {"AvailabilityGrid", :data, ~w(data_source days mark_action unmark_action),
     ~w(times total slot_field name_field member_field title empty slot_target identity)},
    # Bracket: a knockout tournament in ONE node. The renderer OWNS the
    # topology — round pairings, byes for a non-power-of-two field, and the
    # champion crown are all derived from "entrants" (seed order) plus the
    # decided results, never hand-laid. "results_source" binds the decided
    # matches ({match_id, winner, loser, pairing} rows); tapping an entrant in
    # an undecided match fires advance_action — wire it to a push into results
    # with "unique_by":"pairing" so two people deciding the same match at once
    # can't double-write (claim-if-free). A result decides its match only
    # for the two sides it was played between (MANUAL-LIFECYCLE-AUDIT F94: a
    # withdrawal made an old semifinal decide a new final). Omit advance_action for a
    # display-only bracket. NEVER hand-build a bracket from Grid/Cards.
    # "recorded_by" says who may tap a winner – "players" (default: the two
    # sides of that match, known by the user_id their entry row carries, and
    # the hosts), "anyone", or "hosts"; the server holds the same line.
    # "from_rsvp": true draws everyone (or every team) GOING first, then any
    # rows of entrants_source – the names a host adds on the night – so the
    # draw follows the RSVP: a Can't or a waitlisted guest is never in it.
    {"Bracket", :data, [],
     ~w(entrants entrants_source results_source advance_action round_labels title empty recorded_by from_rsvp)},
    # Cart: an order summary over a line-item array — image/emoji, name, unit
    # price, optional qty steppers (qty_field + increment_action/
    # decrement_action), per-line remove (remove_action), auto-computed total
    # (currency symbol inferred from the first price string), and a submit
    # button (action_id + submit_label). Field-name props default to
    # name/price/id/emoji. NEVER hand-build a cart from List + compute actions.
    # prices_from: the item list the checkout prices from ("$state.items");
    # each line then shows its item's current name and price, matched by the
    # line's item_field (default "item_id") – the price the order will charge.
    {"Cart", :data, [],
     ~w(data_source action_id name_field price_field qty_field id_field image_field
        emoji_field increment_action decrement_action remove_action submit_label
        total_label empty low_at prices_from item_field)},
    # Settlement: "who owes whom" over an expenses array + members list —
    # computes net balances and the minimal transfer set renderer-side. An
    # expense may carry "shares" ({name: weight}) or a split list; defaults to
    # an even split among members. amount_field/payer_field default to
    # amount/paid_by. NEVER hand-build settle-up math from derived keys.
    # IDENTITY: a member is matched by their id OR their display name, so
    # payer_field / split_among / shares keys / a settlement's from|to may hold
    # either. WRITE IDS — a name-keyed ledger detaches from its own history the
    # first time somebody is renamed, and the settle-up list then confidently
    # names the wrong payers. Names still resolve, both for existing ledgers and
    # for splits between people who have no member records at all.
    {"Settlement", :data, [],
     ~w(expenses_source members_source amount_field payer_field member_name_field
        member_id_field shares_field split_field currency empty settlements_source
        settle_action)},
    # Timer: no props = self-contained kitchen timer (Start/Pause/Reset,
    # ephemeral). "duration" (secs) counts down. "since" (a binding to a start
    # timestamp, e.g. "$local.walk_start") = STATE-DRIVEN stopwatch: the app's
    # actions stamp $now to start and date_diff to record; the widget just
    # ticks off that fact, client-side, no controls of its own. THE component
    # for "time my walk/run/session" — never build a live clock out of a
    # date_diff derived key (frozen between dispatches; see TIMING THINGS).
    {"Timer", :data, [], ~w(duration since label)},
    # Calculator OWNS its whole keypad state machine (entry, chained operators,
    # decimal guard, sign, percent, clear, divide-by-zero) renderer-side.
    # NEVER hand-build a calculator from Buttons + compute/dispatch actions.
    # Optional "bind" exposes the current numeric result at a $local key.
    {"Calculator", :inputs, [], ~w(bind)},
    # SpinWheel OWNS the spin animation; the landed option is the only output
    # (action_id fired with its value, and/or bind written). Options from
    # "options" (strings or {label,value}) or "options_source". variant:"bottle"
    # swaps the theatre — options ring a spinning bottle that lands pointed at
    # one (spin-the-bottle, "who goes next", truth-or-dare) — with the SAME
    # contract, so the two variants are interchangeable in logic.
    {"SpinWheel", :data, [],
     ~w(options options_source action_id bind size button_label empty variant)},
    # MapPicker: tap-to-pick a location; writes {lat, lon} to bind ($local).
    {"MapPicker", :inputs, ~w(bind), ~w(height style)},
    {"Wizard", :layout, [], ~w(children steps action_id)},
    # AudioPlayer: plays a HOSTED AUDIO FILE you already have the url for
    # (an uploaded mp3, a recorded clip). For "what I'm listening to" use
    # MediaCard instead — a Spotify/Apple/YouTube link is not an audio file and
    # will not play here.
    {"AudioPlayer", :media, [], ~w(src url title duration bind placeholder)},
    # MediaCard: the SONG/VIDEO SLOT. The owner pastes a Spotify, Apple Music,
    # YouTube, SoundCloud or Vimeo link (or just types a song name) and the
    # PLATFORM resolves it server-side into cover art, title, artist, a
    # playable preview and an open-out link. This is the "song of the moment" /
    # "must watch" primitive — never hand-build one out of Image + Text + Link.
    #   • "bind" — a $STATE key (bare name, e.g. "profile_song") holding the
    #     resolved reference. Declare it {} in state. Owner-fillable: the owner
    #     gets a paste/search flow, everyone else sees the placeholder.
    #     NEVER $local — the write goes through the owner-gated server path into
    #     SHARED state, so a $local bind splits write from read (AstRepair
    #     normalizes it, but do not rely on that).
    #   • "source":"now_playing" — instead follows the owner's CONNECTED Spotify
    #     live, with no bind and nothing to fill in. Gate it on
    #     $context.connected_spotify so a page whose owner hasn't connected
    #     shows something else.
    #   • "kind" narrows what a typed phrase means ("music" searches songs).
    {"MediaCard", :media, [], ~w(bind source kind title placeholder variant)},
    {"VoiceNote", :media, ~w(src), ~w(title duration)},
    {"VoiceRecorder", :inputs, ~w(action_id), ~w(label max_seconds)},
    {"VideoEmbed", :media, [],
     ~w(url src bind height placeholder poster title display label caption)},
    {"TagInput", :inputs, ~w(bind), ~w(placeholder write_action)},
    {"RangeSlider", :inputs, ~w(bind), ~w(max min step tone write_action)},
    {"TreeView", :data, ~w(data_source), ~w(action_id)},
    {"Heatmap", :data, ~w(data_source), []},
    {"Pagination", :nav, ~w(bind), ~w(total_pages)},
    {"Banner", :feedback, [],
     ~w(action_id action_label action_payload content dismissible icon title tone)},
    {"DateRangePicker", :inputs, ~w(bind), ~w(placeholder write_action)},
    {"CodeBlock", :text, [], ~w(content code language)},
    # tone: the renderer's _badge/_callout/_chip all call _resolveTone(node), and
    # the doctrine documents "tone" on all three in prose — but this table, which
    # tells the model unlisted keys are "silently ignored", omitted it. Same
    # defect class as the `empty` list: prose taught a prop the reference denied,
    # so a builder reading the reference drops a working one.
    {"Badge", :feedback, [], ~w(content tone variant)},
    {"Alert", :feedback, [], ~w(content tone variant)},
    # Inline numerator/denominator (same _statSource shape as StatCard): "source"
    # (+ optional "where"/"sum") counts or sums a list for the value; "of" (+
    # optional "of_where") does the same for the whole. Literal "value"/"max"
    # remain the simple form.
    {"ProgressBar", :feedback, [],
     ~w(max of of_where size source sum tone value where)},
    {"Spinner", :feedback, [], ~w(is_loading size tone)},
    {"Callout", :feedback, [], ~w(action_id action_label children content icon title tone)},
    {"Skeleton", :feedback, [], ~w(lines variant)},
    {"Tooltip", :feedback, [], ~w(message)},
    {"Breadcrumbs", :nav, [], ~w(items)},
    {"Sidebar", :nav, [], ~w(children items width)},
    {"NavBar", :nav, ~w(items), []},
    {"Drawer", :nav, [], ~w(children close_action open side title width)},
    {"Tabs", :nav, [], ~w(action_id active_tab children tabs)},
    {"TabPanel", :nav, [], ~w(children current_tab match_tab)},
    # TabView: tabs AND their content in one node ([{label, children}]) — the
    # renderer owns the selected tab per-client. The default for tabbed UIs.
    {"TabView", :nav, ~w(tabs), []},
    # DetailView: the canonical record-detail screen in one node (back
    # breadcrumb + eyebrow + heading + KeyValue fields + actions row).
    {"DetailView", :data, [], ~w(record eyebrow title back fields actions)},
    # SHOWCASE (valid anywhere):
    # Guestbook is one node (sign box + entries); signing is platform-handled —
    # never wire an action/input to it. Declare the collection's state key and
    # collection_query it in on_mount like any collection.
    {"Guestbook", :data, ~w(collection), ~w(data_source title placeholder limit empty preset)},
    # PhotoGallery: "bind" (a $state list of image urls) = owner-fillable grid;
    # "data_source" = read-only. Tap-to-zoom lightbox built in.
    {"PhotoGallery", :media, [], ~w(bind data_source columns placeholder)},
    # PhotoDrop (COMPONENT-CONTRACT-PLAN §5): THE PLATFORM'S PHOTO DROP as a
    # block – where guests put the photos and clips they took, with the host's
    # approval gate, hearts and "save all". Zero wiring: no bind, no
    # collection, no action. It opens on the day and stays open after; put it
    # in the Memories page's memories section. Header and footer slots
    # decorate the platform-owned controls, as with the RSVP.
    {"PhotoDrop", :media, [], ~w(title preset slots)},
    # Currently: the owner's "current obsessions" art wall — books/movies/tv/
    # music/games as REAL cover art, grouped by kind (Reading/Watching/…).
    # "bind" an owner-writable $state array declared [] — a $STATE key (bare
    # name, e.g. "currently"), NEVER $local: adds go through the owner-gated
    # server path into SHARED state, so a $local bind splits write from read
    # and the wall stays empty forever (AstRepair normalizes this, but do not
    # rely on it). bind is REQUIRED — the component renders nothing without
    # it. The owner's add flow (kind + title) resolves the art server-side,
    # so never wire actions or bake rows. Kinds with no entries simply don't
    # render — the sections ARE the data.
    {"Currently", :media, ~w(bind), ~w(empty)},
    # StickerWall: the modern guestbook — any visitor drops one emoji sticker
    # (identity stamped server-side, rate-guarded); they scatter as a collage.
    # Declare the collection + a collection_query in on_mount into the
    # data_source key. Zero actions to wire. `identity` is who sees who left
    # each sticker (hosts | everyone; omit it for everyone) – the platform
    # enforces it and tells the guest; the host changes it on the block.
    {"StickerWall", :data, [], ~w(collection data_source empty title identity preset)},
    # Reviews: the whole social-proof mechanic in ONE node — average + count
    # header (computed renderer-side: no derived_keys), the review cards
    # (stars, text, name · relative time), and a "Leave a review" composer
    # modal. Submitting is platform-handled (__review_submit__: identity
    # server-stamped, stars clamped, length capped, rate-guarded) — NEVER wire
    # an action, a typed-name input, or avg/count deriveds to it. The owner
    # removes any review (confirm + undo built in); visitors get a report
    # hook. Declare the collection's state key ([]) + a collection_query in
    # on_mount like any collection.
    {"Reviews", :data, ~w(collection), ~w(data_source title cta_label empty limit)},
    # Waitlist: the fully-booked fallback in ONE node. Visitors see a join
    # card (optional note input via note_label — "What service?"); joining is
    # platform-handled (__waitlist_join__: identity + customer_token
    # server-stamped, unique_by customer_token so a re-tap can never
    # duplicate). A joined visitor sees their live position + a Leave button;
    # the OWNER sees the numbered list in joining order with notes + a Done
    # remove per row (undo built in). Rows carry customer_token, so the
    # owner's "your spot opened" flow can notify_contact to_token. Show the
    # node when there's nothing left to book (hidden_when the open count —
    # zero is falsy). Declare the collection's state key ([]) + on_mount
    # collection_query. Zero actions to wire.
    {"Waitlist", :data, ~w(collection), ~w(data_source title note_label cta_label empty)},
    # DatePoll (events pivot, "tbd" pages): "which day works?" in ONE node —
    # candidate dates as tappable rows with live vote counts, the viewer's
    # own votes toggling, and (owner only) a "Lock in <date>" affordance that
    # upgrades the page's platform lifecycle to dated. Voting and lock-in are
    # platform-handled (__date_poll_vote__ / __date_poll_lock__: identity
    # server-stamped, one vote per person per date, lifecycle written through
    # the guarded platform path) — NEVER wire actions, vote-count deriveds,
    # or a lock button to it. "options" is the candidate list: ISO
    # "YYYY-MM-DD" strings, inline or a binding to a seeded $state array.
    # MULTIDAY-PLAN §5: an option may also be a RANGE, "YYYY-MM-DD/YYYY-MM-DD"
    # (first day/last day, inclusive, at most Build.max_span_days/0 days) —
    # "which weekend works?" — and locking one in makes a several-day event.
    # The accepted forms are @date_poll_option_forms, which the prompt line
    # (via @prop_shapes), DatePollValidator and the channel's vote and lock
    # all read through date_poll_option/1.
    # Declare the votes collection's state key ([]) + an on_mount
    # collection_query like any collection. Zero actions to wire.
    # "date_target" names ONE seeded top-level $state key the owner's lock-in
    # ALSO writes the locked ISO date into (the platform lifecycle is not
    # readable from generated logic, so this is how a tbd page lights up its
    # countdown / day-of sections after the date is decided). Seed it "" and
    # gate date-dependent sections visible_when that key.
    # "ranges": true (MULTIDAY-PLAN §5) says the candidates are runs of days
    # – the group picks a WEEKEND – so the host's "Edit dates" adds ranges
    # first. Candidates of either form vote and lock in without it.
    {"DatePoll", :data, ~w(collection options), ~w(data_source title empty date_target identity ranges preset slots)},
    # PlaceVote (owner, Sep 25 2026 – Autogenesis.PlaceVote): "where shall we
    # go?" in ONE node, the place's DatePoll. Guests put places up (a place
    # search) and vote – one pick each, changeable – and the HOST locks one
    # in, which writes the event's own venue through the platform (the change
    # notice, the calendar and the map follow). Every write is platform-
    # handled (__place_vote_*__: identity server-stamped, a guest on the link
    # gives a name and an email, as for a date vote) – NEVER wire actions,
    # vote-count deriveds or a lock button to it, and never build a place vote
    # from lists. Declare the collection's state key ([]) + an on_mount
    # collection_query like any collection. Gate everything place-dependent
    # on $context.event.venue.
    {"PlaceVote", :data, ~w(collection), ~w(data_source title empty identity preset slots)},
    # Rsvp (HOST-PLAN §1): the guest's answer in ONE node — Going / Maybe /
    # Can't, a plus-ones stepper, an optional note, the live counts and the
    # who's-going list. The RESPONSE IS A PLATFORM FACT: it lives on the
    # roster (server-owned identity), the platform closes answers at the
    # capacity / deadline the organizer declared, and HOSTS get close/open +
    # "answer for someone" controls — all handled through reserved
    # __rsvp_*__ intents. NEVER hand-roll going/maybe with array_upsert /
    # collection_upsert keyed on caller_id, never derive a headcount, never
    # wire actions to it: whenever an event has guests, lead with Rsvp.
    # Props: "title"; "options" narrows the answers (subset of
    # going/maybe/no; default all three); "plus_ones" false hides the
    # stepper (the organizer's declared cap still applies); "show_list"
    # false hides names (counts stay); "empty" for the nobody-yet line;
    # "layout" "compact" (EVENT-PAGE-PLAN §3) draws just the buttons and one
    # line – "12 going · See who's coming" opening the list – for an Rsvp
    # placed INSIDE the opening Band, where a guest first looks.
    # "headcount_target" names ONE seeded top-level $state number the
    # platform mirrors the going headcount into (the date_target pattern) —
    # so a page can gate "spots left" or a Waitlist visible_when on it
    # without reading the roster. Seed it 0. The OVERFLOW is platform-owned:
    # when the organizer's capacity is full the Rsvp offers the waitlist by
    # itself (join, place in line, hosts let people in) with nothing
    # declared. "waitlist" names a Waitlist collection (declared like any
    # Waitlist: state key [] + on_mount collection_query) only when the
    # page wants to READ the line — the platform then keeps it there.
    # Zero state or actions to wire either way. "needs_target" (CARE-PLAN
    # §1) names ONE seeded top-level $state MAP the platform mirrors the
    # guests' NEEDS COUNTS into ({"vegetarian": 2, "step_free": 1} — counts
    # only, never a name) — the same bridge as headcount_target, so a
    # potluck can plan around who's coming; the collecting itself happens
    # inside the Rsvp's Going step (never build a dietary input). Seed it {}.
    # "needs" (ROUNDS-PLAN §3) decides what the Going step ASKS: true (the
    # default — food and access), false (nothing: a book club at a flat, a
    # run), "dietary" (food only), "access" (the venue only). Ask about
    # food only when the event serves food; ask about access whenever
    # there is a venue guests travel to. The host list and the manager's
    # needs line follow the same switch.
    # "transport" (PHASE-PLAN §2) true adds ONE more question to the Going
    # step — how are you getting there: driving (and how many spare seats),
    # need a ride, making my own way. Stored on the RSVP row, never on the
    # profile (how someone gets to THIS event is a per-event fact). The
    # platform then reads it: the host's desk says "3 need a ride · 4 spare
    # seats" with a draft that posts the match into the chat, and a watcher
    # speaks up when nobody has offered. Declare it when guests travel to a
    # place — a trip, a day with a run of show, anything out of town. Do NOT
    # build a rides list, a pickup collection or a driver assignment
    # alongside it: a page where transport IS the event (a carpool) is a
    # different page and has its own claims list.
    # "for" (ROUNDS-PLAN, sessions): an event with several dated SESSIONS
    # under it — a run club's three runs a week, a rehearsal schedule, a
    # class series — puts an Rsvp inside each session's row with "for" bound
    # to the row's id ("$run.id"); the platform then keeps one answer per
    # person per session (identity, names, counts, host answer-for) and the
    # event's own Rsvp, capacity, needs and waitlist stay untouched. Pair it
    # with the "agenda" pointer so the platform reads the schedule. NEVER
    # hand-roll per-session attendance (a rsvps/attendance collection keyed
    # on caller_id + run id) — that is exactly this.
    # "asks" (ASKS-PLAN §1) is the general form of the two questions above:
    # up to six of the host's OWN questions, answered once per guest in the
    # same Going step and owned by the platform end to end — who has
    # answered, the chase, the tally, the host's roster column. Each is
    # {"key","label","kind"} where kind is choice (+"options"), yes_no,
    # number (+"max") or text; add "required": true to make it part of the
    # event being ready, "hidden": true to keep a question the page has
    # stopped asking, "answered_by": "host" for one the organizer fills in
    # and each guest sees (a race number, a table), plus "private": true
    # when the guest must not see it ("paid"). Declare it for anything the host must know PER PERSON
    # before the day — shirt size, which session, a song request, arrival
    # window, whether they want a shuttle seat. Do NOT build a form, a
    # collection and an action to collect a per-guest fact: those store a
    # row nobody can chase, and the manager cannot see who is missing.
    # Ask FEW: every question is one more thing between a guest and yes.
    # "days" (MULTIDAY-PLAN §4) true asks "Which days?" in the Going step of
    # an event that runs SEVERAL days (a trip, a festival weekend): a going
    # guest picks the days they are coming (all by default), the platform
    # keeps the answer as day numbers, and the host gets a per-day headcount
    # and a Days column in the guest list download. Ignored on a one-day
    # event. "days_label" rewords the heading ("Which nights are you in?").
    # Never build per-day RSVPs, a day checklist or a "coming Saturday?"
    # yes_no alongside it.
    # TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): "teams": 2..6 makes every going
    # answer one team – a team name and its teammates, named (the seats are
    # the people). A Bracket with "from_rsvp": true draws the going teams.
    {"Rsvp", :data, [],
     ~w(title options plus_ones show_list empty headcount_target needs_target transport_target mode_target asks_target sessions_target guests_target note_label waitlist needs transport asks guest_names for days days_label layout preset slots teams when_full)},
    # SeatingChart (SEAT-PLAN §2): tables with a capacity, and who is at
    # each one — a wedding's table plan, a dinner's seats, a coach's rows, a
    # workshop's benches. It draws the QUOTA CLAIM SHAPE the platform already
    # reads: "data_source" is the list of tables (each with an id, a name and
    # a number of seats), "fills_source" the list of taken seats, and
    # "key_field" the field on a seat naming its table. Declare the top-level
    # "claims" pointer over the SAME two lists and the organizer's desk, the
    # unclaimed count and the chase all come free — this block is the picture,
    # the pointer is the platform's reading of it.
    #   {"type":"SeatingChart","data_source":"$state.tables",
    #    "fills_source":"$state.seats","key_field":"table_id",
    #    "label_field":"name","capacity_field":"seats","who_field":"name",
    #    "claim_action":"take_seat","release_action":"leave_seat"}
    # A guest takes a seat through "claim_action" (an ordinary page action
    # that writes a seat row — the executor stamps who they are); the host
    # seats SOMEONE ELSE through the platform, with no action to write. Use it
    # whenever seats are assigned rather than counted — a headcount is the
    # Rsvp, and who brings what is a bring list.
    # A SEAT FOR EVERY HEAD (WALKS-37-40-PLAN §2): "qty_field" names the seat
    # row's field holding how many it seats – the claim action stamps
    # "party": "$context.caller_party", the pointer's via says "qty": "party",
    # and Marta +1 fills two chairs, on the chart, the desk and the "full"
    # check alike.
    {"SeatingChart", :data, ~w(data_source fills_source key_field),
     ~w(title empty label_field capacity_field who_field qty_field claim_action release_action keep_on_no)},
    # NextUp (ROUNDS-PLAN §1): the block a SERIES leads with — the next
    # occurrence as the platform knows it (the cadence's day, or the one the
    # host moved it to), a countdown to it, the declared time and place, the
    # cadence line, and — when the page declares "epochs" — the round line
    # ("Round 4 · resets the morning after") with the host's "Start next
    # round". Hosts get "Set the next one" inline (date / time / place),
    # written through the platform's guarded when/details paths; guests
    # see facts. NEVER store the next meeting's date or place in $state
    # (the platform owns them and every reminder, calendar file and rail
    # row reads them); bind $context.event.date / venue instead when a
    # page wants its own layout. Props: "title" (default "Next up");
    # "show_place" false hides the venue; "show_countdown" false drops the
    # countdown; "note" a bound line under the date (this round's
    # discussion prompt: "$state.meeting.prompt"); "empty" the line before
    # a date exists. Zero state or actions to wire.
    {"NextUp", :data, [], ~w(title show_place show_countdown note empty preset slots)},
    # SocialRow (Phase 3 profile primitive): the owner's socials/handles strip,
    # read from the PLATFORM PROFILE ($profile.owner.*) — never app state,
    # never inputs. "fields" narrows the registry (venmo cashapp instagram
    # twitter tiktok linkedin); omitted = all filled ones. Filled handles are
    # tappable link-out pills; unset ones show the OWNER an "Add your X" chip
    # (deep-links to profile settings) and render nothing for visitors. THE
    # component for host socials and tip/"pay me" strips. Zero state or
    # actions to wire.
    {"SocialRow", :data, [], ~w(fields show_labels align tone)},
    # AccountCard: the viewer's own account row on a settings screen (name +
    # avatar from the platform profile, plus one action). SettingsSectionValidator
    # INJECTS this node, so the platform was synthesizing a component the
    # registry did not define and required_props/1 answered [] for.
    {"AccountCard", :data, [], ~w(title subtitle action_label action_id)},
    # ProfileHeader: the host's identity hero; name/avatar default to the
    # owner's live platform identity ($context.owner_*).
    # Its look is its "preset" (COMPONENT-CONTRACT-PLAN §5: the seven layouts
    # became its presets; "layout" is the older spelling, read and repaired).
    # "status" (the owner's tap-to-set mood chip, freshness stamp at
    # <key>_updated_at) is RETIRED — see @retired_props: old events keep
    # drawing it, the builder is never offered it.
    {"ProfileHeader", :layout, [],
     ~w(layout preset name tagline status avatar background_image children)},
    # Collage: the owner's freeform deco layer — emoji stickers + photos at
    # stored fractional positions over a canvas. bind → a $state array of
    # {id,kind,value,x,y,size,rot}; declare it as [] in state. Owner adds /
    # drags / removes LIVE (no actions to wire); visitors see it static.
    {"Collage", :media, ~w(bind), ~w(height empty)},
    # QABox: "ask me anything" in one node. Visitors submit questions
    # (platform-mediated, rate-limited, identity-stamped); they stay pending
    # until the owner answers inline, and only answered ones show publicly.
    # Declare the collection under "collections"; zero actions to wire.
    # `identity` is who sees who asked (anonymous | hosts | everyone; omit it
    # for hosts). Set "anonymous" only when the event is about asking without
    # being known (a team AMA, feedback to a speaker) – the platform enforces
    # it, tells the asker, and the host changes it on the block.
    {"QABox", :data, [], ~w(collection data_source title placeholder empty identity preset)},
    # ENTERPRISE SHELL — the "feels like a real app" primitives.
    # HeroCard: a media cover card (image + scrim + overlaid badge/title/
    # subtitle/cta) that headlines a feed or rides in a Carousel. Tap → action_id.
    # Works with no image (tinted surface). Add arbitrary "children" for a fully
    # custom overlay.
    {"HeroCard", :layout, [],
     ~w(image background_image title subtitle badge eyebrow cta height scrim tone align action_id action_payload children)},
    # DayStrip: a horizontally scrolling row of selectable day/date cells with an
    # optional per-day progress mark. days:[{label,sublabel?,value?,progress?,
    # tone?}]. Writes the picked value to "bind" ($local) + fires action_id.
    {"DayStrip", :inputs, ~w(days), ~w(bind action_id action_payload)},
    # ActivityRings: concentric progress rings (goals/quotas/budget). outer→inner
    # rings:[{value,max?,tone?}], optional center_value/center_label.
    {"ActivityRings", :data, ~w(rings),
     ~w(size stroke gap center_value center_label center_image)},
    # CounterRing: a big tappable radial counter (reps/servings/tally). Tap to
    # add "step", long-press/− to subtract; bounded by min/max. Writes "bind"
    # ($local) or fires action_id with {value}. "max" makes the ring a goal.
    {"CounterRing", :inputs, [],
     ~w(bind value action_id action_payload min max step size tone unit label buttons)},
    # IntervalTimer: work/rest/rounds countdown (HIIT, tabata, pomodoro, steeping,
    # meditation). Fires action_id ONCE when all rounds finish. Ephemeral tick.
    {"IntervalTimer", :data, [],
     ~w(work rest rounds work_tone rest_tone done_label action_id action_payload)},
    # StickyBar: a bottom action bar PINNED to the viewport (never scrolls away) —
    # primary CTA, running total + checkout, wizard Next. children laid out in a
    # row (layout:"row"|"column"). Declare it as a direct child of the screen Page.
    {"StickyBar", :layout, ~w(children), ~w(layout)},
    # Fab: a floating action button PINNED bottom-right (add/new/compose). "label"
    # makes it an extended FAB. Fires action_id. Direct child of the screen Page.
    # opens_modal/closes_modal work here exactly as on Button — a Fab is the
    # CANONICAL launcher for a log/add Modal, so it must advertise them. They
    # were missing for as long as this row existed while the renderer's _fab
    # supported them, so the model had no way to learn the pairing: it invented
    # an "open_log_modal" action instead, failed the reference check, and burned
    # fix_code round-trips rediscovering a prop the catalog should have shown it.
    {"Fab", :action, [],
     ~w(icon label tone action_id action_payload opens_modal closes_modal)},
    # COLLABORATIVE / HUB — people and multi-section apps.
    # AvatarGroup: a cluster of member avatars. DISPLAY = overlapping stack with
    # "+N" (attendees/assignees); SELECTABLE (set "bind") = a member-filter row
    # (All · person …) that writes $local + fires action_id. avatars:[{src?/image?,
    # label?/name?, value?, tone?}] — src is a photo url OR an emoji/icon glyph.
    {"AvatarGroup", :data, ~w(avatars),
     ~w(size max overlap bind action_id action_payload all_label all_icon)},
    # Tile: a tappable dashboard tile (icon + title + subtitle + badge). Taps
    # NAVIGATE to "screen" (zero-wiring) or fire action_id. The bento/hub atom.
    {"Tile", :action, ~w(title),
     ~w(icon subtitle badge tone screen action_id action_payload opens_modal closes_modal)},
    # Agenda: a schedule grouped by DAY (date headers + time gutter + per-entry
    # media/tone cards). The "what's coming up"/itinerary/meal-plan view. items
    # [{date,time?,title,subtitle?,image?,tone?}]; tap fires action_id with the row.
    # ITINERARIES: one datetime field is enough — date_field AND time_field
    # may name the same "at"/"date" column (the gutter shows its clock); "tone"
    # names a row field and tone_map turns its values into tones.
    # day_starts_at: the hour a DAY begins for this schedule (0-12, default 0).
    # A night out running 19:30 to 01:00 is one night and two calendar dates;
    # with 4, everything before 04:00 files under the night before. Mirrors the
    # `agenda` POINTER's field of the same name — declare both and they must
    # agree (a corpus test pins it), the same way SeatingChart mirrors claims.
    {"Agenda", :data, ~w(data_source),
     ~w(where sort date_field time_field title subtitle image tone tone_map action_id empty
        day_starts_at)},
    # PeriodSelector: a compact ‹ label › stepper for a time window (month/week/
    # sprint). Buttons fire prev_action/next_action (or action_id with direction).
    {"PeriodSelector", :nav, [],
     ~w(label icon prev_action next_action action_id action_payload)},
    # ENTERPRISE CHROME — menus, filters, headers, split panes, files.
    # Menu: an overflow/dropdown action menu. Kebab (⋮) trigger by default, or a
    # labeled pill. items:[{label,icon?,action_id,action_payload?,tone?}].
    {"Menu", :action, ~w(items), ~w(label icon)},
    # Toolbar: a per-screen header (leading icon + title/subtitle + trailing
    # action icons + an optional overflow menu).
    {"Toolbar", :nav, [], ~w(title subtitle leading actions menu)},
    # FilterBar: a scrollable row of facet dropdowns; each writes its value to a
    # $local key (+ optional action) to drive a derived filter. filters:[{bind,
    # label?, options:[{value,label}], action_id?}].
    {"FilterBar", :nav, ~w(filters), []},
    # SplitView: responsive master/detail — side-by-side on wide, stacked with a
    # Back on narrow (driven by a selection "bind"). {master, detail, bind?,
    # master_width?}.
    {"SplitView", :layout, [], ~w(master detail bind master_width)},
    # AttachmentList: uploaded files (type icon + name + size); tap fires action_id
    # (wire open_url), optional remove_action. data_source:[{name,url?,size?,type?}].
    {"AttachmentList", :data, ~w(data_source),
     ~w(action_id remove_action empty)}
  ]

  @group_labels [
    layout: "LAYOUT — structure & bands",
    text: "TEXT & HEADINGS",
    media: "MEDIA & FILES",
    action: "ACTIONS (buttons/links)",
    inputs: "FORM INPUTS (drafts bind to $local)",
    data: "DATA DISPLAY & VIZ",
    feedback: "FEEDBACK & STATE",
    nav: "NAVIGATION & SHELL"
  ]

  @doc "All component names known to this reference."
  def component_names, do: Enum.map(@components, fn {n, _, _, _} -> n end)

  # A FONT ON ANY BLOCK THAT SHOWS TEXT (LLM-CALLS-PLAN E, owner Sep 26 2026:
  # "every text-bearing component gets the font option"). Named by what is
  # LEFT OUT, because nearly everything shows words somewhere – a stat's
  # number, a list's rows, a card's title – and these are the blocks that show
  # none of their own: pictures, lines, space, a map, a slider, a spinner.
  #
  # Heading, Text and Overline set the font on their own words. Every other
  # block sets its HEADLINE face – its titles and big numbers – and a
  # container (a Section, a Card, a Band) sets it for the headings inside it;
  # the small print keeps the page's body font. The renderer does it once for
  # all of them (`TokenScope` around the block, as a block's own colour is),
  # and the host's style sheet offers the font on exactly these blocks
  # (`kNoFontBlocks` in the app, held to this list by a parity test).
  @no_font_blocks ~w(Page Divider Spacer Image Avatar AvatarGroup ImageViewer BarcodeScanner
                     SignaturePad Map MapPicker Slider RangeSlider Spinner Skeleton Sparkline
                     Icon QRCode VideoEmbed Collage ActivityRings Carousel Heatmap)

  @doc "Does this block take a `font`? Every block that shows text."
  def font_block?(type) when is_binary(type), do: type not in @no_font_blocks
  def font_block?(_), do: false

  @doc "The blocks that show no text of their own, so take no `font`."
  def no_font_blocks, do: @no_font_blocks

  @doc "Required props for a component."
  def required_props(name) do
    case Enum.find(@components, fn {n, _, _, _} -> n == name end) do
      {_, _, req, _} -> req
      _ -> []
    end
  end

  @doc """
  The raw table: `[{name, group, required_props, optional_props}]`. Exposed so
  the parity test can check an either-or rule names props the component
  actually declares — a rule naming a typo'd prop can never be satisfied.
  """
  def components, do: @components

  @doc "Every prop a component declares, required and optional."
  def props(name) do
    case Enum.find(@components, fn {n, _, _, _} -> n == name end) do
      {_, _, req, opt} -> req ++ opt
      _ -> []
    end
  end

  # RETIRED from the TAUGHT index. Still in @components so the validators,
  # parity test and renderer keep accepting old builds; only the builder stops
  # hearing about them.
  # Breadcrumbs (Sep 2026): a breadcrumb communicates DEPTH IN A HIERARCHY. An
  # event is one page with a couple of flat sub-screens, so a trail's whole
  # information content is "you are not on home" — which PageHeader.back says in
  # one word, with one tap target, and with a platform-guaranteed exit. The shape
  # that earns a trail is a nested browse (category -> subcategory -> item),
  # i.e. a catalog, not an occasion. Retired only AFTER the two things that
  # taught it were changed: AstMacros.form_screen and momentum-habits' add
  # screen, both now PageHeader. It stays in @components, so old builds that
  # carry one still render, validate and repair.
  # Batch 1 of CATALOG-PLAN §1, Sep 2026 — chrome and layout whose doctrine
  # entry was ALL the prompt said about them, so retiring is a clean deletion:
  # Spinner (whose worked example June already took, leaving nothing), Drawer,
  # Tooltip, Pagination, PeriodSelector, FilterBar, SplitView and Wizard. Each
  # entry came out of ai.ex in the same commit — an index line removed while the
  # prose still routes to the component is the worst of both halves.
  # Batch 2, Sep 2026 — pre-pivot / ops components whose doctrine entry was
  # again ALL the prompt said about them (plus, for MarketCard/TickerStrip and
  # PdfViewer, one or two cross-references removed in the same commit).
  # NEITHER PdfViewer NOR SignaturePad is retired — her call, and the reasoning
  # is that an OFFICIAL event is a real occasion shape: a waiver you sign to
  # attend, a permit, a venue contract. A component the builder is never offered
  # is a page it can never build, so retiring these would quietly remove a class
  # of event rather than tidy the menu. PdfViewer independently could not be
  # retired anyway: build_user_content's PDF-ATTACHMENT block instructs the
  # model outright to "use a PdfViewer component with the PDF's hosted URL", and
  # a platform that ROUTES TO a component on a live path must also teach its
  # props.
  # NavBar joined Sep 24 2026 (COMPONENT-CONTRACT-PLAN §3): an event is a
  # page, never an app with a tab bar, so the builder is not offered one.
  @retired_from_index ~w(Breadcrumbs NavBar
                         Spinner Drawer Tooltip Pagination PeriodSelector
                         FilterBar SplitView Wizard
                         TreeView Heatmap BarcodeScanner
                         CodeBlock DetailView MarketCard TickerStrip
                         Grid CustomFields)

  # RoleManager was retired here in Sep 2026 and DELETED on Sep 16 2026 with the
  # rest of the custom-role engine (the owner: custom roles are clutter; owner,
  # co-host and guest are the platform's, and there are no old events to keep
  # rendering). Not a component any more, so not in @components either.

  @doc "Components kept for old builds but no longer listed to the builder."
  def retired_from_index, do: @retired_from_index

  # PROPS retired the same way, per component: still in @components (so old
  # builds render, validate and repair) and dropped from the generated index.
  # ProfileHeader "status" – the owner's mood picker, a My Page idea that has no
  # place on an event (owner, Sep 16 2026).
  # Rsvp "layout" became "preset" (COMPONENT-CONTRACT-PLAN §4), and so did
  # ProfileHeader's (§5); PropEnumRepair turns one into the other.
  # Section "phase" told the platform when to fold or lead a section, which
  # it no longer does (COMPONENT-CONTRACT-PLAN §2): a block's pages are its
  # `placement`.
  @retired_props %{"ProfileHeader" => ~w(status layout), "Rsvp" => ~w(layout), "Section" => ~w(phase)}

  @doc "Props kept for old builds but no longer listed to the builder."
  def retired_props, do: @retired_props

  @doc """
  Components that honor an `"empty"` prop, derived from @components so the
  doctrine cannot drift from the renderer.

  It had drifted, in both directions. The hand-typed list named 22 components:
  three of them ignore the key entirely (Scoreboard, Timeline, SlotBoard —
  this docstring named Poll as a fourth and was wrong, the renderer honors it),
  and it omitted 14 that honor it — Rsvp, DatePoll, NextUp, Settlement,
  SeatingChart, StickerWall, Collage, Bracket among them, i.e. most of the
  post-pivot event primitives. An unhonored prop is ignored in SILENCE, so the
  rule whose whole purpose is preventing a blank surface was producing one, and
  the builder was told the event primitives could not carry an empty state.
  Same argument as @formatter_names: interpolate, never retype.
  """
  def empty_capable do
    @components
    |> Enum.filter(fn {n, _, req, opt} ->
      "empty" in (req ++ opt) and n not in @retired_from_index
    end)
    |> Enum.map(fn {n, _, _, _} -> n end)
    |> Enum.sort()
  end

  @doc """
  The generated capability block injected into the cached prompt catalog.
  Compact on purpose: one line per component, required props marked, every
  optional prop the renderer reads listed so the model can reach all of them.
  """
  def reference_block do
    by_group =
      @components
      |> Enum.reject(fn {n, _, _, _} -> n in @retired_from_index end)
      |> Enum.map(fn {n, g, req, opt} ->
        {n, g, req, opt -- Map.get(@retired_props, n, [])}
      end)
      |> Enum.group_by(fn {_, g, _, _} -> g end)

    sections =
      for {group, label} <- @group_labels do
        rows =
          (by_group[group] || [])
          |> Enum.sort_by(fn {n, _, _, _} -> n end)
          |> Enum.map(&component_line/1)
          |> Enum.join("\n")

        "[#{label}]\n#{rows}"
      end
      |> Enum.join("\n\n")

    """
    ====================================================================
    GENERATED COMPONENT PROP REFERENCE — every prop the renderer reads
    ====================================================================
    This list is generated from the renderer itself, so it is exhaustive and
    current: the keys after each component are the ONLY props it honors; any
    other key is silently ignored. Props in <angle brackets> are REQUIRED.
    These are DATA, not logic — no prop accepts arbitrary executable code.

    SHARED BY EVERY COMPONENT and therefore not repeated on each line:
    "font": "<any Google font>" — on every block that shows text (all but
    #{Enum.join(@no_font_blocks -- @retired_from_index, ", ")}). On Heading, Text and Overline it is
    the face of those words; on any other block it is the block's HEADLINE
    face – its title and big numbers – and on a Section, Card or Band the
    headings inside it; small print keeps the page's body font. Leave it off
    to use the page's fonts (theme.heading_font / theme.body_font) – the
    normal case.
    "expanded": true — on a CHILD OF A Flex ROW, take an equal share of the
    width instead of sizing to content. Use it when two cards should be a
    true half each; leave it off and the child still gets a bounded share, it
    just shrinks to fit.

    ENUM PROPS are CLOSED SETS — a value outside the set falls back to the
    default (never invent variants). Where a prop shows (a|b|c) below, those
    are the only legal values.

    A prop shown as prop{shape} wants a VALUE OF THAT SHAPE, not a literal:
    `is_loading{$state bool}` means "is_loading": "$state.loading", never
    "is_loading": true. A literal there is not an error — it renders, it just
    never changes. Two sets apply everywhere and aren't repeated
    per row:
      • literal tone: #{Enum.join(@tones, " | ")}. Agenda.tone selects a row field.
      • spacing scale (gap / padding / spacing / pad_x / pad_y):
        #{Enum.join(@space_scale, " | ")}

    Shared by every component (not repeated below):
      • visible_when / hidden_when — conditional visibility bound to a bool
        or a truthiness path (declarative; not a ternary in the tree).
        (Never "show" — emit visible_when: one keyword per job.)
        A gate speaks a CLOSED grammar: a truthy $path ("$state.open"), a
        negated path ("!$item.done"), or ONE comparison ("$item.stock == 0" —
        ops == != > >= < <=), joined by a SINGLE level of && or || (never both
        mixed). Anything richer is REJECTED at build time — outside that
        vocabulary the $path interpolates and the rest stays literal, leaving a
        non-empty string that reads as ALWAYS TRUE. Put richer conditions in
        derived_keys (all_of/any_of, or a row_compute field) and gate on the key
        by name; for an enum branch on row data use Match.
      • write_action (every input) — the GUARDED write channel. An input bound
        to SHARED $state writes through the open collaborative path by default
        (any member can set it). Give the input "write_action":"<action_id>"
        and it instead fires that action with {"value": ...} (read it as
        $action_payload.value), so a server-enforced owner_only/host_only
        update_state gates the write. THE pattern for owner-only app config
        knobs (a Stepper on a shared goal, a Toggle on an app setting) —
        replaces hand-built −/+ button rows.
      • PAYLOAD CONTRACTS — where a component line below ends in
        "→ $action_payload: …", that is EXACTLY what its action receives, and
        a validator enforces the match. Form-family components submit a MAP
        keyed by each field's "key" (read $action_payload.<key> — NEVER a
        $local.draft_* twin; the form writes no $local key of its own).
        Scalar emitters (Checklist, SpinWheel) send the value ITSELF — read
        bare $action_payload, never $action_payload.id.
      • Any string value accepts the " | formatter" pipe. The FULL closed menu
        (same #{length(@formatter_names)} as the doctrine's list — nothing else
        exists): #{Enum.join(@formatter_names, ", ")}. Positional args follow
        ":" and are as closed as the names — the argument table in the
        FORMATTER PIPE section is the source; an argument outside it is not
        rejected, it is silently swallowed for that formatter's default.
      • Toned components accept tone_source + tone_map for data-driven color
        (a lookup map, never a ternary).
      • ONE primary action per tappable surface: a Card / HeroCard / Banner /
        Tile carrying an action_id must NOT also nest a form input or a
        Button/Link with its OWN action_id — the whole-surface tap and the inner
        control fight. Use a non-interactive cue (Text/Overline) for a
        "tap the card" hint, or move the control out of the tappable surface.
        (ListRow/MediaRow are exempt — they own a trailing-action slot.)
      • Gestures are ADDITIVE, never the only path: a List swipe_action needs a
        visible twin wired to the SAME action (an actions:[] entry on the row, a
        Menu, or a trailing Button), so it's discoverable and reachable for
        keyboard / screen-reader users who can't swipe.

    ROW SHAPING — List, Table, Kanban, Calendar, Agenda, Timeline, Checklist and
    Carousel FILTER and SORT their own rows. Do NOT mint a derived_key whose only
    reader is one of them:

      {"type":"List","data_source":"$state.posts",
       "sort":{"by":"at","order":"desc"}}                  // newest first

      {"type":"List","data_source":"$state.tasks",
       "where":[{"field":"status","op":"eq","value":"open"},
                {"field":"due","window":"past"}],          // overdue only
       "sort":{"by":"due"}}                                 // asc is the default

      • where — the standard clause list: {"field", "op", "value"} with
        eq (default) | neq | gt | gte | lt | lte | contains | in | between, or
        {"field", "window"} for dates (today | past | upcoming | next_7_days |
        this_week | this_month | this_year | last_30_days). Values may be
        literals or $state/$local/$context paths.
      • sort — {"by":"<field>","order":"asc|desc"}, or just "sort":"<field>".
        Numeric-aware; rows missing the field sink to the bottom.

    THESE ARE THE AUTHOR'S, and they are NOT the same as "searchable"/"filter",
    which are the VIEWER's and ephemeral. They compose: `where` narrows first,
    then the viewer's chips narrow further. A node-level sort/where withdraws
    "reorder_action" (drag indices can't address a reshaped view) — declared
    order and hand order are mutually exclusive intents.

    INLINE AGGREGATION — Chart, Leaderboard, Funnel and Sparkline COUNT, SUM and
    BUCKET their own rows. Do NOT mint a derived_key whose only reader is one of
    these four; put the aggregation on the node:

      {"type":"Leaderboard","source":"$state.logs",
       "group_by":"user_name","sum":"distance"}

      {"type":"Chart","source":"$state.expenses","bucket":"month",
       "date_field":"at","sum":"amount","variant":"line"}

      {"type":"Chart","source":"$state.chores","group_by":"assigned_to",
       "where":[{"field":"done","op":"eq","value":true}]}      // no sum = COUNT

    Vocabulary (all optional except source):
      • source       — "$state.<rows>". The raw records, NOT a pre-aggregated key.
      • where        — the same clause list derived_keys use:
                       [{"field":…, "op":eq|neq|gt|gte|lt|lte|contains|in|between,
                         "value":…}]
      • group_by     — a field name; one bar/row/stage per distinct value.
      • bucket + date_field — "day" | "week" | "month" over a date field
                       (the trend-line shape). Use INSTEAD of group_by.
      • sum | avg | max | min — the field to aggregate. Naming the aggregate IS
                       the operator. Omit all four to COUNT rows.
      • label_by     — Leaderboard: with group_by on an ID field, the field that
                       NAMES each row ("group_by":"nominee_id",
                       "label_by":"nominee_name"), so two people who share a
                       name stay two rows.
      • labels       — fixed bucket order AND spelling; missing buckets render as
                       0 instead of vanishing (a status chart keeps its
                       "Blocked: 0" column; a Funnel keeps its stage order).
      • sort         — value_desc | value_asc | label_asc | label_desc.
                       Default: first-seen for group_by, chronological for bucket.
      • limit        — keep the first N after sorting (top-10 boards).

    The series is computed at PAINT TIME and has no name: no action, derived_key,
    gate or binding can read it. That is the point — if something ELSE must
    observe the aggregate (an alert threshold, a "you're #1" banner, a scoped
    write), it is real derived state and belongs in derived_keys WITH a name.
    Same bright line as a List's renderer-owned search/filter vs a $local triad.

    ICON NAMES (the "icon"/"name" prop — a CLOSED set, generated from the
    renderer's icon table so it can't drift; an unknown name renders a
    neutral dot, so use one of these OR an emoji, which always renders):
    #{wrap(@icon_names)}
    For an EXPRESSIVE glyph outside this set (food, animals, flags, reactions),
    use an emoji directly — ListRow/Tile/StatCard/Menu icons accept either.

    #{sections}

    #{part_contract_block()}
    ACTIONS (closed set — every type YOU may emit):
    #{wrap(Autogenesis.CapabilityRegistry.teachable_actions())}

    DERIVATIONS (derived_keys "from" kinds):
    #{wrap(Autogenesis.CapabilityRegistry.derivations())}

    EFFECTS (emitted by actions, consumed by the host):
    #{wrap(Autogenesis.CapabilityRegistry.effects())}
    """
  end

  # ====================================================================
  # ACTION PAYLOAD CONTRACTS — what each emitter puts in $action_payload
  # ====================================================================
  # Extracted from the renderer's onAction calls, same single-source
  # discipline as the prop table above: the SHAPE of the payload a component
  # hands to its action is part of the component's contract, not folklore.
  # Before this table it lived only in doctrine prose and Dart, which is how
  # a submit action shipped reading "$local.walk_notes" while its FormCard
  # was emitting {"notes": ...} — nothing on the Elixir side knew what the
  # component sends, so nothing could flag the mismatch.
  #
  # Per component: {emitting_props, shape} where shape is one of
  #   {:fields, desc} — a MAP keyed by the node's fields[].key (explicit
  #                     "key", else the last segment of the field's "bind")
  #   {:scalar, desc} — the value ITSELF; read bare $action_payload, never
  #                     $action_payload.<anything>
  #   {:map, keys, desc} — a fixed-key map; only those keys exist
  #   {:none, desc}   — fired with NO payload; reading $action_payload is
  #                     always empty
  # Consumed by PayloadContractValidator (mismatch = build error) and rendered
  # into reference_block/0 (the model sees the contract on the same line as
  # the props). When a renderer onAction payload changes shape, update this
  # table in the same commit — it is the Elixir side's only knowledge of what
  # the Dart side sends (a CapabilityParityTest assertion for it would be the
  # natural follow-up, mirroring the icon-vocabulary precedent above).
  #
  # write_action is documented separately in the shared preamble: EVERY bound
  # input's write_action receives {"value": <the new value>} (_emitInput's
  # convention) — the guarded-write twin of this table.
  @action_payloads %{
    "VoiceRecorder" => {~w(action_id), {:map, ~w(url duration mime), "completed upload: the hosted URL, recorded seconds and media type"}},

    "Form" =>
      {~w(action_id), {:fields, "map of the submitted fields, keyed by each field's key"}},
    "FormCard" =>
      {~w(submit submit_action action_id),
       {:fields, "map of the submitted fields, keyed by each field's key"}},
    "CollectionForm" =>
      {~w(submit_action),
       {:fields,
        "the record map, keyed by each field's key — plus \"id\" when editing " <>
          "a bound record (so a collection_upsert can match it)"}},
    # (ContactCapture deliberately absent: it is bind-only — see @components.)
    "Checklist" => {~w(action_id), {:scalar, "the tapped item's id (the item itself if no id)"}},
    "SpinWheel" => {~w(action_id), {:scalar, "the landed option's value"}},
    "SlotPicker" => {~w(action_id), {:map, ~w(id label), "the picked slot"}},
    "Wizard" => {~w(action_id), {:none, "fired on finish with no payload"}},
    # Game mechanics — one fire per finished round/draw/roll, keys pinned by
    # the renderer's fire sites. The wiring recipe every game shares: point
    # action_id at an array_push/collection_insert of the payload into a
    # results/history array, and the leaderboard is a derived key away.
    "SlideMergeGrid" =>
      {~w(action_id),
       {:map, ~w(score highest moves won),
        "fired at the win (won: true) and again at game over if the player keeps going (won: false)"}},
    "WordGuess" => {~w(action_id), {:map, ~w(won guesses_used word), "the finished round"}},
    "MemoryGrid" => {~w(action_id), {:map, ~w(moves pairs seconds), "the completed board"}},
    "DiceRoller" => {~w(action_id), {:map, ~w(values total), "every settled roll"}},
    "CardDeck" =>
      {~w(action_id),
       {:map, ~w(cards remaining), "each draw — cards: the drawn card maps, remaining: cards left"}},
    "TicTacToe" =>
      {~w(action_id), {:map, ~w(winner), "the finished game — winner: \"X\" | \"O\" | \"draw\""}},
    "ConnectFour" =>
      {~w(action_id), {:map, ~w(winner), "the finished game — winner: \"X\" | \"O\" | \"draw\""}},
    "Minesweeper" => {~w(action_id), {:map, ~w(won seconds mines), "the finished board"}},
    "SlidingPuzzle" => {~w(action_id), {:map, ~w(moves seconds), "the solved puzzle"}},
    # MERGED shapes: the component SPREADS the authored payload map and adds
    # its own keys — {:merged, payload_props, component_keys}: the contract is
    # component_keys ∪ the authored map's keys. Grounded in the renderer's
    # payloadFor/onSubmit closures; precise per-component semantics:
    #   * Status pair — a map-valued action_payload is spread and gains ONLY
    #     "value"; "id" is present when the authored payload is a SCALAR
    #     (promoted to {"id": <scalar>}) or absent (id: null). An authored map
    #     must carry its own row id if the action needs one.
    #   * EditInline — the renderer injects "field" (when declared) + "value",
    #     NEVER an id of its own: a row id must ride the authored payload
    #     ("payload": {"id": "$item.id"}). A scalar authored payload is
    #     promoted to {"id": <scalar>}, mirroring the Status pair.
    #   * Cart — authored map ∪ {lines, total, count}.
    # AvailabilityGrid fires ONE of two symmetric actions per tap (CheckRow's
    # pair pattern): mark_action when the caller has no mark on the cell,
    # unmark_action when they do. ADDRESS THE MARK BY (slot, caller) — the
    # compound "match", with the caller half resolved server-side, so both stay
    # one-step array ops and neither can reach another member's mark:
    #   mark:   array_upsert marks
    #           "match":{"slot":"$action_payload.slot",
    #                    "member":"$context.caller_id"},
    #           "value_source":{"slot":"$action_payload.slot",
    #                    "name":"$context.caller_name",
    #                    "member":"$context.caller_id"}
    #   unmark: array_remove marks, the SAME match map
    # THE HOST'S LOCK-IN, the other half of the component: when the columns are
    # WEEKDAYS, the host gets one "Settle it" affordance under the grid, which
    # fires the reserved `__slot_lock__` intent. The platform reads the slot's
    # DAY, writes the event's cadence (weekly:<dow>) and — when the grid names
    # a seeded "slot_target" key — mirrors the chosen slot into it, so the page
    # can say out loud what was settled. Same one-bridge rule as DatePoll's
    # lock: the AST declares WHERE the decision lands and never writes it.
    # A grid whose columns are times on ONE day has nothing repeating in it, so
    # the lock refuses in words rather than inventing a cadence.
    #
    # The payload also carries the pre-2026 composite "mark_id"
    # ("<slot>|<caller id>") that shipped builds address by. Do not reach for
    # it: it is composed on the CLIENT, so an unmark keyed on it removes
    # whatever mark it is handed, and the id it composes is one a client can
    # invent. The renderer decides which mark is the caller's from the member
    # field, never from the id, so the compound form needs nothing from it.
    "AvailabilityGrid" =>
      {~w(mark_action unmark_action),
       {:map, ~w(slot mark_id),
        "the tapped cell — slot: \"<day> | <time>\" (the day alone when no times); " <>
          "match the mark on {slot, \"$context.caller_id\"}, never on mark_id"}},
    "Bracket" =>
      {~w(advance_action),
       {:map, ~w(match_id winner loser pairing round),
        "the decided match — push {match_id, winner, loser, pairing} into the results rows with " <>
          "\"unique_by\":\"pairing\" (claim-if-free) so a decided match can't be double-written; " <>
          "a result counts only for the two sides it names"}},
    "StatusToggle" => {~w(action_id), {:merged, ~w(action_payload), ~w(id value)}},
    "StatusButton" => {~w(action_id), {:merged, ~w(action_payload), ~w(id value)}},
    "EditInline" => {~w(action_id), {:merged, ~w(payload action_payload), ~w(field value)}},
    "Cart" => {~w(action_id), {:merged, ~w(action_payload), ~w(lines total count)}},
    # Settlement's "mark paid" — from/to are the roster's CANONICAL keys (member
    # ids when the roster has them), from_name/to_name the display labels for
    # copy. Store from/to; use the names only for a toast or a history line.
    "Settlement" =>
      {~w(settle_action), {:map, ~w(from to from_name to_name amount), "the transfer marked paid"}},
    #   * Counter — authored map ∪ {delta, value}. `delta` is the SIGNED amount
    #     actually applied after min/max clamping (at life 2 a "-5" tap sends
    #     -2, not -5 and not nothing), `value` the resulting total. Supplying
    #     both means either action shape works without a second component:
    #     array_increment_field with "by":"$action_payload.delta", or
    #     array_update with {"life":"$action_payload.value"}. The ROW ID must
    #     ride the authored payload — "action_payload": {"id":"$item.id"} —
    #     exactly as with the Status pair; Counter never invents one.
    "Counter" => {~w(action_id), {:merged, ~w(action_payload), ~w(delta value)}},
    #   * Matrix — authored map ∪ the tapped pair. pair_id is the composite
    #     "<row_id>|<col_id>", which keeps storing a cell a ONE-STEP array op
    #     and is the shape to use. Safe where AvailabilityGrid's mark_id was
    #     not, and the difference is worth knowing: a pair_id names two CELLS
    #     and no person, so a client that invents one addresses a cell it could
    #     already tap. An id with a member in it is an identity, and identity
    #     is the server's to compose:
    #       {"type":"array_upsert","target":"damage","match_key":"id",
    #        "match_value":"$action_payload.pair_id",
    #        "value_source":{"id":"$action_payload.pair_id",
    #                        "from":"$action_payload.row_id",
    #                        "to":"$action_payload.col_id",
    #                        "value":"$action_payload.value"}}
    #     `value` is the cell's new total after min/max clamping and `delta` the
    #     signed amount applied, so either an upsert of the total or an
    #     increment of the existing row works.
    "Matrix" =>
      {~w(action_id),
       {:merged, ~w(action_payload),
        ~w(row_id col_id pair_id row_label col_label delta value)}}
  }

  @doc "Payload contract per emitting component: %{name => {props, shape}}."
  def action_payloads, do: @action_payloads

  # ====================================================================
  # FORMATTER PIPE — the closed display-formatter menu
  # ====================================================================
  # Mirror of the Dart resolver's `Formatters.names` (state_resolver.dart) —
  @doc "Argument shape per formatter: [{name, shape, note}]. Prompt-side source."
  def formatter_args, do: @formatter_args

  @doc "Formatters whose argument set is closed: %{name => [legal values]}."
  def formatter_enum_args, do: @formatter_enum_args

  @doc "Formatters whose Nth argument must be an integer: %{name => arg index}."
  def formatter_int_args, do: @formatter_int_args

  @doc """
  The ARGUMENTS block rendered for the prompt — one line per formatter that
  takes any, so the doctrine states the argument vocabulary instead of showing
  three examples and leaving the rest to be guessed.
  """
  def formatter_arg_block do
    @formatter_args
    |> Enum.reject(fn {_n, shape, note} -> shape == "(none)" and note == "" end)
    |> Enum.map_join("\n", fn
      {name, shape, ""} -> "      #{name}#{if shape == "(none)", do: "", else: " " <> shape}"
      {name, "(none)", note} -> "      #{name} — #{note}"
      {name, shape, note} -> "      #{name}#{shape} — #{note}"
    end)
  end

  # @formatter_names is defined near the top of the module (above
  # reference_block/0) — it MUST precede its use in that function's preamble.
  @doc "The closed formatter-pipe menu (mirrors the Dart Formatters.names)."
  def formatter_names, do: @formatter_names

  defp component_line({name, _group, req, opt}) do
    reqs = Enum.map(req, fn p -> "<#{annotate(name, p)}>" end)

    # An either-or group renders as ONE angle-bracketed slot with pipes —
    # <content|title> — and its members are removed from the optional list so
    # the same prop never appears twice on a line.
    {eo_parts, opt} =
      case Map.get(@either_or, name) do
        {props, _msg} -> {["<" <> Enum.join(props, "|") <> ">"], opt -- props}
        _ -> {[], opt}
      end

    parts = reqs ++ eo_parts ++ Enum.map(opt, &annotate(name, &1))
    "  #{name}: #{Enum.join(parts, ", ")}#{payload_suffix(name)}"
  end

  # The payload contract, on the same line as the props — the model reads
  # what the action will receive at the moment it picks the component.
  defp payload_suffix(name) do
    case Map.get(@action_payloads, name) do
      {_props, {:fields, desc}} ->
        " → $action_payload: #{desc}; the action reads $action_payload.<key>"

      {_props, {:scalar, desc}} ->
        " → $action_payload: #{desc} — a SCALAR, read bare $action_payload"

      {_props, {:map, keys, desc}} ->
        " → $action_payload: #{desc} {#{Enum.join(keys, ", ")}}"

      {_props, {:none, desc}} ->
        " → #{desc}"

      {_props, {:merged, _pprops, keys}} ->
        " → $action_payload: {#{Enum.join(keys, ", ")}} merged over your authored payload map"

      _ ->
        ""
    end
  end

  # Inline the legal values for component-SPECIFIC enum props — e.g.
  # "variant(primary|secondary|…)". Shared sets (tone, spacing scale) are
  # documented once in the header instead of bloating every row.
  defp annotate(component, prop) do
    cond do
      prop in row_selectors(component) ->
        "#{prop}{row field}"

      is_list(get_in(@prop_enums, [component, prop])) ->
        "#{prop}(#{Enum.join(get_in(@prop_enums, [component, prop]), "|")})"

      is_binary(get_in(@prop_shapes, [component, prop])) ->
        "#{prop}{#{get_in(@prop_shapes, [component, prop])}}"

      true ->
        prop
    end
  end

  defp wrap(list), do: "  " <> Enum.join(list, ", ")
end
