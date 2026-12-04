# DESIGN-SYSTEM — the house style

Decided 2026-09-13. The owner's call: every screen looked like a different
product, and the Memories gallery was the look to standardise on ("my favorite
vibe"). This doc is the rules; `autogenesis_frontend/lib/widgets/mimi_ui.dart`
is the rules in code. **Build a new screen from those pieces, never by copying
the nearest screen** — copying the nearest screen is how every screen came to
look different.

## Where it applies

- **Every platform-owned screen, sheet and panel**: home, Memories, Photos &
  files, New event, Profile settings, People, Alerts, DMs,
  Shareables, and the platform chrome inside an event (toolbar, desk, sheets).
- **Not** an event page's own content — that wears the EVENT's theme (her rule:
  everything inside an event is the event's theming). The page's own system,
  and where it meets this one, is **The event page** at the end. Platform chrome inside an
  event uses these *shapes* with the event's `DesignTokens` colours AND fonts —
  host tools included: the desk, Jobs, Make it yours, People, the change
  bubbles (owner, Sep 27 2026: "the events need to feel like a true home …
  everything once you click into an event adopts the event's theming, except
  structure"). Every desk looking different is intended. The one sky-blue
  thing inside an event is the disc behind Mimi's star — her face.
- **The skeleton is kept.** Gaps to the edges, pane frames and toolbar
  alignment are the owner's and are not up for change; this system makes the
  PIECES one look, it never restructures a screen.
- **Not** the full-screen photo viewer, which stays black.

## The rules

1. **Frame** — content sits in a centred column (`kChromeMaxWidth` 1250, 24pt
   gutters, 16 on a device) on a flat neutral ground (the sky wash went in
   HOUSE-PALETTE-PLAN, Sep 28 2026). Nothing runs edge
   to edge. → `MimiScreen`, `mimiWash`. **An event page** on a wide window
   reads as ONE narrower centred column, `kEventColumnWidth` 800 (Journey
   17, Oct 2 2026): the opening and every section under it keep to it; only
   a coloured section's ground and a full-width picture run wider. The
   event's chrome keeps the platform column.
2. **Top row** — 64 tall: a round back button (white, a hairline), the title in the brand face
   (Montserrat 800, 32 on a wide screen / 22 on a device – a clear step above
   the columns' 22, owner, Sep 28 2026), actions on the right. No Material
   `AppBar`s. → `MimiTopRow`, `MimiTitle`.
3. **Buttons — a fill means something.**
   - Everyday action: **white pill with a hairline, dark ink** (dark mode:
     the card's near-black). → `MimiPill`,
     `MimiCircleButton` for icon-only. A button that only opens a page is a
     pill (the desk's Jobs; a gallery tile's Preview).
   - The ONE main action on a screen: **sky-blue fill, dark ink** (inside an
     event: the event's accent); disabled it becomes the pill (white with a
     hairline, faint words), which still reads as a button on the page. →
     `MimiPrimaryButton`, `eventPanelPrimaryStyle`. Never repeated down a list.
   - A fill may also carry a STATUS in its status colour (Jobs turns green
     "Auto" while every job is Mimi's). Status colours keep their meaning in
     every event.
   - Quiet line ("Cancel", "Set this up later", one-line doors): blue-ink text,
     no ground. → `MimiLink`.
4. **ONE switch** — quiet track, the chosen side lifted onto the card colour
   with ink. `MimiSwitch` is the only switch on the platform: pass `tokens`
   inside an event, `compact` inside a row, `expand` to share the width, and
   segments may carry a `count`. (Sep 27 2026: five hand-built copies had
   drifted into three looks, one filled black.) A page's SegmentedControl is
   this switch too, in the event's colours. Its words are never cut and never
   shrunk alone: an expanded switch takes equal shares while every label fits
   one, else each segment its own width, else the whole row drawn smaller by
   one factor; at large text the words keep their size and the row scrolls,
   the chosen one in view (Oct 21 2026; a run club's "All paces" read
   "All p…" on a device). **ONE yes/no switch** too:
   `MimiToggle` (on: the accent's track, sky in the house; off: the quiet
   ground; no outline), pass `tokens` inside an event. The page's Toggle is
   the same one (Sep 30 2026: the stock switch, the desk's ink track and the
   accent track had drifted apart).
5. **Headings and small caps** — titles and sections are the heading face,
   heavy (`TextRole.title` / `panelTitle` / `section`; `MimiHeading`). Small
   caps (`RoleLabel`) are allowed in ONE place: a **group's name inside a
   card** (a day in Coming up, a field's name over its chips, a group in a
   list). Never as a section title, and no longer on a pane (Sep 28 2026).
   **Two columns (owner, Sep 27 2026): a column that IS the screen is
   unframed** – home, You, New event – and names itself with
   `MimiColumnTitle` (the heading at 22, the column's own action on its line:
   "Community … Find people"), so every column title shares one style and one
   baseline. Only a TOOL standing beside something else keeps a frame: the
   event's desk, Make it yours and the chat/messages panes. Every such pane
   wears the event panel's top row (`paneHeader` = `EventPanelPage`'s row: 64
   tall, the heavy panel title, round buttons, no hairline) – one header for
   the one slot (walk, Sep 28 2026). An event names itself in the wide top
   row, in its own heading face, beside a round back.
   **A device's top row is icons only** (owner, Sep 27 2026); `MimiTopRow`
   turns its pills to icons below `kHouseWide` (760) by itself.
   **One empty state**: `MimiEmptyState` (grey icon circle, heading, muted
   line, an optional action), `EventPanelEmpty` inside an event.
6. **Surfaces — frame, then cards, then rows.** A frame (the desk's wide
   frame, a pane, a panel) is a surface, not a card; cards sit on it. ONE
   white card per group (18 radius, one hairline, the lightest shadow;
   near-black and no shadow in dark mode). Rows inside are split by
   hairlines and wear their icon in a grey circle; they are never separately
   bordered. **No card inside a card.** → `MimiCard`, `MimiCard.rows`,
   `MimiRow`, `MimiIconDot`, `EventPanelCard`, `EventPanelRow`.
7. **Motion** — anything tapped as a tile lifts slightly on hover.
8. **Text roles, not numbers** — every word the platform draws takes a role
   from `lib/widgets/text_roles.dart`; a screen never picks its own size. See
   below.

## Patterns — how a screen is put together (owner, Sep 27 2026)

The rules above make the pieces look alike; these make SCREENS alike. They
hold in the house and inside every event.

1. **Three levels, never more.** Page or column title → section → group
   label inside a card. Each level has one style, and the same level looks
   the same in every column of a surface. Two levels never share a style.
   **A list column is ONE card** (owner, Sep 28 2026, draft A of
   `plans/desk-rundown-drafts.html`): the event desk's Needs you · Coming up ·
   Done and the Rundown's Needs you · Coming up · Alerts go straight from
   the column's title to one card, whose groups – days, "If it happens",
   "Add to Plans" – are `MimiGroupLabel`s inside it (a full-width hairline
   over each, none under). No section heading repeats the column ("To
   decide", "Going out", "Sent" are gone), and a group only the column's
   title needs naming leads unlabelled. Their rows share one shape – the
   job's icon on the desk, the event's picture on the Rundown, the title,
   the time first on the muted line ("9 AM", days "Mon 5 Oct":
   `listClock` / `listDayLabel`), a chevron, and an optional ✕ – and a
   Needs you row's pill sits under its words. A group's MAIN action rides
   its label (`MimiGroupLabel(trailing:)`), never a row of the list – the
   desk's "Your alerts and automations · Add" (Sep 29 2026).
2. **One altitude per list.** Every row in a menu opens something of the
   same size. A list does not mix a whole area ("When") with a single toggle.
3. **The control follows the shape of the question.** Yes/no → a switch on
   its row. Two or three exclusive choices → `MimiSwitch`. Four or more → a
   row showing the current value that opens the list. Several allowed →
   checkboxes under ONE question heading. Never exclusive options as
   separate cards. **Exception: a visual choice shows itself** – swatches,
   looks, fonts drawn in their own face, artwork – because seeing it is the
   point.
4. **Optional input stays closed** behind an "Add …" line until used, and
   is open when it holds something. No empty boxes waiting.
5. **A follow-up sits right under its answer.** Two questions never share a
   block without their own labels.
6. **A row carries one control on the right** — a switch, a pill or a
   chevron — plus an optional ✕. A button never spans a row. The only
   full-width button is the one main action at a screen's foot.
7. **An emphasis budget.** One filled button per screen; one thing per
   surface allowed to stand out.
8. **One question, one editor, one name.** Every door to a fact – the
   setup chips, a desk fix, Event settings – opens the same editor, drawn
   the same way and called the same thing. When two editors merge, the one
   that stays gains every field the other had.

## Text roles

`roleStyle(TextRole role, {tokens, color})` — no tokens draws the house, an
event's tokens draw the same role in THAT event's fonts and colours.

| role | size | face (house / event) | use |
|---|---|---|---|
| `title` | 26 (22 on a device); 32 in a wide top row (`MimiType.screenTitle`, `mimiTitleStyle`) | brand / heading | a screen's name |
| `panelTitle` | 22 | brand / heading | a panel's or sheet's name |
| `section` | 17, heavy | brand / heading | a section heading |
| `label` | 11.5 caps, heavy | brand / body | pane labels, group names (`RoleLabel`) |
| `rowTitle` | 14.5, bold | platform / body | a row's first line |
| `rowLine` | 12.5 | platform / body | the muted line under it |
| `body` | 13.5 | platform / body | reading text |
| `caption` | 12 | platform / body | notes, times, "guests hear this" |
| `button` / `buttonCompact` | 13.5 / 12.5, heavy | brand / body | button words |

Inside an event, text that names no role still gets the event's body face:
`eventPanelTheme` and the event screen's theme set it as the default.

**The type scale** — `MimiType` in the same file names the roles' sizes for
a `TextStyle` that has to stay const or keeps its own weight or colour:
`micro` 11, `label` 11.5, `caption` 12, `rowLine` 12.5, `body` 13.5,
`rowTitle` 14.5, `lead` 15 (a field, a message), `section` 17, `heading` 20,
`panelTitle` 22, `title` 26, `screenTitle` 32. On Sep 27 2026 every literal size in the
platform's screens (~950, in thirty-odd values) was snapped to the nearest
step; most moved by half a point or less. Sizes over 26 are artwork and hero
text, not chrome. A heading still needs the heading FACE, not just the size:
use `roleStyle(TextRole.section, tokens:)`, not a bare `TextStyle`.

## Colour names

Every house colour is a role on `HousePalette` (`lib/widgets/house_palette.dart`),
read with `context.house` – never a fixed constant, so a screen follows the
account's dark mode (below). The roles: `ground` (the page), `card`,
`hairline` (a card's edge), `divider` (between rows), `text`, `body`,
`muted`, `faint` (hints, placeholders, chevrons), `field` (a field's edge),
`ink` (blue: a link, the lead card's day), `circle` / `circleInk` (a round
button or icon dot ON A CARD), `pill` / `pillEdge` / `pillInk` (a pill, and a
round button standing ON THE PAGE), `primaryOff` / `primaryOffInk` (the main
button disabled), `track` / `segment` / `segmentInk` (the switch), `count` /
`countInk`, `soft` (a chosen ground), `coverEdge`, `sky` / `onSky` (the main
button's fill), and the STATUS pairs, which are meanings and the same in every
event — `danger` / `dangerGround`, `good` / `goodGround`, `headsUp` /
`headsUpGround` (dark mode has its own values: today's red is 2.7:1 on a dark
card). The status colours are written once, in `StatusColours`
(`design_tokens.dart`), and an event page's success / warning / danger tones
are the same colours. A red FILL with white ink – a badge, the destructive button – is
`kHouseDangerFill` in both looks. The `kMimi…` constants in `mimi_ui.dart`
remain as the light look, for code with no context.

Spacing steps are named in the same file (`MimiSpace`: 4, 8, 12, 16, 20, 24;
`kMimiCardRadius` 18, `kMimiFieldRadius` 12). They name the values the
skeleton already uses; they change none of them.

## The guard

`test/design_system_guard_test.dart` counts, per file, literal font sizes and
literal colours written outside the kit, and holds each file to its count in
`test/design_system_baseline.json`. It started at 1,284 across 117 files and
is 172 across 36 after the Sep 27 2026 pass; what remains is deliberate —
artwork and swatches (landing pieces, brand kit, theme controls, charts in
Play it through), emoji and glyph sizes, hero and display text, the wordmark,
Google's sign-in button colours (their brand rules), shadows and scrims, the
home rail's RSVP-answer chips, and a few tiny badges (9.5–10) where a step up
would crowd. The device-notification mock-up, motif art, star and signature
are not counted at all. More than the count fails: use a role or a kit
colour. FEWER also fails until the count is lowered, so a screen cannot drift
back:

    flutter test test/design_system_guard_test.dart --dart-define=UPDATE_DESIGN_BASELINE=true

The renderer (an event page's own content) and the kit files are not counted
here; the renderer has its own count of ink, below.

A second count in the same test (`test/house_palette_baseline.json`) holds each
file to its uses of the fixed light colours and bare `Colors.white` /
`Colors.black`, so no platform screen drifts back to a look that ignores dark
mode. White ink on a photo or on a red fill is fine and stays counted.

A third count (`test/renderer_ink_baseline.json`, Sep 30 2026) is the
renderer's: inside a text or icon style (Icon, TextStyle, bodyStyle,
headingStyle, statValueStyle, `_glyph`) it counts the raw accent, a raw
`toneColor` and bare `Colors.white` – colours a pale accent or a light fill
makes unreadable. Use `accentInk` / `toneInk` on the page's surfaces and
`onAccent` / `onTone` / `DesignTokens.inkOn` on a fill. What is left (27, in
six files) is white on a photo, a scrim, a chart's dark tooltip or the modal
barrier.

## Colour

NEUTRAL (HOUSE-PALETTE-PLAN, owner, Sep 28 2026): white cards on a grey page,
so the event covers are the only colour on a platform screen. Sky blue is
left for the wordmark, the lead card's day and blue links (as `ink`), the
count on the chosen switch segment, and the ONE main button's fill.

| role | light (default) | dark mode | use |
|---|---|---|---|
| `ground` | `#F3F4F6` | `#0C0D0F` | the page |
| `card` | `#FFFFFF` + shadow | `#17181B` | cards, sheets, dialogs |
| `hairline` / `divider` | `#E5E7EA` / `#ECEEF0` | `#222428` / `#25272C` | a card's edge / between rows |
| `text` / `body` / `muted` / `faint` | `#14171B` / `#2E3439` / `#666D74` / `#8A9097` | `#F5F6F7` / `#D9DCE0` / `#9EA3AA` / `#737980` | titles / reading / the line under / hints |
| `ink` | `#2E7FA6` | `#87CEEB` | a link, the lead card's day |
| `pill` + `pillEdge`, `pillInk` | `#FFFFFF` + `#E5E7EA`, `#14171B` | `#17181B` + `#26292E`, `#EDEFF1` | pills; round buttons on the page |
| `circle`, `circleInk` | `#F0F1F3`, `#2E3439` | `#232529`, `#EDEFF1` | round buttons and icon dots on a card |
| `sky`, `onSky` | `#87CEEB`, `#0B1220` | same | the main button, the chosen count |

**A round button's look depends on where it stands** (`MimiCircleButton`):
on the page (a top row, a column title) it is the pill's white with a
hairline – a grey circle on the grey page all but vanished (1.03:1); on a card
pass `onCard: true` for the grey circle. **Every cover and thumbnail** wears a
1px inner edge (`coverEdge`, drawn by `EventArtwork`), so a pale cover keeps its
shape on a white card.

## Dark mode

The ACCOUNT's switch (Profile settings → Appearance), off by default, saved on
the profile (`users.dark_mode`) and the same on every device the person signs
in on; an open device follows at once (`house_look` push). The device's own
light/dark setting is never read. Signed-out pages have no account, so they
are always light.

- It reaches a widget only through `HouseScope`, which every platform screen
  installs: `MimiScreen`, `MimiPanelTheme`, the home, the full Rundown, the
  device's Alerts route. **A platform screen is opened already inside one**
  (`builder: (_) => HouseScope(child: Screen(...))`; main.dart wraps the
  home): a screen's own State reads its colours, and opens its dialogs, from
  above its own widgets, so a scope inside them comes too late (New event's
  describe box stayed white in dark). `house_palette_test.dart` checks it.
  Sheets and dialogs carry the look they were opened with.
- **The event wall.** Everything inside an event keeps the event's theme. An
  event screen wears `EventWallScope`, and every route opened from inside an
  event counts as inside it (`HouseRouteLedger`) – the You screen from the
  event's profile door, a sheet – so a `HouseScope` there draws the light look,
  never dark. A platform piece opened inside an event that should wear the
  event's colours (the message sheet from the People panel, the add-block
  dock) wraps itself in `HouseColors(palette: HousePalette.fromEvent(tokens))`,
  and the house pieces inside it read the event's surfaces, inks and accent.
- The app's own `MaterialApp` theme is the light house theme (`houseTheme`);
  dark mode is never applied there, since that would reach into events.

## The Mimi star

The assistant's face (owner, Sep 24 2026) – not the Mimi brand, which stays
the wordmark, the app icon and the splash. One widget draws it everywhere:
`MimiStar(pose:, size:)` in `lib/widgets/mimi_star.dart`, with art generated by
`python tool/mimi_star.py` (it also writes `web/icons/mimi-star-192.png`, the
copy emails and web pushes use). Change the star there, never by hand.

- **It marks WHO, never WHAT.** Where Mimi is present, speaking or working –
  the desk, Ask Mimi, the ideas dock, Mimi-made blocks, her chat posts, her
  toasts. A button's verb keeps its own glyph ("Build it", "Make new artwork"
  keep their sparkle), and a desk row keeps its topic icon.
- **Under 48px it sits in its sky disc**, so it reads on any event's colours.
  48px and up it may stand free, on host surfaces only.
- **Guests get the calm pose in its disc and nothing else** – her chat posts,
  the "Who's Mimi?" card, her emails and web pushes. A face that reacts reads
  as something to talk to, and a guest never gets an interlocutor.
- **Six poses, each a real state:** calm (default), heads-up (something needs
  you), working (writing, building, adding), happy (done, met), asleep (every
  job off), wink (delight only: handing Mimi everything).
- **Motion** only at 48px and up (calm breathes, working bobs), never when the
  device asks for less motion; tests hold it still (`test/flutter_test_config.dart`).
- **A toast wears her face only when the words are hers**:
  `showSnackBarCapped(snack, mimi: MimiPose.calm)`. Every other toast is the
  plain cloud.

## Panels inherit it

`MimiPanelTheme` (34 call sites) carries the house look (dark mode included)
and the button themes — text buttons in blue ink, outlined buttons in the
pill's dark ink, filled buttons as the sky primary — and `MimiPanelTitle`
(16 call sites) is the house title. A panel that uses stock `TextButton` /
`FilledButton` inside `MimiPanelTheme` is already on the system; restyling a
button locally is the thing to avoid.

**The house title must never ask for a layout pass of its own (Sep 20 2026).**
`AlertDialog` measures its title, content and actions through an
`IntrinsicWidth`, and a `LayoutBuilder` cannot answer an intrinsic query. In a
DEBUG build it throws during layout, the dialog never appears, and what is left
behind is a render box that cannot even be hit-tested; in a release build the
assert is compiled out and the query silently answers 0, so the dialog draws but
its title contributes nothing to the width it was measured at. `MimiPanelTitle`
keeps words whole at a large text size and did it with a `LayoutBuilder`, so all
three dialogs wearing the title — Find people, "Save your changes?" on leaving
edit mode, and "Add custom alert" — were broken, and unopenable in development. It
now measures against the DEVICE (`WordFit(screenBound: true)`), which needs no
layout pass and is safe anywhere. The cost is that a title in a narrow dialog on
a wide window is measured against the window — a word too long for the dialog
wraps as it did before rather than shrinking, which is cosmetic.
`panel_title_intrinsics_test.dart` pins it and was checked to fail four ways
against the old widget. The same rule applies to anything else put in a title,
a `DataTable` cell or an `IntrinsicHeight` row.

## Migration status

| surface | state |
|---|---|
| Home toolbar, You sheet, event rail "Next up" | on the system |
| Memories, Photos & files | on the system |
| New event (describe, browse, details, past) | on the system; gallery Preview a pill and field labels `RoleLabel` since Sep 27 2026 (it had small caps of its own and a sky fill on every tile) |
| Profile settings (cards, headings, handle rows) | on the system; since Sep 27 2026 (late) a summary – identity card, then About you / Your events / Account cards of value rows – each row opening its page in place, the Event settings shape |
| All `MimiPanelTheme` panels | buttons + title inherited; layouts not yet reviewed |
| Alerts (full screen + feed internals), Community / People, DM thread | on the system |
| Build wait screen | on the system; unreachable since ONE-PASS (constructed nowhere, plumbing kept) – don't restyle it |
| Event panel frame (`event_panel.dart`: top row, section, row, card, button styles) | on the system, event colours |
| Event sheets: People, Invite, Who can get in, Alerts, Settings / event details, Shareables, Alerts compose | on the system, event colours |
| The desk ("Run it", both pane and sheet) and the People panel (Guests over Messages, one open at a time; Everyone / Co-hosts a switch inside Messages) | on the system, event colours; desk tabs, Jobs page and Coming up on text roles and `MimiSwitch` (Sep 27 2026); the panel's tabs were the last hand-built switch and are `MimiSwitch` now (Sep 27 2026, late). Since Sep 28 2026 only the closed half has a row – the panel's whole width, pinned to its own edge (Guests the top, Messages the foot), on the event's soft accent, held to one line – and the open half fills the rest; the guest list is one card whose groups (Wrote to you, Going, Maybe…) are named in small caps inside it, like Coming up's days, so Hosts, Guest list and Not allowed back are the only sections. At 1200+ it stands in the event's column |
| Make it yours | event colours and fonts; Save and the Ask send in the event's accent, Plans / Memories is `MimiSwitch` (Sep 27 2026) |
| Switches | ONE: `MimiSwitch` (the dead `MimiSegmentedPill` deleted Sep 27 2026) |
| Text roles and scale | every platform screen (Sep 27 2026): roles in the kit, panels, desk and Make it yours; every other size on the `MimiType` scale; headings on the heading face; leftovers listed under The guard |
| Person card (`person_sheet.dart`) and Who's Mimi? (`mimi_explainer.dart`) | inside an event: `showEventPanel` + `EventPanelPage`, event colours; from home: `showAdaptiveSheet`, house colours (Sep 17 2026). Who's Mimi? opens only from the group chat now, so only the event half is reached |
| Added to your event (`addition_landed_notice.dart`) | the ROOT overlay, not a SnackBar – it must stay tappable above the desk sheet; event card colours, hairline, soft shadow; Undo is the pill, Keep the link; drops under the words at large text (Sep 17 2026) |

### Event-side pieces

Inside an event use `event_panel.dart`, never `mimi_ui.dart`: `EventPanelPage`,
`EventPanelSection`, `EventPanelCard` (pass `indent: 0` for rows with no icon
dot), `EventPanelRow` (pass `tokens:` when drawn outside a panel),
`EventPanelCircleButton`, `eventPanelPrimaryStyle` / `eventPanelPillStyle` /
`eventPanelLinkStyle`, `eventPanelIconDot`, and the pattern pieces (Sep 27
2026, UX-AUDIT-13) – `EventPanelSwitchRow` (every yes/no: words left, switch
right), `EventPanelChoice` (every either/or: it picks `MimiSwitch` or a value
row from its options), `EventPanelRow.add` (an optional thing, closed until
asked for), a value row = `EventPanelRow` with the answer as its subtitle, and
`pickPanelOption` (the list behind any value row). All of them take
`platform: true` on a house screen (Profile, the public page), so the house
uses the same pieces in its own colours. And the colour stand-ins
`eventPanelInk` (accent when it reads, else strongest text) /
`eventPanelGround` / `eventPanelCardColor`. Status colours (red, amber, green)
keep their meaning and are not re-inked.

The `event_panel.dart` helpers take tokens EXPLICITLY and accept null (null =
the platform house colours), and have a `compact` density for buttons inside
a row. Surfaces outside a panel scope (the desk's standing pane, Shareables as
its own route) pass their tokens rather than keeping private copies.

### Destructive actions

The confirming button of a destructive dialog — Delete, Call it off, Clear it,
Remove, Block, Take it down, Delete account — is `mimiDangerStyle()` (platform)
or `eventPanelDangerStyle()` (inside an event): the house stadium in the one
error red `kMimiDanger`, the same in every event, because a warning is a
meaning and meanings are not re-themed. Leaving an event is not destructive and
gets the everyday pill. A destructive action that is a link inside a larger
form (Remove in the calendar item editor) is a text button in `kMimiDanger`.
An event page's own confirm dialogs follow the same meaning: the server sets
each confirm's tone from the action it guards (`ConfirmToneRepair`) – red for
a removal or a clear, the event's accent for anything else ("Crown the
winner?") – and a confirm with no tone is the accent.

### Known leftovers

- Stock controls inside the Alerts calendar (hidden by flag) are untouched —
  restyle when the calendar is switched back on.

## The event page

An event page's own content is not drawn from this kit. The renderer draws
it from the event's tree and its theme, and its rules live in code:
`lib/renderer/design_tokens.dart` (the tokens), `lib/renderer/variants.dart`
(the component variants), `lib/renderer/part_looks.dart` (the platform
parts' looks, mirrored from `@part_contracts`) and the server's `vibes.ex`
(the presets the model picks from). This section says what is there; it
rules on none of it.

- **The theme** is the tree's `theme` block: an accent (and an optional
  second), a mode (light · dark · auto), a font (ten pairings or any Google
  family, with `heading_font` / `body_font` to split them), a density
  (compact · comfortable · spacious), a radius (sharp · rounded · soft ·
  pill), a surface (paper · slate · warm · ink), a style (clean · soft ·
  brutalist · minimal · premium · terminal) and the backdrop (an image and
  how hard it is washed, motion, an effect). The model picks one `vibe` and
  the server expands it into a whole theme; the host can change every token.
- **Derived from it**: a neutral ramp (`bg` → `surface` → `surfaceAlt` →
  `surfaceInset`; `surface` is pure white in every light theme), a text ramp
  held to its contrast (4.5:1 for text, down to 2.3:1 for the faintest, on
  the darkest neutral), the accent family (soft, strong, a second accent,
  a two-tone gradient, a chart palette), the ink on the accent picked by
  measured contrast, spacing from a unit the density scales (`xtight` …
  `section`), a radius per role (control, card, pill, surface) and shadows
  per style.
- **Type**: headings `display1` 64 · `display2` 48 · `h1` 34 · `h2` 26 ·
  `h3` 20 · `h4` 16 · `overline` 12 in capitals; body `xs` 12 · `sm` 13.5 ·
  `md` 15 · `lg` 18 · `xl` 22, line height 1.55. Big numbers take a face
  whose digits read (`statValueStyle`).
- **Components**: cards (surface, elevated, outlined, ghost, inset, accent,
  gradient, tile, bordered, glass), buttons (primary, secondary, subtle,
  ghost, outlined, danger, gradient, dashed; sm to xl), fields (outline,
  filled, underline), badges and alerts (soft, solid, outlined), and the
  platform parts' named looks.

### Where the page and the house meet

Inside an event the host tools are house pieces in the event's colours. The
seam, piece by piece:

- **From the event**: every colour and both fonts (`roleStyle(…, tokens:)`,
  `HousePalette.fromEvent`, the `eventPanel…` helpers).
- **The house's, whatever the event says** (structure): 18 cards, stadium
  buttons, `MimiSpace`, the text roles' sizes and weights, no style shadows.
  In a light event a card wears the house card's soft lift, because the
  frame is the event's white `surface` and a card has no lighter step to
  take (`eventPanelCardShadow`).
- **One definition for both**:
  - status colours – `StatusColours`;
  - the accent as ink – `DesignTokens.inkOrText`: the colour while it reads
    at 3:1 on `surfaceInset`, else the strongest text. The page's words,
    numbers, icons and tab marks in the accent use `accentInk` (a link in
    the fallback ink is always underlined); the host tools use
    `eventPanelInk`, the same rule on the darker `accentStrong`. A tone drawn
    as ink takes `toneInk(tone)`, the same rule again (the status tones
    always read, so it is the accent tones it catches). Fills keep the accent
    and the tone;
  - the ink on a fill – measured (`DesignTokens.inkOn` / `onTone` /
    `onAccent`), never assumed white: a chosen chip, an accent button, a
    status dot, a spin wheel's slices each take the ink of their own fill;
  - the yes/no switch – `MimiToggle`;
  - the checkbox and the radio – `mimiCheckboxTheme` / `mimiRadioTheme`,
    installed on `houseTheme`, `eventPanelTheme` and the event screen's
    theme, and read by the page's Checkbox, RadioGroup and table selection
    with their tone;
  - a row's two lines – the page's ListRow, CheckRow and MediaRow draw
    `TextRole.rowTitle` / `rowLine` in the event's faces (KeyValue is a
    label-and-value table, not a row, and keeps its own);
  - a dialog – the page's own (a confirm, a review, the payment link) and
    edit mode's are on the event's `surface` with `eventPanelLinkStyle` for
    the way out and `eventPanelPrimaryStyle` / `eventPanelDangerStyle` for
    the action;
  - a confirm's colour – the server's `ConfirmToneRepair`.
- **The page's own, by design** (owner, Sep 30 2026: size is part of the
  event's look): its type scale – body 15 for guests reading on a device –
  its card and button variants, its empty-state badge, its density and its
  radius.
