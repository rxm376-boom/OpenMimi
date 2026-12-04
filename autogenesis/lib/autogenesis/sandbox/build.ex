defmodule Autogenesis.Sandbox.Build do
  use Ecto.Schema
  import Ecto.Changeset

  # The visibility ladder (see Autogenesis.Visibility): private (invite-only),
  # link (anyone with the link), hidden (owner-only; the "currently offline"
  # state). "public" folded into link in ADDRESS-PLAN (Sep 2026) and is no
  # longer a value a row may hold.
  @valid_visibilities ~w(private link domain hidden)

  # SUBJECT MODEL (multiplayer topology) — who uses this app, architecturally.
  # Declared once (user answer or confident intake classification), persisted
  # here, and consumed by every later evolve/fix prompt, exemplar routing, and
  # SubjectModelValidator. nil = never classified (legacy rows).
  #   solo           one person; no identity plumbing needed
  #   shared_device  pass-and-play: players are $state seats, NO identity
  #   own_devices    signed-in members, each on their own device
  #   open_guests    link/public visitors who may be logged out
  #   roster_managed one operator tracks other people as data rows
  @valid_subject_models ~w(solo shared_device own_devices open_guests roster_managed)

  def valid_subject_models, do: @valid_subject_models

  # Subdomain slugs that must never be claimed — they'd shadow infrastructure or
  # first-party hosts on *.mimi.example.
  @reserved_slugs ~w(
    www api app apps admin dashboard mail email mx smtp imap ftp cdn static
    assets media img images files uploads download downloads help support docs
    status blog news about contact login logout auth signin signup account
    settings billing pay checkout store shop dev staging test beta stage prod
    production internal system root mimi mimiapps m mobile web ns ns1 ns2
  )

  schema "builds" do
    field :prompt, :string
    field :raw_code, :string
    field :title, :string, default: "Untitled App"
    field :title_font, :string
    field :icon, :string, default: "hero-cube"
    # Model-emitted next-step suggestion chips (set best-effort via raw SQL, not
    # the changeset). Overwritten by each build/evolve.
    field :suggestions, {:array, :string}, default: []
    field :visibility, :string, default: "private"
    # TEAMS-PLAN §1: the domain the "domain" rung opens to ("lincoln.edu").
    # Kept when the host moves off the rung; read only while it is on it.
    field :door_domain, :string
    # TEAMS-PLAN §2: the team this event is hosted by (a `users` row of kind
    # "team"), nil when it is its owner's. Ownership never moves with it.
    field :team_id, :integer
    # The JOIN KEY. Every address (the handle path, the custom address, an old
    # /e/<token> link) resolves to it and the channel join checks it, so an
    # event cannot be reached by walking ids. It is no longer what anybody
    # shares — see Autogenesis.Addresses. Minted at creation; stable.
    field :share_token, :string
    # The CUSTOM ADDRESS: <slug>.mimi.example. Optional, on any rung, globally
    # unique, removable. An address, never a permission.
    field :slug, :string
    # The event's CURRENT path under its host (mimi.example/<handle>/<address>).
    # Follows the title; every earlier path stays in `event_addresses`. Written
    # only by Autogenesis.Addresses.
    field :address, :string
    # Declared multiplayer topology (see @valid_subject_models). Written by the
    # clarification answer, a confident intake classification, or an evolve that
    # confidently re-classified. Never trusted from an arbitrary client field —
    # only the dedicated flows write it (question_changeset).
    field :subject_model, :string
    # EVENTS PIVOT (Phase 2; extended by the time-shapes work): the
    # platform-owned lifecycle — the page's TIME SHAPE. Three values:
    #   "dated"     orbits a date (countdown, day-of, recap)
    #   "recurring" orbits a cadence (weekly game night, monthly book club) —
    #               formerly folded into "ongoing", split out because the home
    #               rail, the sweeper's countdown arc, and epoch boundaries
    #               all need the cadence the old collapse threw away
    #   "tbd"       the date is being decided (a date-poll page); upgrades to
    #               "dated" via set_lifecycle when the owner locks a date in
    #   nil         unclassified — pre-pivot builds
    #
    # TWO SHAPES HAVE BEEN REMOVED, for one reason applied twice.
    #
    # "ongoing" (AFTER-PLAN, Sep 17 2026). A standing space with no terminus
    # is not an event: it never arrives, so it never ends, so it has no
    # afterlife — and the afterlife is half of what this platform sells. Its
    # archetype (`log`) was pinned to the `during` phase forever for the same
    # reason. Rows written before the removal are migrated to "recurring"
    # (they had a rhythm, just no declared cadence) by AFTER-PLAN's migration.
    #
    # "goal" (UX-AUDIT-9, owner, Sep 20 2026), with the `drive` archetype. The
    # same test, one notch stricter: an occasion is a place and a time people
    # are at TOGETHER, and a deadline is not that. Nobody is anywhere at
    # 11:59pm on the 30th. So a drive had no BEFORE, and a drive with no
    # deadline had no after either — `PagePhase` held it on "before" for ever.
    # It had also become the drawer non-events were filed in: `log` went
    # because trackers are not events, and four trackers came straight back as
    # drives, because `drive` was the only shape that took a target.
    # `outcome_kind: "amount"` on a DATED event is the fundraiser, and it is
    # untouched.
    #
    # lifecycle_param is the type's single parameter as a string: ISO-8601
    # date/datetime for dated; a cadence string for recurring
    # (Autogenesis.Cadence.valid?/1 is the admission test); empty for tbd.
    # Named for the general object, never "event_date" (decisions locked).
    # Written ONLY through lifecycle_changeset — never client attrs.
    field :lifecycle, :string
    field :lifecycle_param, :string
    # ROUNDS-PLAN §1: the declared date of the NEXT occurrence of a
    # recurring event when it differs from the cadence's projection (the
    # meeting moved, a week is skipped). Every consumer reads the next
    # occurrence through Autogenesis.Occurrence, which prefers this while
    # it is set and not yet past; the sweeper clears it once that
    # occurrence has rolled over. Written ONLY through lifecycle_changeset
    # (the host's set_when / the NextUp block) — never client attrs.
    field :next_date, :string
    # SERIES-END §1: the last day of a recurring event ("the watch party runs
    # until October 19"). ISO date, recurring only, nil = runs until somebody
    # calls it off, which is every recurring event that exists today.
    #
    # The twin of next_date above: that one says "the next one MOVED", this
    # one says "there are none AFTER this". Occurrence.next/2 clamps against
    # it, so a finished series simply stops projecting a date and every reader
    # that goes through Occurrence follows without being told. Written ONLY
    # through lifecycle_changeset.
    #
    # MULTIDAY-PLAN §1: and the LAST DAY of a dated event that runs several
    # days (a trip, a festival, a wedding weekend). Inclusive; nil = one day,
    # which is every dated event before the pass. The same column because it
    # is the same fact – "the last day this event has" – and because a sixth
    # lifecycle for spans would need a twin of every "dated" branch. Readers
    # never compare it themselves: `Occurrence.span/2` and its siblings are
    # the one answer to "which day of the event is today?".
    field :lifecycle_end, :string
    # ROUND-DAY-PLAN (Sep 22 2026): when the day is not fixed, WHO fixes it –
    # "guests" (a vote) or "host" (announced). Read through `day_by/1`, which
    # supplies each shape's default: a tbd event's guests vote (what every tbd
    # event meant before this), a series whose day changes each round has it
    # announced. Written ONLY through lifecycle_changeset.
    field :day_by, :string
    # ROUND-DAY-PLAN §1: the rounds of a series the host called off, as ISO
    # days. `Occurrence` skips them, so the countdown, the rail, the reminders
    # and the rollover follow. Written ONLY through lifecycle_changeset
    # (`Autogenesis.RoundOff`).
    field :skipped_dates, {:array, :string}, default: []
    # ROUNDS-PLAN §2: when a round ends by itself. "next_day" (the sweeper
    # archives and resets the morning after each occurrence — the default)
    # or "manual" (only the host's "Start next round"). Read only for
    # events that declare epochs.
    field :round_reset, :string, default: "next_day"

    # HOST-PLAN §2 — EVENT DETAILS: the facts the platform can ACT on, each
    # with a platform consumer (.ics, share card, the Rsvp primitive, the
    # sweeper). Declared on the create sheet's "More details" or edited in
    # the hub; written ONLY through details_changeset — never client attrs.
    #   start_time / end_time  "HH:MM" in the organizer's local day (the day
    #                          is lifecycle_param — time never leaks into it)
    #   location               %{"name","address","lat","lon"}
    #   cost_per_person        decimal + cost_currency ("USD")
    #   capacity               the Rsvp primitive closes at the cap
    #   plus_ones_max          nil = unlimited, 0 = none
    #   rsvp_deadline          ISO date; the sweeper closes after it
    #   rsvp_closed            the host's/sweeper's close switch
    field :start_time, :string
    field :end_time, :string
    field :location, :map
    field :cost_per_person, :decimal
    field :cost_currency, :string
    field :capacity, :integer
    field :plus_ones_max, :integer
    field :rsvp_deadline, :string
    field :rsvp_closed, :boolean, default: false
    #   guest_privacy          who sees the address + who's going:
    #                          "open" | "rsvp" (after answering) |
    #                          "approval" (the host admits each answer)
    #   share_with             who gets SHOWN it on their home, orthogonal to
    #                          visibility: "none" | "friends" | "mutuals"
    field :guest_privacy, :string, default: "open"
    # OCCASION-PLAN §2 — THE SPLIT. `guest_privacy` above gated the address
    # AND the who's-going list through one predicate, so a host who wanted an
    # open address and a private guest list (or the reverse) could not say it.
    # `guest_privacy` keeps its name and its writer and is now the ADDRESS
    # gate; this is the LIST gate:
    #   nil          FOLLOWS the address gate — resolved at read time, so
    #                every event that existed before this is byte-identical
    #                and nothing had to be backfilled
    #   "open" | "rsvp" | "approval"   the same three rungs, said separately
    #   "hosts"      the new capability: counts stay, names go, for everyone
    #                who is not a host
    field :guest_list, :string
    # PHOTO APPROVAL — the THIRD gate, beside the address gate (guest_privacy)
    # and the list gate (guest_list). OCCASION-PLAN §2 split those two on the
    # argument that one predicate could not answer two questions; "who may see
    # the pictures" is a third question, and it gets a third answer.
    #
    # A BOOLEAN, not a rung. The other two are three-rung ladders because there
    # are real intermediate positions (after answering, after the host admits
    # you). There is no interesting middle here: either a host reads the album
    # before everyone else does or they do not. Off by default, and an event
    # that never turns it on pays nothing — no rows, no reads, no rule in its
    # scope config.
    #
    # While it is on, a photograph reaches other guests only once it has a
    # `memory_approvals` row; the person who added it always sees their own.
    # Written ONLY through details_changeset.
    field :photo_approval, :boolean, default: false
    # THE HOST'S OPTION (Oct 10 2026): a guest with no account may add photos
    # to the drop – named, from their own device (`Uploads.presign_guest/6`).
    # Off by default. Written ONLY through details_changeset.
    field :guest_photos, :boolean, default: false
    # SCREENING (Sep 18 2026) — Mimi checks what guests add. Mirrors the
    # "screen" job's switch so `MemoryApprovals.gated?/1` can stay a DB-free
    # read: while it is on, a new photograph waits for Mimi's verdict the way
    # it waits for a host's. Written ONLY by `Autogenesis.Screening.set_on/2`
    # — never a details field.
    field :screening, :boolean, default: false
    # CHECK-IN (Sep 17 2026): the host records who actually arrived – a QR per
    # guest, a scanner for hosts. Off by default and never a gate; see
    # Autogenesis.CheckIns. Written ONLY through details_changeset.
    field :check_in, :boolean, default: false
    # …and whether guests see who is here, as a mark in the RSVP list. Off by
    # default, and never past the guest-list gate.
    field :check_in_public, :boolean, default: false
    # DAYS-AND-SLOTS-PLAN §A: on an event that runs several days, what the
    # host counts on its own per DAY NUMBER – its own door, its own limit:
    # %{"2" => %{"door" => true, "capacity" => 40}}. Empty for every event
    # that never chose (one door, one limit, as before). Read ONLY through
    # `Autogenesis.PerDay`; written ONLY through details_changeset.
    field :per_day, :map, default: %{}
    # FACTS-HANDOFF §1 — THE LEAVE-BEHIND HOME, and whether this event has one.
    #
    # True for every event, because the thing it gates is already narrowed by
    # `Archetype.afterwards/1`: only a gathering, a trip or a day_of is ever
    # offered a photo drop, and a page that declares its own `memories` pointer
    # keeps its own gallery regardless. This column is the host's way out of
    # the occasion where the platform's default is wrong — a memorial, a work
    # offsite — and turning it off takes the block off the page and stands the
    # two photo nudges down with it. Written ONLY through details_changeset.
    field :photo_drop, :boolean, default: true

    # PAST-PLAN §4 — this event was ADDED AFTER IT HAPPENED, which is a
    # different fact from "its date has passed". Declared once on the
    # create sheet's past-event door and carried on the row because the
    # sweeper cannot ask the create sheet anything. Three readers:
    # `Attendance.of/1` (the guest list is the record, since nobody RSVPs
    # to last Saturday), the two photo asks (both keyed to the event's own
    # day, which an event added late is already past), and the copy tense.
    # In @details_fields so it rides the ONE set_event_details write at
    # creation beside archetype and setting, rather than minting a second
    # writer. Deliberately NOT in user_channel's @details_keys, which is the
    # narrower CREATION-TIME subset a client may declare through `details`
    # (rsvp_closed is excluded there for the same reason) — the only way in is
    # `declared_retro`, validated against the date it claims. And because
    # details_fields is ALSO what set_event_details takes, the invariant is
    # enforced in the changeset below rather than only at the declaration.
    field :retro, :boolean, default: false
    # ALERTS-PLAN §2.6 — THE COMPOSER, NOT THE FEED. A host with a hundred
    # guests they have never met can close the room to posts and keep it as
    # the place the event narrates itself: Mimi's facts and the host's own
    # word still land there, and a guest still reads them. Named for what it
    # closes, because `chat_enabled` would invite a later reader to hide the
    # feed with it and take the alerts down too.
    field :chat_closed, :boolean, default: false
    # OCCASION-PLAN §2 — THE TIME TERM. Before this moment nobody but a host
    # sees the street, whatever the level says and whether or not they have
    # answered; after it the level applies normally. The popup revealed at
    # 6pm and the egg hunt whose location lands on the hour are the same
    # feature, and it is a GATE, not a template.
    #
    # ADDRESS ONLY. A guest list that appears at six o'clock is a puzzle
    # nobody asked for.
    #
    # An ISO8601 UTC INSTANT, deliberately unlike start_time's local
    # "HH:MM". start_time is a wall-clock fact about a PLACE ("doors at
    # seven, wherever you are reading this"); a reveal is a moment in real
    # time that everyone crosses together. The client composes it from the
    # host's own timezone; the server only ever compares it to utc_now.
    field :reveal_at, :string
    # THE GUEST LIST'S OWN REVEAL (owner, Sep 27 2026 – ruled in over the
    # note above: "that should be there"). Until this instant everyone but a
    # host reads the list at `hosts` – counts, no names – and then the host's
    # `guest_list` rung applies (`GuestPrivacy.list_level/1`). Same shape and
    # reasoning as `reveal_at`: a UTC instant everyone crosses together.
    field :list_reveal_at, :string
    # THE OTHER THING BEHIND THE DOOR. The wifi password, the gate code, the
    # buzzer, which entrance, where to park: a fact a guest looks up once,
    # that the host does not want on the open internet, and that a page had
    # nowhere to put. Three shipped exemplars typed it into a $state key and
    # told the guest it was gated — camping-weekend's gate code, trail-race's
    # start line, birthday-party's street address — while $state is synced to
    # every device that can open the page, answered or not.
    #
    # It rides the ADDRESS gate and nothing of its own: same guest_privacy
    # rung, same reveal_at instant, redacted in the same three places the
    # street is (the detail payload, $context.event, the calendar file). One
    # secret, one gate — a second privacy control for the note would be a
    # second thing for the host to get wrong.
    #
    # A DETAIL, NOT A DECLARATION: written only through set_event_details
    # after the build exists, never collected at create — nothing about it
    # shapes what gets generated.
    field :arrival_note, :string
    # VIRTUAL-PLAN §1 — THE CHANNEL AXIS. Where the ATTENDEES are, which is a
    # different question from where the coordination happens (every Mimi event
    # already coordinates online — that is the product). in_person | virtual |
    # hybrid, and NULL for every event that has not said, which behaves exactly
    # as it did before this existed.
    #
    # NOT `setting` below: that is a weather flag whose `mixed` would become
    # ambiguous between "some of it is outside" and "some people are on a link".
    field :channel, :string
    # The link. It is the virtual event's ADDRESS and is gated as one — same
    # rung, same reveal — plus a floor that the street does not need, because a
    # leaked link puts an anonymous stranger in the room instantly and forever.
    # Read through `Autogenesis.Channel`, never directly.
    field :join_url, :string
    # SETTINGS-PLAN §4 — HOW THE EVENT TAKES MONEY. nil (nothing asked through
    # Mimi – a price is still shown if it has one) | "chip_in": guests send the
    # cost per person to the owner's own Venmo, Cash App or PayPal from the
    # RSVP. Tickets and memberships are named and not built
    # (`Autogenesis.Payment`). Mimi never touches the money.
    field :payment, :string
    # Chip-in as a GATE: a guest's Going waits, like an approval, until a host
    # marks their chip-in as arrived. Off by default; means nothing without
    # chip-in (`Payment.required?/1` reads both).
    field :payment_required, :boolean, default: false
    # VIRTUAL-PLAN §M2: the event's OWN clock, as an IANA name. NULL is
    # FLOATING — "the platform schedules days, the page describes hours" — and
    # is right for an event everyone travels to. It is meaningless across three
    # zones, which is what this is for.
    field :time_zone, :string
    # CARE-PLAN §2a: where it happens — outdoor | indoor | mixed | unknown.
    # Intake's guess, the host's declaration; the weather/daylight/heat
    # readers key on it and nothing else does.
    field :setting, :string, default: "unknown"

    # THE LANGUAGE THIS EVENT IS WRITTEN IN (owner, Sep 20 2026) — ISO 639-1,
    # or nil when nothing has observed one.
    #
    # A FACT THE PLATFORM RECORDS, NOT A DIAL THE HOST TURNS. There is no
    # language picker and there should not be one: a picker promises to
    # translate the page, and the page's copy is literal strings in the tree,
    # so the promise would be a lie unless something rewrote every one of them.
    # What actually happens is that a host writes their request in Spanish (or
    # asks for Spanish outright), the model writes the page in Spanish, and
    # this column remembers so that everything added AFTERWARDS matches: the
    # next edit, the platform's own inserted labels, a repaired placeholder.
    #
    # "Make this Spanish" stays an ordinary edit through the AI door, which is
    # honest — it really is a rewrite of the words, not a setting.
    #
    # Same shape as `setting` and `archetype` above: declared at creation,
    # correctable by the owner, written through details_changeset alone.
    field :language, :string
    # SKELETON §2: the occasion's SHAPE — gathering | series | trip |
    # day_of | decision (`drive` and `log` retired; see @archetypes). Not a second lifecycle: the lifecycle is WHEN the
    # event happens, the archetype is WHAT KIND of thing it is, and the
    # manager reads it to know which blocks the page should have and what
    # "on track" means. Intake classifies it, the host can change it, NULL
    # means unclassified (every consumer falls back).
    field :archetype, :string
    # (`after_page` – the Memories on/off switch – and `phase_layout` were
    # dropped Sep 26 2026: every event shows its Memories page once over.)
    # SKELETON §6: what DONE looks like — a closed kind the platform can
    # measure (ready | headcount | amount | decided | kept) and its one
    # parameter. nil means "whatever this shape implies", which every reader
    # falls back to, so an event never has to answer the question to work.
    field :outcome_kind, :string
    field :outcome_target, :string
    # The line under which the event is OFF. Null means unconditional, which
    # is nearly every event -- see the migration for why the null is the
    # switch rather than a flag beside it.
    field :outcome_floor, :string
    field :share_with, :string, default: "none"
    # OCCASION-PLAN §3 — "open to these people". `share_with` answers WHO IS
    # SHOWN the event, and until now only in classes (my friends, friends of
    # friends). `people` is the fourth value and these are the ids it means:
    # the event appears on THEIR rail, friendship or not.
    #
    # Deliberately NOT an invite. Being shown a thing is not being asked to
    # it — that is the distinction the whole section rests on, and collapsing
    # them would make "let Priya see this" send Priya a summons.
    field :open_to_ids, {:array, :integer}, default: []
    # OCCASION-PLAN §3 — THE FOURTH AXIS. The product named who can OPEN it
    # (visibility), who is SHOWN it (share_with) and who was TOLD (invites);
    # it never named WHO MAY BRING SOMEONE. Three handlers each carried the
    # same inline rule — "owner or any collaborator" — which meant a host
    # could not tighten it and nobody could discover it.
    #
    #   "members"  owner + anyone who has joined. TODAY'S BEHAVIOUR, and the
    #              default, so nothing changes for an event that exists.
    #   "hosts"    the owner and co-hosts only.
    #
    # Read through `Autogenesis.Invites.may_invite?/2`, which is now the one
    # place the question is answered.
    field :invite_policy, :string, default: "members"

    # ANNOUNCE-PLAN §1 — what the AUDIENCE was last told: %{"snapshot" =>
    # %{param, next_date, start_time, end_time, venue, address}, "at" => iso}.
    # A watermark, not a change log: the question a change notice has to
    # answer is "does what they know still match what is true", and that is
    # one comparison rather than a fold over history. Set on the first
    # material change (to the values as they were BEFORE it — guests RSVP'd
    # to those), and cleared to the truth by anything that actually tells
    # them. nil = nobody has been told anything, which is also the state of
    # an event nobody has been invited to. Written ONLY through
    # announce_changeset. See `Autogenesis.Announce`.
    field :announced, :map
    # The same fact in calendar language: RFC 5545 SEQUENCE. Counts MATERIAL
    # changes, not announcements — a guest's calendar entry is wrong from the
    # moment the event moves, whether or not the host has said so yet.
    field :revision, :integer, default: 0
    # UX-AUDIT-5 M2: when the DAY last moved (a time tweak on the same day is
    # not a move). A going or maybe answered before it is "said before the
    # move" (`Autogenesis.DayMove`). Written ONLY through announce_changeset,
    # by `Announce.record_change/2` – the one place every date write passes.
    field :day_moved_at, :utc_datetime
    # VISUAL-PLAN — the event's generated visual identity. `motif` is the
    # chosen spec (Autogenesis.Motif), `motif_options` the alternates the same
    # generation pass returned, held so "a different look" is a free swap
    # rather than another model call. Columns rather than a Store row because
    # both are read on every page load and every share-card render.
    field :motif, :map
    field :motif_options, {:array, :map}, default: []
    # EVENT-IMAGE-PLAN §3/§1 — the host's own two answers about the artwork,
    # kept OFF the spec on purpose. `motif_variant` is how loud this event is
    # (ground | subject | none) and `motif_display` is the short string drawn
    # over the artwork ("26", an initial, one word). Both are nil until a host
    # chooses, and `Motif.variant_for/1` / `Motif.display_for/2` resolve them
    # against what the model suggested — so a swap to a different look keeps
    # the host's decisions, and an event that predates all of this is drawn
    # exactly as it was.
    field :motif_variant, :string
    field :motif_display, :string
    # How those words sit: %{"size" => s|m|l, "place" => top|middle|bottom,
    # "tilt" => straight|slanted}, each optional (`Motif.Display.sanitize_style/1`).
    field :motif_display_style, :map
    # EVENT-IMAGE-PLAN §4 — the event's own picture, drawn in the hero slot and
    # on the share card. Either one of our own uploads or an image the platform
    # resolved for a name the host typed. Not the theme's `background_image`
    # (a wash behind the whole page) and not an AST Image block.
    field :cover_image, :string
    # How tall that picture is drawn: short | medium | tall | square. nil is
    # AUTO – the step nearest the photo's own shape (`cover_ratio`), 2:1 when
    # that is unknown.
    # `Motif.cover_heights/0`; the photo only, never the generated artwork.
    field :cover_height, :string
    # The point of that picture every crop keeps in view (owner, Sep 27 2026):
    # %{"x", "y"} 0–1, "by" auto | host, "for" the cover it was set on.
    # `Autogenesis.CoverFocus`.
    field :cover_focus, :map
    # Who took a stock photo on the cover (MEDIA-AUDIT U6, Sep 28 2026):
    # %{"name", "provider"}, drawn small on the banner. nil for anything else.
    field :cover_credit, :map
    # The cover's own width / height, read from its header when it is set
    # (`Autogenesis.CoverShape`): an event whose host has not chosen a shape
    # draws the photo at the step nearest it (`Motif.cover_aspect/1`).
    field :cover_ratio, :float
    # Whether the cover is a light or a dark picture (COVER-PLAN §3):
    # %{"url", "tone"}, applying only while that picture is the cover.
    # Read by a host's app and stored by `Autogenesis.CoverTone.record/4`;
    # copied with the cover when an event is run again (`Reuse`).
    field :cover_tone, :map
    # MEMORIES-PLAN §4 — the photograph the host pinned as this event's face on
    # the memories wall. A `media_ref` (the page's own row id for the picture),
    # never a URL: a ref that no longer resolves falls through to the next link
    # in the cover precedence, which is what a stale pin should do. SHARED, not
    # per viewer — a wall where everybody sees a different face for the same
    # night is not a wall of that night. Written only through
    # `memory_pin_changeset/2`.
    field :memory_pin, :string
    # PUBLIC-MEMORIES-PLAN — the HOST's call on whether this event's memory is
    # public once it has happened. NULL follows what the event already was
    # (`Autogenesis.PublicMemories.default_public?/1`); true/false is the
    # host's own answer either way. Written only through details_changeset,
    # so Settings and Ask Mimi share one write.
    field :memory_public, :boolean
    # ANNOUNCE-PLAN §3 — called off. Distinct from `delete_build`, which
    # leaves everyone holding a link to a 404: a cancelled event keeps its
    # page, tells its guests, cancels its calendar entries and folds on the
    # rail. Reversible — a host who calls it off by mistake gets it back.
    # Written ONLY through cancel_changeset.
    field :cancelled_at, :utc_datetime
    field :cancelled_reason, :string

    # AI-DOOR-PLAN — the first time somebody outside the hosting team opened
    # the event. Written once, by `Autogenesis.GuestsHaveIt.mark/3` alone (a
    # guarded UPDATE, so it can never move), never cleared.
    field :first_outside_open_at, :utc_datetime

    # IDEAS THAT FIT THE EVENT (owner, Sep 23 2026) – what `IdeasPass` read out
    # of a new event: %{"cards" => [card id…], "theme" => "…" | nil,
    # "media" => [%{"card", "title", "blurb", "request"}…]}. Written once, by
    # `ideas_changeset/2` alone; nil on older events (the catalog ranking).
    field :ideas, :map

    # Paused-generation clarification (subject-model question). Map shape:
    # %{"kind" => "subject_model", "options" => [...], "best_guess" => ...,
    #   "resume" => %{"user_context" => ..., "attachments" => ...},
    #   "asked_at" => iso8601}. nil when nothing is pending. Serialized to the
    # owner's launcher so the tile can re-show the question after a restart.
    field :pending_question, :map

    # GROUP-PICKS: the group is voting on the place. Written only through
    # `Autogenesis.GroupPicks.declare_place_vote/2`, which is what keeps the
    # page's vote block in step with it — deliberately NOT in @details_fields,
    # so no details write can flip it without the page following.
    field :place_vote, :boolean, default: false

    # RUN-IT-AGAIN — the event this one was run again FROM, or nil. Written
    # only by `Reuse.fork/3` (put on the insert, never cast from a client), and
    # nilified by the FK when the source is deleted: the copy is its own event.
    # Served in the build summary so a later pass can draw the lineage in
    # Memories; nothing draws it yet.
    field :forked_from_id, :integer

    # Per-viewer pin state, populated by list_builds/1 from the caller's
    # collaborator row (owned apps are never pinned — pin is for attached apps).
    # Virtual: not a builds column; the flag lives on the collaborators row.
    field :pinned, :boolean, virtual: true, default: false

    # Per-viewer: is the viewer a co-host of this event? Populated by
    # list_builds/1 so the home rail can offer a co-host the host tools the
    # server already lets them use (renaming the event). False elsewhere.
    field :cohost, :boolean, virtual: true, default: false

    # MEMORIES-PLAN §5 — this event reaches the viewer as a MEMORY ONLY: they
    # were on it when it happened and are no longer a member, so the tile and
    # the memory view are theirs and the live page is not. Populated by
    # Attendances.builds/1; false everywhere else, including for every build
    # the launcher lists.
    field :memory_only, :boolean, virtual: true, default: false

    belongs_to :owner, Autogenesis.Accounts.User

    has_many :app_versions, Autogenesis.Sandbox.AppVersion

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(build, attrs) do
    build
    |> cast(attrs, [:prompt, :raw_code, :title, :title_font, :owner_id, :icon])
    |> ensure_share_token()
    |> default_link_visibility()
    |> validate_required([:prompt])
    |> validate_length(:title_font, max: 80)
  end

  # ROUND-DAY-PLAN: who fixes a day that is not fixed.
  @day_by ~w(guests host)

  @doc """
  Lifecycle changeset — the ONLY write path for `lifecycle` /
  `lifecycle_param` (set by intake classification at creation and by the
  owner's explicit edit; kept out of the general changeset so arbitrary
  client attrs can never touch it). Pass `lifecycle: nil` to unclassify.
  """
  def lifecycle_changeset(build, attrs) do
    build
    |> cast(blank_to_nil(attrs), [:lifecycle, :lifecycle_param, :next_date, :lifecycle_end, :day_by, :skipped_dates])
    |> validate_inclusion(:lifecycle, valid_lifecycles())
    |> validate_length(:lifecycle_param, max: 80)
    |> validate_format(:next_date, ~r/^\d{4}-\d{2}-\d{2}$/, message: "must be an ISO date")
    |> validate_format(:lifecycle_end, ~r/^\d{4}-\d{2}-\d{2}$/, message: "must be an ISO date")
    |> validate_inclusion(:day_by, @day_by)
    |> validate_lifecycle_param()
    |> clear_next_date_unless_recurring()
    |> clear_end_unless_recurring()
    |> clean_skipped_dates()
  end

  @doc "The two answers to \"who picks the day\"."
  def day_by_values, do: @day_by

  @doc """
  WHO PICKS THE DAY on this event, with each shape's default: "guests" on an
  undecided event (what every tbd event meant before the column), "host" on a
  series whose day changes each round. nil where a day is fixed – nobody is
  picking anything.
  """
  def day_by(build) do
    stored = Map.get(build, :day_by)

    cond do
      Map.get(build, :lifecycle) == "tbd" ->
        if stored in @day_by, do: stored, else: "guests"

      Map.get(build, :lifecycle) == "recurring" and Autogenesis.Cadence.floating?(Map.get(build, :lifecycle_param)) ->
        if stored in @day_by, do: stored, else: "host"

      true ->
        nil
    end
  end

  @doc "Does the host announce the day (rather than guests voting on it)?"
  def host_announces?(build), do: day_by(build) == "host"

  @doc "Are guests voting on the day – an undecided event, or each round of a series?"
  def guests_vote?(build), do: day_by(build) == "guests"

  # Called-off rounds only mean something on a series; a dated or undecided
  # event has no rounds to skip. Kept sorted and unique, ISO days only.
  defp clean_skipped_dates(changeset) do
    if get_field(changeset, :lifecycle) == "recurring" do
      case get_change(changeset, :skipped_dates) do
        nil ->
          changeset

        days ->
          clean =
            days
            |> List.wrap()
            |> Enum.filter(&(is_binary(&1) and Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, &1)))
            |> Enum.uniq()
            |> Enum.sort()

          put_change(changeset, :skipped_dates, clean)
      end
    else
      if get_field(changeset, :skipped_dates) in [nil, []],
        do: changeset,
        else: put_change(changeset, :skipped_dates, [])
    end
  end

  # next_date only means something against a cadence; a dated event moves
  # its date through lifecycle_param itself.
  defp clear_next_date_unless_recurring(changeset) do
    if get_field(changeset, :lifecycle) == "recurring",
      do: changeset,
      else: put_change(changeset, :next_date, nil)
  end

  # SERIES-END §1: and the same for the end. A goal has a target and a tbd has
  # no day yet; only a repeat can stop repeating.
  #
  # MULTIDAY-PLAN §1: and a dated event can run several days. Its end is kept
  # only when it lands AFTER the first day – an end on or before it is "one
  # day", stored as nil so no reader ever meets a zero-length span – and a
  # span longer than @max_span_days is refused rather than trimmed, because a
  # silently shortened trip is worse than a clear "that's too long".
  @max_span_days 62
  def max_span_days, do: @max_span_days

  defp clear_end_unless_recurring(changeset) do
    case get_field(changeset, :lifecycle) do
      "recurring" ->
        changeset

      "dated" ->
        first = Autogenesis.Occurrence.date_of(get_field(changeset, :lifecycle_param))
        last = Autogenesis.Occurrence.date_of(get_field(changeset, :lifecycle_end))

        cond do
          is_nil(first) or is_nil(last) -> put_change(changeset, :lifecycle_end, nil)
          Date.compare(last, first) != :gt -> put_change(changeset, :lifecycle_end, nil)
          Date.diff(last, first) + 1 > @max_span_days ->
            add_error(changeset, :lifecycle_end, "an event can run at most #{@max_span_days} days")
          true -> changeset
        end

      _ ->
        put_change(changeset, :lifecycle_end, nil)
    end
  end

  # `goal` WAS HERE AND IS GONE (UX-AUDIT-9, owner, Sep 20 2026), with the
  # `drive` archetype it implied. A deadline is not a time an event happens
  # at — nobody is anywhere at 11:59pm on the 30th — so it failed the test
  # every other shape passes: a place and a time people are at together. See
  # `Autogenesis.Archetype.expects/1` for the full argument and for what
  # survives, which is the whole capability: `outcome_kind: "amount"` on a
  # DATED event is a fundraiser with a day, and that is what a fundraiser
  # attached to an occasion has always been.
  @valid_lifecycles ~w(dated recurring tbd)

  @details_fields ~w(start_time end_time location cost_per_person cost_currency capacity plus_ones_max rsvp_deadline rsvp_closed chat_closed guest_privacy guest_list photo_approval guest_photos check_in check_in_public per_day photo_drop retro reveal_at list_reveal_at arrival_note share_with open_to_ids invite_policy setting round_reset archetype outcome_kind outcome_target outcome_floor channel join_url payment payment_required time_zone memory_public language)a
  @settings ~w(outdoor indoor mixed unknown)
  @channels ~w(in_person virtual hybrid)
  @archetypes ~w(gathering series trip day_of decision)
  @outcome_kinds ~w(ready headcount amount decided kept)
  @round_resets ~w(next_day manual)

  @doc "Where the attendees are (VIRTUAL-PLAN §1). nil is the fourth state."
  def channels, do: @channels

  @doc "When a round ends by itself (ROUNDS-PLAN §2)."
  def round_resets, do: @round_resets

  @guest_privacies ~w(open rsvp approval)
  # OCCASION-PLAN §2: the same three rungs plus `hosts`. nil is the fourth
  # state and the default — "whatever the address gate says" — which is why
  # it is absent here rather than listed: validate_inclusion skips nil.
  @guest_lists ~w(open rsvp approval hosts)
  # PUBLIC-PAGE-PLAN: `everyone` is the widest rung – the host's public page
  # (mimi.example/<handle>) and their all-events website embed – and it
  # includes what `mutuals` shows, so friends and their friends still see it
  # on their home. Only a host puts an event there; Mimi's automatic actions
  # never do (`Manager`).
  @share_withs ~w(none friends mutuals people everyone)
  @shown_to_friends ~w(friends mutuals everyone)
  @shown_to_mutuals ~w(mutuals everyone)
  @invite_policies ~w(hosts members)

  @doc "The guest-privacy levels (who sees the address and who's going)."
  def guest_privacies, do: @guest_privacies

  @doc """
  The guest-LIST levels (who sees who's coming). nil is also valid and means
  "follow the address gate" — see `Autogenesis.GuestPrivacy.list_level/1`.
  """
  def guest_lists, do: @guest_lists

  @doc "The share_with audiences (who is shown the event on their home)."
  def share_withs, do: @share_withs

  @doc "The share_with values that show an event to the host's friends."
  def shown_to_friends, do: @shown_to_friends

  @doc "The share_with values that show an event to friends of friends."
  def shown_to_mutuals, do: @shown_to_mutuals

  @doc "Who may invite somebody (OCCASION-PLAN §3). See `Autogenesis.Invites.may_invite?/2`."
  def invite_policies, do: @invite_policies

  @doc "The event-details columns (HOST-PLAN §2), for whitelists and serializers."
  def details_fields, do: @details_fields

  # THE FLOOR (FLOOR-PLAN) cannot sit ABOVE the target. "Hoping for 12, off under 20" is
  # not a sentence anybody means, and the platform would act on it: the event
  # reaches its goal and is cancelled anyway, on the day, by itself. The one
  # incoherent pair worth refusing outright -- a floor on a kind that has no
  # number is merely ignored (Outcome.floor_number/1), which is the safe
  # direction, but this one fails LOUD because the safe direction does not
  # exist for it.
  # THE ONE NORMALIZER, shared with `users.content_language`, so a code the
  # platform stores on a person and a code it stores on an event are the same
  # kind of thing. The model may answer "Spanish" or "es" or "Español"; all
  # three land on "es".
  #
  # CLEARING IS KEPT, NOT DEFAULTED. `Language.normalize/1` answers "en" for
  # anything it does not recognise, which is right when something must be
  # chosen and wrong here — nil means "nobody has observed a language", and an
  # owner clearing the field is saying exactly that. Only a real value is
  # normalized.
  defp normalize_language(changeset) do
    case fetch_change(changeset, :language) do
      {:ok, v} when is_binary(v) and v != "" ->
        put_change(changeset, :language, Autogenesis.Language.normalize(v))

      _ ->
        changeset
    end
  end

  defp validate_floor(changeset) do
    floor = floor_num(get_field(changeset, :outcome_floor))
    target = floor_num(get_field(changeset, :outcome_target))

    if is_integer(floor) and is_integer(target) and floor > target do
      add_error(
        changeset,
        :outcome_floor,
        "cannot be higher than the target (#{floor} over #{target}) – the event would be called off after reaching its goal"
      )
    else
      changeset
    end
  end

  # NOT `num/1`: this module already has one, for coordinates, and adding
  # clauses to it silently truncated every lat/lon to a whole degree -- 41.9
  # became 41, which is 100km. Same name, same arity, different job.
  defp floor_num(v) when is_integer(v), do: v

  defp floor_num(v) when is_binary(v) do
    case Integer.parse(String.replace(String.trim(v), ~r/[^\d.\-]/, "")) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp floor_num(_), do: nil

  @doc "Where the event happens (CARE-PLAN §2a)."
  def settings, do: @settings

  @doc """
  The five occasion shapes (SKELETON §2). Intake, the host's Event details
  chips and `Autogenesis.Archetype` all defer here.
  """
  def valid_archetypes, do: @archetypes

  @doc "What DONE can look like (SKELETON §6). See `Autogenesis.Outcome`."
  def valid_outcome_kinds, do: @outcome_kinds

  @doc """
  Event-details changeset — the ONLY write path for the HOST-PLAN §2 columns
  (stamped at create from the whitelisted create payload; edited by the
  owner/co-host through set_event_details; rsvp_closed flipped by
  rsvp_close/open and the deadline sweep). Blank strings clear a field.
  """
  def details_changeset(build, attrs) do
    build
    |> cast(attrs |> blank_to_nil() |> clean_id_lists(), @details_fields)
    |> update_change(:start_time, &clean_time/1)
    |> update_change(:end_time, &clean_time/1)
    |> update_change(:cost_currency, &clean_currency/1)
    |> update_change(:location, &clean_location/1)
    |> validate_format(:start_time, ~r/^\d{2}:\d{2}$/, message: "must be HH:MM")
    |> validate_format(:end_time, ~r/^\d{2}:\d{2}$/, message: "must be HH:MM")
    |> validate_format(:rsvp_deadline, ~r/^\d{4}-\d{2}-\d{2}$/, message: "must be an ISO date")
    |> validate_number(:capacity, greater_than: 0, less_than: 100_000)
    |> validate_number(:plus_ones_max, greater_than_or_equal_to: 0, less_than_or_equal_to: 10)
    |> validate_number(:cost_per_person, greater_than_or_equal_to: 0, less_than: 1_000_000)
    |> validate_length(:cost_currency, is: 3)
    |> normalize_language()
    |> validate_floor()
    |> update_change(:join_url, &clean_join_url/1)
    |> validate_inclusion(:payment, Autogenesis.Payment.kinds())
    |> validate_inclusion(:channel, @channels)
    # VIRTUAL-PLAN §M2: a zone is refused AT THE WRITE rather than discovered
    # months later as a missing VTIMEZONE in somebody's calendar. The check
    # asks the configured time zone database, so it cannot drift from what
    # `Autogenesis.Zone` will actually be able to render.
    |> validate_change(:time_zone, fn :time_zone, z ->
      if Autogenesis.Zone.valid?(z), do: [], else: [time_zone: "is not a known time zone"]
    end)
    |> validate_length(:join_url, max: 500)
    |> validate_inclusion(:guest_privacy, @guest_privacies)
    |> validate_inclusion(:guest_list, @guest_lists)
    |> validate_format(:reveal_at, ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/,
      message: "must be an ISO8601 instant"
    )
    |> validate_format(:list_reveal_at, ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/,
      message: "must be an ISO8601 instant"
    )
    |> validate_length(:arrival_note, max: 400)
    |> validate_inclusion(:share_with, @share_withs)
    # THE PUBLIC PAGE IS SWITCHED ON (owner, Sep 27 2026): "Everyone – on my
    # public page" means nothing while there is no page, so it is refused here,
    # where every door writes (Settings, Ask Mimi's card, the desk's tap). An
    # event ALREADY set to it keeps it – switching the page off takes nothing
    # away, and it is back on the page when the switch is. One read, and only
    # when the value is moving to "everyone".
    |> validate_change(:share_with, fn :share_with, value ->
      if value == "everyone" and Map.get(build, :share_with) != "everyone" and
           not Autogenesis.PublicPages.on?(Autogenesis.Teams.host_id(build)),
         # TEAMS-PLAN §2: a team event goes on the TEAM's page.
         do: [
           share_with:
             if(is_integer(Map.get(build, :team_id)),
               do: "the team's public page is off – switch it on in the team's page in Profile settings first",
               else: "your public page is off – switch it on in Profile settings first"
             )
         ],
         else: []
    end)
    |> validate_inclusion(:invite_policy, @invite_policies)
    |> validate_length(:open_to_ids, max: 200)
    |> validate_inclusion(:setting, @settings)
    # PAST-PLAN §4: you cannot record something that has not happened. A
    # forthcoming event flipped to `retro` would read its INVITEES as people
    # who came (PAST-PLAN §3) and re-anchor both photo asks to its creation
    # day — so the rule lives here, where every write passes, and not only on
    # the create sheet's past-event door. TODAY COUNTS: a brunch added the same
    # afternoon really did happen. `build` is the persisted row (lifecycle is
    # never a details field, so it cannot be moving in this same changeset),
    # and at creation apply_creation_declarations writes the lifecycle FIRST,
    # which is the day this is judged against.
    |> validate_change(:retro, fn :retro, value ->
      if value == true and not day_has_passed?(build),
        do: [retro: "can only be set on a dated event whose day has passed"],
        else: []
    end)
    |> validate_inclusion(:round_reset, @round_resets)
    |> validate_inclusion(:archetype, @archetypes)
    |> validate_inclusion(:outcome_kind, @outcome_kinds)
    |> validate_length(:outcome_target, max: 40)
    |> validate_per_day()
  end

  # DAYS-AND-SLOTS-PLAN §A: every writer's per-day map becomes one shape
  # (`PerDay.normalize/1`), or the write is refused with the reason.
  defp validate_per_day(changeset) do
    case fetch_change(changeset, :per_day) do
      {:ok, value} ->
        case Autogenesis.PerDay.normalize(value) do
          # A day past the current span is never deleted by a write that
          # cannot see it (the span shortened by mistake and put back keeps
          # the host's choice) – only the days a writer can see are replaced.
          {:ok, clean} -> put_change(changeset, :per_day, Map.merge(Autogenesis.PerDay.beyond_span(changeset.data), clean))
          {:error, message} -> add_error(changeset, :per_day, message)
        end

      :error ->
        changeset
    end
  end

  # OCCASION-PLAN §3. Runs BEFORE cast, and that is the whole point: Ecto's
  # cast of `{:array, :integer}` rejects the WHOLE list on one unparseable
  # member, so a host who picked eight friends would lose all eight to one
  # stale id. An id list is not authored content — there is nothing to
  # preserve in a member that is not an id — so the bad ones are dropped and
  # the edit lands.
  #
  # (This used to sit in `update_change`, which runs after cast and therefore
  # could never see the string the comment claimed it handled.)
  defp clean_id_lists(attrs) when is_map(attrs) do
    Enum.reduce(["open_to_ids", :open_to_ids], attrs, fn key, acc ->
      case Map.fetch(acc, key) do
        {:ok, list} when is_list(list) -> Map.put(acc, key, clean_open_to(list))
        _ -> acc
      end
    end)
  end

  defp clean_id_lists(attrs), do: attrs

  # A list of account ids: integers, unique, no zeroes, capped by the
  # validation above. Accepts strings because a JSON payload from the client
  # may carry either.
  # A JOIN LINK IS A URL AND NOTHING ELSE.
  #
  # `http`/`https` only, and the scheme is checked rather than the shape,
  # because the dangerous values are the ones that LOOK like links —
  # `javascript:`, `data:` — and this string is handed to `open_url` on a
  # device. A bare "meet.google.com/abc" is the commonest thing a host types,
  # so it is repaired to https rather than refused: refusing it teaches them
  # the field is broken.
  #
  # Nil rather than an error on anything else, for the same reason
  # `clean_location` coerces: a details write must never fail the whole sheet
  # over one field, and a cleared field is a shape the host can see and fix.
  defp clean_join_url(nil), do: nil

  defp clean_join_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" ->
        nil

      String.match?(trimmed, ~r{^https?://\S+$}i) ->
        trimmed

      # No scheme at all, and it looks like a host: assume https.
      # NOTE the quantifier is written [a-z][a-z]+ rather than [a-z]{2,}: the
      # ~r{} delimiters are BRACES, so a {2,} inside closes the regex early and
      # the file stops parsing three tokens later.
      String.match?(trimmed, ~r{^[\w.-]+\.[a-z][a-z]+(/\S*)?$}i) ->
        "https://" <> trimmed

      true ->
        nil
    end
  end

  defp clean_join_url(_), do: nil

  defp clean_open_to(ids) when is_list(ids) do
    ids
    |> Enum.map(fn
      n when is_integer(n) -> n
      s when is_binary(s) -> case Integer.parse(s) do
                               {n, ""} -> n
                               _ -> nil
                             end
      _ -> nil
    end)
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> Enum.uniq()
  end

  defp clean_open_to(_), do: []

  @doc false
  # PAST-PLAN §4 — has the event's own day arrived? Only a `dated` event has
  # a day to have passed: a recurring/goal/tbd page is out of scope
  # (PAST-PLAN §7) and answers false, which is what refuses `retro` on it.
  # An unparseable param also answers false — refusing an incoherent claim is
  # the safe direction, since the only cost is the host not getting a record
  # page, where the other direction mislabels who came.
  #
  # PUBLIC so the create sheet's past-event door can refuse a future date at
  # the door with THIS function rather than a second copy of the rule. It
  # takes the shape, not the row, so the door can ask it about a declaration
  # that has not been written yet: %{lifecycle: "dated", lifecycle_param: iso}.
  #
  # MULTIDAY-PLAN §2: the day that must have arrived is the LAST one. A trip
  # that started yesterday and ends tomorrow is still happening, and flagging
  # it retro would turn everyone invited into people who came while they are
  # still deciding. `lifecycle_end` is read when the shape carries it (the
  # door may pass it too); without it this is the one-day rule it was.
  def day_has_passed?(%{lifecycle: "dated", lifecycle_param: p} = build) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} ->
        last = Autogenesis.Occurrence.last_day(build) || d
        Date.compare(last, Date.utc_today()) != :gt

      _ ->
        false
    end
  end

  def day_has_passed?(_), do: false

  defp blank_to_nil(attrs) when is_map(attrs) do
    Map.new(attrs, fn
      {k, ""} -> {k, nil}
      {k, v} when is_binary(v) -> {k, String.trim(v)}
      pair -> pair
    end)
  end

  defp clean_time(nil), do: nil

  defp clean_time(t) when is_binary(t) do
    # Accept "7:00", "19:00", "07:00 " → "HH:MM"; anything else stays for the
    # format validator to reject.
    case Regex.run(~r/^(\d{1,2}):(\d{2})$/, String.trim(t)) do
      [_, h, m] ->
        hi = String.to_integer(h)
        mi = String.to_integer(m)
        if hi in 0..23 and mi in 0..59, do: :io_lib.format("~2..0B:~2..0B", [hi, mi]) |> to_string(), else: t

      _ ->
        t
    end
  end

  defp clean_time(t), do: t

  defp clean_currency(nil), do: nil
  defp clean_currency(c) when is_binary(c), do: c |> String.trim() |> String.upcase()
  defp clean_currency(c), do: c

  # Only the keys the platform reads; strings trimmed and capped, coords as
  # numbers or dropped. An empty map (no name) clears the location.
  defp clean_location(nil), do: nil

  defp clean_location(loc) when is_map(loc) do
    name = str(loc["name"] || loc[:name], 120)
    address = str(loc["address"] || loc[:address], 240)
    lat = num(loc["lat"] || loc[:lat])
    lon = num(loc["lon"] || loc[:lon])

    if name == nil and address == nil do
      nil
    else
      %{"name" => name || address, "address" => address, "lat" => lat, "lon" => lon}
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()
    end
  end

  defp clean_location(_), do: nil

  defp str(nil, _), do: nil

  defp str(s, max) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> String.slice(t, 0, max)
    end
  end

  defp str(_, _), do: nil

  defp num(n) when is_number(n), do: n

  defp num(s) when is_binary(s) do
    case Float.parse(s) do
      {f, ""} -> f
      _ -> nil
    end
  end

  defp num(_), do: nil

  @doc "The lifecycle vocabulary — intake, sandbox and doctrine defer here."
  def valid_lifecycles, do: @valid_lifecycles

  # DECIDE TOGETHER IS NOT A TIME SHAPE — it is a missing PARAMETER, and it
  # can be missing from more than one shape. "We're doing this on a day, the
  # group picks which" and "we're doing this weekly, the group picks which
  # night" are the same sentence about two different shapes, and the platform
  # could only say the first.
  #
  # So `tbd` keeps being the lifecycle (the date genuinely is not decided, and
  # fifty-odd behaviours key on that — the rail carries it off the date spine,
  # the sweeper skips it, there is no .ics to hand out) and its PARAM now names
  # the shape it is on its way to becoming. Which settles the one thing the
  # platform actually needs from it: WHICH INSTRUMENT the page owes.
  #
  #   nil / ""     "dated"  — the default, and what every tbd event before
  #                          this shipped meant. A DatePoll settles a DAY.
  #   "recurring"           — an AvailabilityGrid settles a repeating SLOT,
  #                          and its lock-in writes weekly:<dow>.
  #
  #   "several"             — MULTIDAY-PLAN §5: a dated event that runs
  #                          SEVERAL days, the group picks which (a weekend
  #                          away). The same DatePoll, whose candidates are
  #                          ranges; its lock-in writes the first day AND the
  #                          last. Reads as "dated" everywhere the instrument
  #                          is chosen – only the poll's own flavour differs.
  #
  # Both locks already exist and neither is gated on the lifecycle, so this
  # names an arrangement the engine was already capable of.
  @tbd_targets ~w(dated recurring several)

  @doc "The params a `tbd` event may carry (what it is on its way to)."
  def tbd_targets, do: @tbd_targets

  @doc """
  What a `tbd` event is deciding: "dated" (which day – or which run of days,
  see `tbd_several?/1`) or "recurring" (which repeating slot). Defaults to
  "dated", so every event that existed before the param carried anything
  reads exactly as it did.
  """
  def tbd_target(build) do
    case Map.get(build, :lifecycle_param) do
      "several" -> "dated"
      p when p in @tbd_targets -> p
      _ -> "dated"
    end
  end

  @doc "Is a `tbd` event picking a run of days (a weekend) rather than one day?"
  def tbd_several?(build),
    do: Map.get(build, :lifecycle) == "tbd" and Map.get(build, :lifecycle_param) == "several"

  @doc """
  A DECLARED time shape settled against the parameter that came with it —
  the one rule both creation doors ask before writing a lifecycle, and the
  reason it takes the SHAPE rather than a build: it is asked about a
  declaration nothing has written yet.

  A RECURRING EVENT WITH NO CADENCE IS THE ONE UNWRITABLE SHAPE. `Occurrence`
  has nothing to project from it, so the rail cannot place it, the sweeper
  cannot roll it over, epochs cannot reset and `NextUp` has no next one to
  show — while `Shape.watch` goes on requiring the block, because the rule it
  reads is the lifecycle alone. `carry_template_shape` already said as much
  ("worse than staying unclassified") and picked the wrong alternative:
  staying unclassified is not the only other option, and never was.

  `tbd` with the target it was heading for says the true thing instead — "it
  repeats, the group is picking which day" — and the engine already knows what
  to do with it: `tbd_target/1` routes it to the AvailabilityGrid, whose
  lock-in writes the cadence this declaration was missing. That is the create
  sheet's own two halves, held apart: the SHAPE is declared, the PARAMETER is
  still owed.

  Every other shape is written as declared. A `dated` event with no day and a
  `goal` with no deadline are both honest, both readable, and both one host
  tap from complete — and `dated`-with-no-day in particular is a state
  `Reuse.fork` creates on purpose ("a dated event becomes a dated event with
  no date, which is what the host is about to set"). Turning those into `tbd`
  would tell the desk a group is voting when nobody is.
  """
  def settle_declaration(lifecycle, param)

  def settle_declaration("recurring", param) do
    if is_binary(param) and Autogenesis.Cadence.valid?(param),
      do: {"recurring", param},
      else: {"tbd", "recurring"}
  end

  def settle_declaration(lifecycle, param), do: {lifecycle, param}

  # Param shape per lifecycle. Only "recurring" gets a HARD check (a garbage
  # cadence would poison every projection downstream — rail, sweeper, epochs);
  # dated/goal params stay soft because the sweeper already skips unparseable
  # dates gracefully and a numeric-vs-date goal param is legitimate either way.
  defp validate_lifecycle_param(changeset) do
    lifecycle = get_field(changeset, :lifecycle)
    param = get_field(changeset, :lifecycle_param)

    case {lifecycle, param} do
      {"recurring", p} when is_binary(p) and p != "" ->
        if Autogenesis.Cadence.valid?(p),
          do: changeset,
          else: add_error(changeset, :lifecycle_param, "is not a valid cadence")

      # A tbd param is a closed vocabulary, so it gets a HARD check
      # for the same reason the cadence does: it decides which instrument the
      # page is required to carry, and a typo would quietly ask for the wrong
      # one — or for nothing at all.
      {"tbd", p} when is_binary(p) and p != "" ->
        if p in @tbd_targets,
          do: changeset,
          else:
            add_error(
              changeset,
              :lifecycle_param,
              "must be one of: #{Enum.join(@tbd_targets, ", ")}"
            )

      _ ->
        changeset
    end
  end

  @doc """
  ANNOUNCE-PLAN §1 — the ONLY write path for the change-notice columns.
  `announced` is set by `Autogenesis.Announce` alone (on the first material
  change, and by anything that tells the audience); `revision` only ever goes
  up, because a calendar client treats a SEQUENCE that goes backwards as a
  stale message and drops it on the floor.

  UX-AUDIT-5 M2: `day_moved_at` rides the same write – it is stamped by the
  same comparison, in the same place, as the watermark (`Autogenesis.DayMove`).
  """
  def announce_changeset(build, attrs) do
    build
    |> cast(attrs, [:announced, :revision, :day_moved_at])
    |> validate_number(:revision, greater_than_or_equal_to: 0)
    |> keep_revision_monotonic()
  end

  @doc "The ONLY write path for `ideas` (`Autogenesis.IdeasPass`, already normalized)."
  def ideas_changeset(build, attrs), do: cast(build, attrs, [:ideas])

  @doc """
  VISUAL-PLAN — the ONLY write path for the motif columns. Written by
  `Autogenesis.Workers.MotifRunner` after generation, and by the owner picking
  a held alternate. The spec itself is validated by `Motif.parse/1` before it
  ever reaches here; this is storage, not a second validator.
  """
  def motif_changeset(build, attrs) do
    build
    # `empty_values: []` is load-bearing, not tidiness. Ecto treats "" as a
    # MISSING value by default and drops it, and an empty `motif_display` is
    # the host taking their word off the artwork — a real value, and one that
    # has to be distinguishable from never having typed anything, or clearing
    # it would silently fall back to the display the model declared.
    |> cast(attrs, [:motif, :motif_options, :motif_variant, :motif_display, :motif_display_style, :cover_image, :cover_height, :cover_focus, :cover_credit, :cover_ratio, :cover_tone],
      empty_values: []
    )
    |> validate_inclusion(:motif_variant, Autogenesis.Motif.variants())
    |> validate_inclusion(:cover_height, Autogenesis.Motif.cover_heights())
    |> validate_length(:motif_display, max: Autogenesis.Motif.Display.max_length())
  end

  @doc """
  MEMORIES-PLAN §4 — the ONLY write path for the pinned memories cover.

  Owner-gated at the channel, and deliberately NOT part of `motif_changeset/2`:
  the motif columns are the event's generated visual identity, while this is a
  choice about one photograph the guests contributed. `nil` unpins, which is
  how a host gets the automatic precedence back.

  The ref is not validated against the page's rows here. A pin that no longer
  resolves is not an error — it is a picture somebody deleted — and the cover
  falls through to the next link, so validating it would only turn a graceful
  fallback into a rejected write.
  """
  def memory_pin_changeset(build, attrs) do
    build
    |> cast(attrs, [:memory_pin], empty_values: [])
    |> update_change(:memory_pin, &trim_pin/1)
    |> validate_length(:memory_pin, max: 200)
  end

  # Its own name rather than a clause on `blank_to_nil/1` above: that one takes
  # the whole attrs map, and a second arity-1 clause on a different shape half a
  # file away is how a helper comes to mean two things.
  defp trim_pin(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      t -> t
    end
  end

  defp trim_pin(v), do: v

  defp keep_revision_monotonic(changeset) do
    case {changeset.data.revision, get_change(changeset, :revision)} do
      {current, new} when is_integer(current) and is_integer(new) and new < current ->
        put_change(changeset, :revision, current)

      _ ->
        changeset
    end
  end

  @doc """
  ANNOUNCE-PLAN §3 — the ONLY write path for called-off. `cancelled_at: nil`
  restores the event; the reason travels with the cancellation and is the
  HOST's own words (optional — Mimi never invents one, because a made-up
  "something came up" in the host's name is the platform speaking for them).
  """
  def cancel_changeset(build, attrs) do
    build
    |> cast(attrs, [:cancelled_at, :cancelled_reason])
    |> update_change(:cancelled_reason, fn
      r when is_binary(r) -> r |> String.trim() |> String.slice(0, 280)
      other -> other
    end)
    |> clear_reason_when_restored()
  end

  defp clear_reason_when_restored(changeset) do
    if get_field(changeset, :cancelled_at) == nil,
      do: put_change(changeset, :cancelled_reason, nil),
      else: changeset
  end

  @doc """
  Subject-model / clarification changeset. The ONLY write path for
  `subject_model` and `pending_question` — kept out of the general changeset so
  an arbitrary attrs map from a client push can never set either. Pass
  `pending_question: nil` to clear a pending question.
  """
  def question_changeset(build, attrs) do
    build
    |> cast(attrs, [:subject_model, :pending_question])
    |> validate_inclusion(:subject_model, @valid_subject_models)
  end

  def visibility_changeset(build, attrs) do
    build
    |> cast(attrs, [:visibility, :door_domain])
    |> validate_required([:visibility])
    |> validate_inclusion(:visibility, @valid_visibilities,
      message: "must be one of: #{Enum.join(@valid_visibilities, ", ")}"
    )
    |> update_change(:door_domain, &(&1 |> String.trim() |> String.downcase()))
    |> validate_length(:door_domain, max: 253)
    # The domain rung opens to SOMEWHERE: never without its domain.
    |> then(fn cs ->
      if get_field(cs, :visibility) == "domain" and get_field(cs, :door_domain) in [nil, ""],
        do: add_error(cs, :door_domain, "needs a domain"),
        else: cs
    end)
  end

  # Every build carries a share token from birth (new builds; migrated rows are
  # backfilled by the VisibilityLadder migration).
  defp ensure_share_token(changeset) do
    case get_field(changeset, :share_token) do
      token when is_binary(token) and token != "" -> changeset
      _ -> put_change(changeset, :share_token, Autogenesis.Visibility.mint_token())
    end
  end

  # EVENTS PIVOT (Phase 1): a NEW app-kind build is born on the "link" rung —
  # guest-by-possession, the unguessable /e/<token> URL is the invite. Set
  # here (not via attrs) because :visibility is deliberately not in the cast
  # list — a client attrs map must never choose visibility; the platform does.
  # Updates (build.id present) are untouched — visibility changes go through
  # visibility_changeset only.
  defp default_link_visibility(changeset) do
    if get_field(changeset, :id) == nil do
      put_change(changeset, :visibility, "link")
    else
      changeset
    end
  end

  @doc """
  Claim/change the build's custom address. Lowercased; 3–40 chars of a–z, 0–9,
  and hyphens (not leading/trailing); not a reserved word; globally unique.
  A blank slug REMOVES the custom address.
  """
  def slug_changeset(build, attrs) do
    build
    |> cast(attrs, [:slug], empty_values: [])
    |> update_change(:slug, &normalize_slug/1)
    |> validate_format(:slug, ~r/\A[a-z0-9]([a-z0-9-]{1,38}[a-z0-9])\z/,
      message: "use 3–40 letters, numbers, or hyphens"
    )
    |> validate_exclusion(:slug, @reserved_slugs, message: "that name is reserved")
    |> unique_constraint(:slug)
  end

  @doc "Slugs that may not be claimed (shadow infrastructure)."
  def reserved_slugs, do: @reserved_slugs

  defp normalize_slug(nil), do: nil
  defp normalize_slug(s) when is_binary(s) do
    case s |> String.trim() |> String.downcase() do
      "" -> nil
      v -> v
    end
  end
  defp normalize_slug(other), do: other
end
