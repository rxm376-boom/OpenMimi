defmodule Autogenesis.Words do
  @moduledoc """
  WORDS-PLAN — every sentence Mimi sends a guest without a tap, in ONE table
  the host can read, change and test.

  ## Why one table

  Until this, the words lived where they were sent from: the countdown in
  `LifecycleSweeper`, the room's crossings in `Room.line/2`, the weather
  drafts in `Watchers`, the waitlist line in `Manager` — nine modules, each
  with its own string, and no way for a host to see any of them before a guest
  did. "Runs by itself" said WHAT ran and never what it SAID, while the jobs
  screen told the host "Words to guests are always ones you approved", which
  was not true of a single one of these.

  The contract lives in `@entries`, read by the senders (which call `text/3`)
  AND by the host's sheet (`for_row/2`), so what a host previews and what a
  guest receives cannot come apart.

  ## The entry

      {id, %{row:, label:, default:, slots:, via:, tail:}}

    * `row` — the "Runs by itself" row the sentence belongs to, so the sheet
      opens from the thing the host already recognises.
    * `default` — Mimi's own words, `{slot}`s filled by the platform.
    * `slots` — the only names a host's text may use. Anything else in braces
      is refused at `set/3`, never silently printed to a guest.
    * `via` — how it reaches a guest, which decides what the preview wears:
      `:notify` (in-app/email through `notify_all`, stamped "Mimi, for host:"
      by `Attribution`), `:chat` (a room row signed Mimi, no prefix), `:push`
      (a device push titled with the event's name, no prefix).
    * `tail` — what the PLATFORM appends and a host cannot remove: the start
      time, the first agenda item, the photo ask. Shown in the preview, never
      in the editable text, because it is a fact rather than a phrasing.

  ## Two kinds of row the table does not own

    * `watch:coverage` already had host-approved words in its own settings
      (`Care`). It is a DELEGATE here: the sheet reads and writes that same
      row, so there is still one place its words live. (`watch:chase` was the
      other until ASKING-PLAN, Sep 25 2026 – its asks are ordinary entries now.)

  ## Mimi's words for one event (ASKING-PLAN §2)

  An entry marked `voice: true` may be rewritten for ONE event by
  `Autogenesis.VoicePass`, in the occasion's tone, and kept in the same row
  under `"voiced"`. What a guest gets is the host's words, else Mimi's for
  this event, else the table's. The pass cannot drop a fill-in, and the
  delicate, factual and money lines are never marked.
    * `auto:*` rows — automations the model baked into the page — carry their
      words in the page tree. `Automations.messages/3` and `set_message/5` own
      that write; this module only lists them beside everything else.

  Host text is stored per event in the Store row `"words"`; a text equal to
  Mimi's default is not stored, so a later change to a default still reaches
  every event that never changed it.
  """

  require Logger

  alias Autogenesis.{Attribution, Sandbox}

  @store_key "words"
  @max 320

  # ── the table ──────────────────────────────────────────────────────────────
  #
  # Ordered as a host reads a row's sheet: first thing sent, first. En dashes
  # throughout — this is product copy.
  @entries [
    # THE COUNTDOWN (LifecycleSweeper, ArchiveActivity)
    # UX-AUDIT-12 M2 (Sep 26 2026): a host can move these three to another
    # day, so how soon it is is a fill-in (`MessageTimes.how_soon/1`) – "is a
    # week away" unless the host moved it, then "is in 5 days".
    {"arc.d7", %{row: "arc", label: "A week out", default: "📅 {title} is {how_soon}", slots: ~w(title how_soon), via: :notify, voice: true}},
    {"arc.d1",
     %{row: "arc", label: "The day before", default: "⏰ {title} is {how_soon}", slots: ~w(title how_soon), via: :notify, tail: :time, voice: true}},
    {"arc.commitments",
     %{
       row: "arc",
       label: "The day before, for people who took something on",
       default: "Quick reminder – {commitments}.",
       slots: ~w(commitments),
       via: :notify,
       voice: true
     }},
    # DAYS-AND-SLOTS-PLAN §B9: to each person, before their OWN time – the
    # shift, the slot, the seating they took – when the list says when.
    # Timed by `MessageTimes` ("soon", minutes before).
    {"arc.soon",
     %{
       row: "arc",
       label: "Before each person's own time – a shift, a slot they booked",
       default: "Coming up at {time}: {commitments}.",
       slots: ~w(title time commitments),
       via: :notify,
       voice: true
     }},
    {"arc.d0",
     %{row: "arc", label: "On the day", default: "🎉 {title} is {how_soon}", slots: ~w(title how_soon), via: :notify, tail: :time_agenda, voice: true}},
    # MULTIDAY-PLAN (Sep 19 2026): each morning of a several-day event after
    # the first, and only when the schedule has something on that day. The
    # place is the tail, split by the address gate like the day-of line's.
    {"arc.daily",
     %{
       row: "arc",
       label: "Each morning of a several-day event, when the schedule has something on",
       default: "Day {day_number} of {title} – {first_up}",
       slots: ~w(title day_number days first_up),
       via: :notify,
       tail: :place,
       voice: true
     }},
    {"arc.wrap",
     %{row: "arc", label: "The day after", default: "That's a wrap on {title}", slots: ~w(title), via: :notify, tail: :after, voice: true}},
    # UX-AUDIT-8 H2. The day-after line a REPEATING event never had. A weekly
    # event is the shape with the most rounds to remember and the strongest
    # reason to come back for them – twelve Thursdays is a better memory than
    # one – and it was the one shape the after-loop was not wired to.
    # `tail: :after` is what carries the ask (`Archetype.afterwards/1`), which
    # is why the `series` answer in that table finally has a way to be read.
    {"arc.round_wrap",
     %{
       row: "arc",
       label: "The day after each one",
       default: "That's a wrap on this {round_label} of {title}",
       slots: ~w(title round_label),
       via: :notify,
       tail: :after,
       voice: true
     }},
    {"arc.series_wrap.rounds",
     %{
       row: "arc",
       label: "When a series has run its course",
       default: "That's a wrap on {title} – {rounds} {rounds_label}, and that's the lot",
       slots: ~w(title rounds rounds_label),
       via: :notify,
       voice: true
     }},
    {"arc.series_wrap.last",
     %{
       row: "arc",
       label: "When a series ends after one round",
       default: "That's a wrap on {title} – that was the last one",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    # UX-AUDIT M4: the moment a held-back address opens. The street itself is
    # the tail (the platform's fact, sent only to people the gate admits).
    {"arc.reveal",
     %{row: "arc", label: "When the address is revealed", default: "📍 The address for {title} is up", slots: ~w(title), via: :notify, tail: :place}},
    {"arc.photos_added.one",
     %{row: "arc", label: "When a photo is added", default: "A photo was added to {title}.", slots: ~w(title), via: :push}},
    {"arc.photos_added.many",
     %{
       row: "arc",
       label: "When several photos are added",
       default: "{count} photos were added to {title}.",
       slots: ~w(count title),
       via: :push
     }},
    # UX-AUDIT-4 M1 (Sep 19 2026): THE COUNTDOWN, BY WHERE EACH PERSON STANDS.
    # The lines above go to the people coming (and the wrap to the people who
    # came). Everybody else hears their own line, never with the street: the
    # waitlist hears its place in line, and somebody waiting on the host hears
    # that. Each is switchable, and goes quiet with its milestone.
    #
    # The maybes and the people who never answered had their own line here too
    # ("… is a week away – are you coming?", "… is tomorrow – are you
    # coming?"). ASKING-PLAN (Sep 25 2026) made those the ASKS – one schedule
    # that fits the event, `ask.*` below – because the countdown and "Let
    # Mimi chase" were asking the same people the same question, sometimes the
    # same morning. A host who had rewritten one keeps their words: they carry
    # to the ask that replaced it (`legacy_host_text/3`).
    {"arc.d7.waitlist",
     %{
       row: "arc",
       label: "A week out, to people on the waitlist",
       default: "📅 {title} is a week away – you're \#{position} on the waitlist, we'll tell you the moment a spot opens",
       slots: ~w(title position),
       via: :notify
     }},
    {"arc.d1.waitlist",
     %{
       row: "arc",
       label: "The day before, to people on the waitlist",
       default: "⏰ {title} is tomorrow – you're \#{position} on the waitlist, we'll tell you the moment a spot opens",
       slots: ~w(title position),
       via: :notify
     }},
    {"arc.d0.waitlist",
     %{
       row: "arc",
       label: "On the day, to people on the waitlist",
       default: "⏳ {title} is today – you're still \#{position} on the waitlist, we'll tell you the moment a spot opens",
       slots: ~w(title position),
       via: :notify
     }},
    {"arc.d7.pending",
     %{
       row: "arc",
       label: "A week out, to people waiting for you to let them in",
       default: "📅 {title} is a week away – your host hasn't confirmed you yet",
       slots: ~w(title),
       via: :notify
     }},
    {"arc.d1.pending",
     %{
       row: "arc",
       label: "The day before, to people waiting for you to let them in",
       default: "⏰ {title} is tomorrow – your host hasn't confirmed you yet",
       slots: ~w(title),
       via: :notify
     }},
    {"arc.d0.pending",
     %{
       row: "arc",
       label: "On the day, to people waiting for you to let them in",
       default: "⏳ {title} is today – your host hasn't confirmed you yet",
       slots: ~w(title),
       via: :notify
     }},
    # The waitlist used to end in silence. The morning after the event's last
    # day, to anybody still in line; on a series, when the round rolls over
    # (beside the round's own "the waitlist starts fresh").
    #
    # UX-AUDIT-6 H1: it promised "We'll let you know about the next one" and
    # nothing ever did. Now the event it opens offers "Hear about <host>'s
    # next events" (`HostAudience`), and the line says where that is.
    {"arc.waitlist_closed",
     %{
       row: "arc",
       label: "When the waitlist doesn't clear",
       default: "Sorry – no spot opened for {title} this time. Open it to hear about {host}'s next one.",
       slots: ~w(title host),
       via: :notify
     }},

    # THE ROOM (Room.line/2)
    {"room.poll.date",
     %{row: "room:poll", label: "When the date is set", default: "The date is set – {date}.", slots: ~w(date), via: :chat}},
    {"room.rsvp.deadline",
     %{row: "room:rsvp", label: "The day before RSVPs close", default: "Last call – RSVPs close tomorrow.", slots: [], via: :chat}},
    {"room.rsvp.closed",
     %{row: "room:rsvp", label: "When RSVPs close", default: "RSVPs are closed now.", slots: [], via: :chat}},
    {"room.rsvp.going",
     %{
       row: "room:rsvp",
       label: "At 5, 10, 25, 50 and 100 coming",
       default: "{count} people are coming.",
       slots: ~w(count),
       via: :chat
     }},
    {"room.rsvp.spots.many",
     %{row: "room:rsvp", label: "At 5 and 3 spots left", default: "{count} spots left.", slots: ~w(count), via: :chat}},
    {"room.rsvp.spots.one", %{row: "room:rsvp", label: "At one spot left", default: "One spot left.", slots: [], via: :chat}},
    {"room.rsvp.full",
     %{row: "room:rsvp", label: "When it's full", default: "That was the last spot – we're full.", slots: [], via: :chat}},
    {"room.claims.left.many",
     %{
       row: "room:claims",
       label: "As the list empties",
       # Named (walk, Journey 35: a race's marshal posts were "10 things left
       # on the list"): {list} is the list's own name, else "the list".
       default: "{count} still open on {list}.",
       slots: ~w(count list),
       via: :chat
     }},
    {"room.claims.left.one",
     %{row: "room:claims", label: "With one thing left", default: "One still open on {list}.", slots: ~w(list), via: :chat}},
    {"room.claims.full",
     %{
       row: "room:claims",
       label: "When everything's claimed",
       default: "Everything on {list} is spoken for.",
       slots: ~w(list),
       via: :chat
     }},
    {"room.conditions.rain",
     %{
       row: "room:conditions",
       label: "When rain looks likely",
       default: "Rain looks likely – a {chance}% chance on the day.",
       slots: ~w(chance),
       via: :chat
     }},
    {"room.conditions.heat",
     %{
       row: "room:conditions",
       label: "When it's going to be hot",
       default: "It's going to be hot – {high} on the day.",
       slots: ~w(high),
       via: :chat
     }},
    {"room.archive.one", %{row: "room:archive", label: "When a photo lands", default: "A photo landed.", slots: [], via: :chat}},
    {"room.archive.many",
     %{row: "room:archive", label: "When photos land", default: "{count} photos landed.", slots: ~w(count), via: :chat}},
    {"room.epochs",
     %{
       row: "room:epochs",
       label: "When the next round opens",
       default: "{round_label} {round} is open.",
       slots: ~w(round_label round),
       via: :chat
     }},

    # EVERY MESSAGE A GUEST CAN RECEIVE IS HERE (owner, Sep 17 2026: "every
    # message should be editable"). The ones below were assembled per case in
    # their own modules – the change notice, the plan for tomorrow, the
    # reminders, the invitation, "you're in", Mimi's hello – so a host could
    # read them only when one was due, and never change them. The FACTS in them
    # (what changed, when, the calendar link, what each person is bringing) are
    # still the platform's, as slots; everything around them is the host's.

    # CHANGES, CALLING IT OFF, BACK ON (Announce)
    #
    # UX-AUDIT-4 H2 (owner, Sep 19 2026): no calendar sentence in any of the
    # three, and no web address – these go out as pushes and chat lines too.
    # The calendar update rides the EMAIL as an attached entry (`Announce`
    # attaches it per recipient), with no sentence about it. The `{calendar}`
    # slot is gone with it; a host's saved text that still names it fills
    # empty, the way any unfilled slot does.
    {"announce.change",
     %{
       row: "watch:announce",
       label: "When you change the day, time or place",
       default: "Change of plan for {title} – {changes}. {address} {still_stands}",
       slots: ~w(title changes address still_stands),
       via: :notify
     }},
    # UX-AUDIT-5 M2 (owner, Sep 19 2026): a yes to Friday is not a yes to
    # Saturday. When the DAY moves, the notice ends with this question instead
    # of "your answer still stands" (it fills `{still_stands}` above), its
    # email carries the answer buttons, and the RSVP card asks it of anyone
    # whose yes came before the move. `via: :event` – it is also read on the
    # event itself, so the preview wears no stamp.
    {"announce.change.still_coming",
     %{
       row: "watch:announce",
       label: "When the day moves, the question it asks",
       default: "Still coming on {date}?",
       slots: ~w(date),
       via: :event,
       max: 120
     }},
    {"announce.cancel",
     %{
       row: "notice:off",
       label: "When you call it off",
       default: "{title} is off. {reason} {was_when} Sorry for the change of plan.",
       slots: ~w(title reason was_when),
       via: :notify
     }},
    {"announce.restore",
     %{
       row: "notice:off",
       label: "When it's back on",
       default: "{title} is back on. {when} Your answer still stands.",
       slots: ~w(title when),
       via: :notify
     }},
    # ROUND-DAY-PLAN (Sep 22 2026). One round of a series is off – the host's
    # note, if they wrote one, is a slot and stays verbatim; `next` is the one
    # after it ("The next one is Thu, Oct 9."), or that the next day will be
    # announced on a series whose day changes.
    {"announce.round_off",
     %{
       row: "notice:off",
       label: "When you call off one of them",
       default: "{title} is off on {day}. {note} {next}",
       slots: ~w(title day note next),
       via: :notify
     }},
    {"announce.round_off.subject",
     %{row: "notice:off", label: "Subject, when you call off one of them", default: "{title} – off on {day}", slots: ~w(title day), via: :email, max: 120}},
    # ROUND-DAY-PLAN §2: the day arrives – a date to be announced, or this
    # round's day on a series whose day changes. An announcement, not a
    # change of plan: nobody was holding a different day. `question` asks
    # the people who said yes before there was a day whether they still can.
    {"announce.day",
     %{
       row: "watch:announce",
       label: "When you set the day",
       default: "{title} is on {day}. {still_coming}",
       slots: ~w(title day still_coming),
       via: :notify
     }},
    {"announce.day.subject",
     %{row: "watch:announce", label: "Its email subject, when you set the day", default: "{title} – it's on {day}", slots: ~w(title day), via: :email, max: 120}},
    # UX-AUDIT-4 L3: the three notices' email subjects were literals in
    # `Announce` – and the subject of a call-off is the one line every guest
    # reads. Each sits in its message's own row.
    {"announce.change.subject",
     %{row: "watch:announce", label: "Its email subject", default: "{title} – change of plan", slots: ~w(title), via: :email, max: 120}},
    {"announce.cancel.subject",
     %{row: "notice:off", label: "Subject, when you call it off", default: "{title} – it's off", slots: ~w(title), via: :email, max: 120}},
    {"announce.restore.subject",
     %{row: "notice:off", label: "Subject, when it's back on", default: "{title} – back on", slots: ~w(title), via: :email, max: 120}},

    # THE DAY BEFORE (Watchers.roundup / Commitments)
    {"roundup.plan",
     %{
       row: "watch:roundup",
       label: "The plan for tomorrow, to everyone coming",
       default: "{when} {details} {schedule} {still_to_sort} {rides} See you there.",
       slots: ~w(when details schedule still_to_sort rides),
       via: :notify,
       voice: true
     }},
    {"nudge.reminder",
     %{
       row: "watch:nudge",
       label: "To each person who took something on",
       default: "Quick reminder – {commitments}. {when} {details}",
       slots: ~w(commitments when details),
       via: :notify,
       voice: true
     }},
    # ASSISTANT-BLUEPRINT §3.2 (Sep 21 2026): "Handle it all" means all. Each
    # job Mimi can now do by herself has its words here, where the host can
    # read, change and test them like every other message – a template, never
    # a model writing to a guest.
    {"maybes.ask",
     %{
       row: "watch:maybes",
       label: "To the maybes, a few days out",
       default: "{title} is coming up – can you let us know if you're in? It helps us plan.",
       slots: ~w(title when),
       via: :notify,
       voice: true
     }},
    {"transport.ask",
     %{
       row: "watch:transport",
       label: "When people need a lift",
       default: "{short} still need a lift to {title} – if you're driving and have a spare seat, say so on the event.",
       slots: ~w(short title),
       via: :notify,
       voice: true
     }},
    {"asks.ask",
     %{
       row: "watch:asks",
       label: "To the people who haven't answered one of your questions",
       default: "Quick one for {title} – can you answer “{question}” on the event? It helps us plan.",
       slots: ~w(title question),
       via: :notify,
       voice: true
     }},
    {"guests.ask",
     %{
       row: "watch:guests",
       label: "To people bringing guests without names",
       default: "For {title}: who are you bringing? Add their names on the event so they're on the list.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},

    # JOINING
    {"invite.email.subject",
     %{row: "notice:invite", label: "The invitation email's subject", default: "{host} invited you to {title}", slots: ~w(host title date_and_time place), via: :email}},
    # UX-AUDIT H4: an invitation says WHO, WHEN and WHERE. It used to name
    # only the event, from a sender nobody knew – which reads as spam, and
    # leaves a guest nothing to decide with. `place` is the place NAME: the
    # street stays behind the page's gate.
    {"invite.email.intro",
     %{
       row: "notice:invite",
       label: "The invitation email",
       default: "{host} invited you to {title} – {date_and_time} {place}. No account needed – tap below to answer.",
       slots: ~w(host title date_and_time place),
       via: :email,
       voice: true
     }},
    # UX-AUDIT-3 M3: the owner asked somebody without an account to co-host.
    # The host tools need an account, so the email says how to take them.
    {"invite.cohost.subject",
     %{row: "notice:invite", label: "Subject, when you ask someone to co-host", default: "{host} asked you to co-host {title}", slots: ~w(host title date_and_time place), via: :email}},
    {"invite.cohost.intro",
     %{
       row: "notice:invite",
       label: "The email, when you ask someone to co-host",
       default:
         "{host} asked you to help run {title} – {date_and_time} {place}. Open it, then sign in to Mimi with this email address and the host tools are yours.",
       slots: ~w(host title date_and_time place),
       via: :email
     }},
    {"invite.email.past.subject",
     %{row: "notice:invite", label: "Subject, for an event that already happened", default: "{title} – the photos", slots: ~w(title), via: :email}},
    {"invite.email.past.intro",
     %{
       row: "notice:invite",
       label: "The email, for an event that already happened",
       default: "{title} has already happened – this is where it lives now, with the photos and who was there. No account needed.",
       slots: ~w(title),
       via: :email
     }},
    # UX-AUDIT-4 M3: the invitation – and the reminder to anyone who hasn't
    # answered – carries three answer buttons. Each opens the event with the
    # answer picked; nothing is saved until the guest taps it there.
    {"invite.email.going",
     %{row: "notice:invite", label: "Answer button in the invitation and reminder emails – going", default: "Going", slots: [], via: :email, max: 40}},
    {"invite.email.maybe",
     %{row: "notice:invite", label: "Answer button in the invitation and reminder emails – maybe", default: "Maybe", slots: [], via: :email, max: 40}},
    {"invite.email.no",
     %{row: "notice:invite", label: "Answer button in the invitation and reminder emails – can't", default: "Can't make it", slots: [], via: :email, max: 40}},
    # UX-AUDIT-4 L3: the button and the small print were literals in the
    # mailer.
    {"invite.email.button",
     %{row: "notice:invite", label: "The invitation email's link to the event", default: "Join now", slots: [], via: :email, max: 40}},
    {"invite.cohost.button",
     %{row: "notice:invite", label: "The button, when you ask someone to co-host", default: "Open it", slots: [], via: :email, max: 40}},
    {"invite.email.past.button",
     %{row: "notice:invite", label: "The button, for an event that already happened", default: "Take a look", slots: [], via: :email, max: 40}},
    {"invite.email.note",
     %{
       row: "notice:invite",
       label: "The small print under the invitation",
       default:
         "This link is yours to keep – open it any time to see where things stand. If you weren't expecting it, you can safely ignore this email.",
       slots: [],
       via: :email
     }},
    # UX-AUDIT-2 H2: the same who, when and where the email invitation
    # carries. An account holder was told only "{host} invited you to {title}"
    # – by push, and by an email of that one line when they had no app.
    {"invite.account",
     %{
       row: "notice:invite",
       label: "To someone with a Mimi account",
       default: "{host} invited you to {title} – {date_and_time} {place}",
       slots: ~w(host title date_and_time place),
       via: :push
     }},
    # UX-AUDIT-2 M6: the invitation a host TEXTS from their own device to a
    # contact with only a number. No SMS provider: the host's Messages app
    # opens with this and the guest's own link under it, and the host sends it.
    {"invite.text",
     %{
       row: "notice:invite",
       label: "The text you send someone with only a number",
       default: "{host} invited you to {title} – {date_and_time} {place}. Answer here:",
       slots: ~w(host title date_and_time place),
       via: :text
     }},
    # UX-AUDIT-6 H1: a host's new event, to the people who follow them – sent
    # once, when it goes on the host's public page (`Workers.FollowerNews`).
    {"follow.news.subject",
     %{
       row: "notice:invite",
       label: "Telling your followers – the subject",
       default: "{host} has a new event: {title}",
       slots: ~w(host title date_and_time place),
       via: :email,
       max: 120
     }},
    {"follow.news.intro",
     %{
       row: "notice:invite",
       label: "Telling your followers",
       default: "{title} – {date_and_time} {place}. You asked to hear about {host}'s events, so here's the next one.",
       slots: ~w(host title date_and_time place),
       via: :email
     }},
    # UX-AUDIT M1: THE ANSWER, CONFIRMED – by email, to a guest with no
    # account, once it is SETTLED. "You're in! 🎉" used to go out the moment
    # they typed their email, before the answer was even sent – to people who
    # then landed on a waitlist, waited on the host, or hit a full event.
    {"rsvp.email.going",
     %{
       row: "notice:joining",
       label: "Email, when someone says they're going",
       default: "You're going to {title} – {date_and_time} {place}.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    {"rsvp.email.maybe",
     %{
       row: "notice:joining",
       label: "Email, when someone says maybe",
       default: "You said maybe to {title} – {date_and_time} {place}. Change your answer any time from the link below.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    {"rsvp.email.pending",
     %{
       row: "notice:joining",
       label: "Email, while someone waits for you to let them in",
       default: "Thanks for answering – {host} lets people into {title} one by one, and you'll get an email the moment you're in.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    # SETTINGS-PLAN §5: the chip-in gate – their spot waits for the money.
    {"rsvp.email.chip_in",
     %{
       row: "notice:joining",
       label: "Email, while someone's spot waits for their chip-in",
       default: "Thanks for answering – to hold your spot at {title}, chip in {amount} to {host}. The Chip in button is on the event, and you'll get an email the moment you're in.",
       slots: ~w(title host amount),
       via: :email
     }},
    # WALK-LOG Journey 30: a voter left an email "so you hear which day is
    # picked" – the lock-in is that day, said once to each of them.
    {"rsvp.email.picked",
     %{
       row: "notice:joining",
       label: "Email, to the people who voted, when you lock in the date",
       default: "{host} picked the day – {title} is on {date_and_time} {place}. Say if you're coming from the link below.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    {"rsvp.email.approved",
     %{
       row: "notice:joining",
       label: "Email, when you let someone in",
       default: "{host} let you in – you're going to {title}, {date_and_time} {place}.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    {"rsvp.email.waitlist",
     %{
       row: "notice:joining",
       label: "Email, when someone joins the waitlist",
       default: "You're on the waitlist for {title}. If a spot opens up, you'll hear about it here.",
       slots: ~w(title date_and_time place host),
       via: :email
     }},
    {"rsvp.email.link",
     %{
       row: "notice:joining",
       label: "Email, when someone leaves an email without answering yet",
       default: "Here's your link back to {title} – it works on any device, no account needed.",
       slots: ~w(title host),
       via: :email
     }},
    # UX-AUDIT-4 L3: the button on those emails, a literal in the mailer.
    {"rsvp.email.button",
     %{row: "notice:joining", label: "The button on those emails", default: "Open the event", slots: [], via: :email, max: 40}},
    # UX-AUDIT-4 M2: the address a guest gave when they answered BOUNCED, so
    # their confirmation and every reminder went nowhere. Said on their own
    # event the next time they open it, with the fix one tap away. `via:
    # :event` – it is shown on the event, never sent.
    {"contact.bounced",
     %{row: "notice:joining", label: "On their event, when the email they gave bounced", default: "We couldn't reach {email} – fix it?", slots: ~w(email), via: :event}},
    {"joining.approved",
     %{row: "notice:joining", label: "When you let someone in who asked to join", default: "You're in – {title}", slots: ~w(title), via: :push}},
    # Owner, Sep 30 2026: a host set something this guest sees on the event –
    # a race number, a table, a cabin. Push to the app, else the email rule
    # (the "joining.approved" pair, `Components.notify_host_set/5`).
    # WALK-LOG Journey 37: a question answered, to the person who asked it.
    {"qa.answered",
     %{
       row: "notice:joining",
       label: "When you answer someone's question",
       default: "You asked about {title}: “{question}” – {answer}",
       slots: ~w(title question answer),
       via: :push
     }},
    # WALKS-37-40-PLAN §4: a buyer's order, confirmed – this line, then the
    # order itself (`Orders.order_lines/4`). Push to the app, else the email
    # rule.
    {"order.email",
     %{
       row: "notice:joining",
       label: "When someone places an order",
       default: "Thanks for your order from {title}.",
       slots: ~w(title host),
       via: :email
     }},
    {"asks.set",
     %{
       row: "notice:joining",
       label: "When you give someone their number, table or spot",
       default: "Your {question} for {title}: {answer}.",
       slots: ~w(question answer title),
       via: :push
     }},
    # UX-AUDIT-5 M6 (owner: the host's choice): sent only when a host taps
    # "Turn down and tell them", never on its own – once per request.
    {"joining.turned_down",
     %{
       row: "notice:joining",
       label: "When you turn someone down and choose to tell them",
       default: "{title} is being kept small this time – thanks for asking.",
       slots: ~w(title),
       via: :push
     }},
    # UX-AUDIT-6 M6: the page's SCHEDULE changed (dinner moved from 7 to 8) –
    # the one page edit that is news; plain wording edits are not.
    {"announce.schedule",
     %{
       row: "notice:off",
       label: "When the schedule changes",
       default: "Change to the schedule for {title}: {changes}.",
       slots: ~w(title changes),
       via: :notify
     }},
    # UX-AUDIT-6 M3: after a call-off, to the people who paid – one more line
    # beside the notice everybody gets. `amount` is the price per head.
    {"announce.cancel.paid",
     %{
       row: "notice:off",
       label: "After calling it off, to the people who paid",
       default: "You paid for {title} – {host} will get your {amount} back to you.",
       slots: ~w(title host amount),
       via: :notify
     }},
    # UX-AUDIT-6 M1: a plus-one or a walk-in who left an email is told once,
    # with their own way back in – the day-of news, the photos and the memory
    # reach them from then on.
    {"companion.email.plus_one",
     %{
       row: "notice:joining",
       label: "Email, to someone a guest is bringing who left their email",
       default: "{bringer} is bringing you to {title} – {date_and_time} {place}. You'll get the updates and the photos here.",
       slots: ~w(bringer title host date_and_time place),
       via: :email
     }},
    {"companion.email.walk_in",
     %{
       row: "notice:joining",
       label: "Email, to someone added at the door",
       default: "Thanks for coming to {title}! The photos and the memory will be here – {host} hopes to see you at the next one.",
       slots: ~w(title host),
       via: :email
     }},
    # UX-AUDIT-6 M4: RSVPs had closed, so the answer went to the host as a
    # request – the guest is told it is with the host, not that they are in.
    {"rsvp.email.late",
     %{
       row: "notice:joining",
       label: "Email, when someone answers after RSVPs close",
       default: "RSVPs for {title} have closed, so your answer went to {host} to fit you in.",
       slots: ~w(title host),
       via: :email
     }},
    {"rsvp.email.turned_down",
     %{
       row: "notice:joining",
       label: "Email, when you turn someone down and choose to tell them",
       default: "Thanks for asking about {title} – {host} is keeping this one small, so there isn't a place for you this time.",
       slots: ~w(title host),
       via: :email
     }},
    # UX-AUDIT-6 L1 (the host's choice, like turning somebody down): sent only
    # when a host taps "Remove and tell them" on somebody who said going or
    # maybe – never on its own.
    {"joining.removed",
     %{
       row: "notice:joining",
       label: "When you take someone off and choose to tell them",
       default: "You're no longer on the list for {title}.",
       slots: ~w(title),
       via: :push
     }},
    {"rsvp.email.removed",
     %{
       row: "notice:joining",
       label: "Email, when you take someone off and choose to tell them",
       default: "{host} has taken you off the list for {title} – sorry for the change of plan.",
       slots: ~w(title host),
       via: :email
     }},
    # MODERATION (Sep 18 2026): the person whose photo, message or entry was
    # kept out hears it — in these words, never Mimi's description of it.
    {"screen.rejected",
     %{
       row: "watch:screen",
       label: "When something someone added isn't shared",
       default: "Your {what} on {title} wasn't shared with everyone.",
       slots: ~w(what title),
       via: :notify
     }},
    # BLUR (Sep 27 2026): shared, with the part that broke a rule blurred.
    {"screen.blurred",
     %{
       row: "watch:screen",
       label: "When someone's picture is shared blurred",
       default: "Your {what} on {title} was shared with part of it blurred.",
       slots: ~w(what title),
       via: :notify
     }},
    {"mimi.hello",
     %{
       row: "notice:mimi",
       label: "Mimi's hello, the first time she messages someone",
       default: "Hi, I'm Mimi 👋 I'm helping {host} with {event}.",
       slots: ~w(host event),
       via: :notify,
       voice: true
     }},

    # WATCHERS THAT CAN SPEAK BY THEMSELVES (Care / Manager, when handed over)
    {"weather.rain",
     %{
       row: "watch:weather",
       label: "When rain is likely",
       default:
         "Heads up for {title}: {chance}% chance of rain {day}. Bring a layer or an umbrella – and if we move the time, you'll hear it here first.",
       slots: ~w(title chance day high),
       via: :notify
     }},
    {"weather.heat",
     %{
       row: "watch:weather",
       label: "When it's going to be hot",
       default: "It's going to be hot {day} – high of {high}. Bring water and something for shade.",
       slots: ~w(title day high),
       via: :notify
     }},
    {"weather.air",
     %{
       row: "watch:weather",
       label: "When the air is poor",
       default:
         "Quick heads up: the air's {air} today (AQI {aqi}). If that's a problem for you, take it easy or sit this one out – no hard feelings.",
       slots: ~w(title air aqi),
       via: :notify
     }},
    {"coverage.need",
     %{
       row: "watch:coverage",
       label: "When something people need isn't covered",
       delegate: :care,
       slots: ~w(item),
       via: :notify
     }},
    # ASKING-PLAN (Sep 25 2026): THE ASKS. One schedule asks the people who
    # haven't answered (`AskSchedule`, sent by `AutoChase`), part of THE
    # COUNTDOWN (row "arc") – the host's messages as the day gets closer, one
    # job, each line switchable on its own – and these are its words – one line per moment, so the first ask can be soft and the last
    # call can say why it is the last. They replaced "chase.nudge", the ONE
    # approve-once wording that had to read well a week out and the day
    # before alike, and the countdown's "are you coming?" lines. While the
    # group is picking a day, the ask is for the vote.
    {"ask.early",
     %{
       row: "arc",
       label: "Early on",
       default: "Are you coming to {title}? Tap Going, Maybe or Can't – it helps with the plan.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.halfway",
     %{
       row: "arc",
       label: "Halfway to the day answers close",
       default: "Still hoping to hear from you – are you coming to {title}?",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.last",
     %{
       row: "arc",
       label: "The last call, the day before answers close – to the maybes too",
       default: "Last call for {title} – {closes}. Are you coming?",
       slots: ~w(title closes),
       via: :notify,
       voice: true
     }},
    {"ask.vote.early",
     %{
       row: "arc",
       label: "While the group picks a day – early on, to people who haven't voted",
       default: "We're picking a day for {title} – tap the days that work for you.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.vote.halfway",
     %{
       row: "arc",
       label: "While the group picks a day – halfway",
       default: "Still picking a day for {title} – add yours so we can settle it.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.vote.last",
     %{
       row: "arc",
       label: "While the group picks a day – the last ask",
       default: "Last call to pick a day for {title} – {closes}.",
       slots: ~w(title closes),
       via: :notify,
       voice: true
     }},
    # THE PLACE VOTE'S ASKS (owner, Sep 25 2026: "make place poll designed
    # after date poll"). While the group picks the place, the people who
    # haven't voted on it are asked on the date vote's rule; on a day another
    # ask goes too, a person owed both gets ONE message with this line under
    # the other (`AutoChase.send_together/4`).
    {"ask.place.early",
     %{
       row: "arc",
       label: "While the group picks the place – early on, to people who haven't voted on it",
       default: "We're picking where to go for {title} – put a place up or vote for one.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.place.halfway",
     %{
       row: "arc",
       label: "While the group picks the place – halfway",
       default: "Still picking where to go for {title} – add your vote so we can settle it.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"ask.place.last",
     %{
       row: "arc",
       label: "While the group picks the place – the last ask",
       default: "Last call to vote on where we go for {title} – {closes}.",
       slots: ~w(title closes),
       via: :notify,
       voice: true
     }},
    # UX-AUDIT-4 L3, the rest of it: the chase's subject was a literal in
    # AutoChase, and the button on every other email a literal in the mailer.
    {"chase.subject",
     %{
       row: "arc",
       label: "Its email subject",
       default: "{title} – a nudge from {host} (sent by Mimi)",
       slots: ~w(title host),
       via: :email,
       max: 120
     }},
    {"email.open_button",
     %{
       row: "arc",
       label: "The button on Mimi's emails to guests",
       default: "Open {title}",
       slots: ~w(title),
       via: :email,
       max: 60
     }},
    {"questions.answer",
     %{
       row: "watch:questions",
       label: "Answering a question the details already answer",
       default: "Mimi here – {answer}.",
       slots: ~w(answer),
       via: :chat
     }},
    # UX-AUDIT-2 L3: with the when and the where, like every other "you're
    # in" – it went out as one bare line, and the approval email beside it
    # carried the day, the time, the place and a calendar file.
    {"waitlist.admitted",
     %{
       row: "watch:waitlist",
       label: "To the next person waiting, when a spot opens",
       default: "A spot opened up – you're in for {title} – {date_and_time} {place}.",
       slots: ~w(title date_and_time place host),
       via: :push
     }},
    # UX-AUDIT-3 M6: a series' new round clears the waitlist with the answers,
    # and the people on it were told "you're in line" – so they hear the
    # round is open rather than silently leaving the line.
    {"round.waitlist",
     %{
       row: "watch:waitlist",
       label: "To people waiting, when a new round opens",
       default: "A new round of {title} is open – the waitlist starts fresh, so answer for this one.",
       slots: ~w(title),
       via: :notify
     }},
    # UX-AUDIT-5 L3: a new round opened with more regulars than seats – the
    # ones who didn't fit go to the front of the waitlist and are told so.
    # Their "every week" stands for the round after.
    {"round.regular_full",
     %{
       row: "watch:waitlist",
       label: "To a regular who didn't fit, when a new round opens full",
       default: "{title} is full this time – you're first in line if a spot opens.",
       slots: ~w(title),
       via: :notify
     }},
    # UX-AUDIT-7 H3: a regular who has been carried in for round after round
    # without ever opening the event. The platform stops stating their answer
    # FOR them and asks them instead – one tap puts them back, nothing is
    # removed, and they stay a regular either way.
    {"round.regular_dormant",
     %{
       row: "watch:waitlist",
       label: "To a regular who hasn't been in touch for a few rounds",
       default: "Still on for {title}? Tap to stay on the list – we've stopped answering for you until you say.",
       slots: ~w(title),
       via: :notify
     }},
    {"shortfall.reason.people",
     %{
       row: "watch:shortfall",
       label: "Why it's off, when not enough people came through",
       default: "Not enough of us could make it – we needed {floor}.",
       slots: ~w(floor),
       via: :notify
     }},
    {"shortfall.reason.amount",
     %{
       row: "watch:shortfall",
       label: "Why it's off, when the money didn't come in",
       default: "We didn't reach {floor}, so this one isn't going ahead.",
       slots: ~w(floor),
       via: :notify
     }},
    # THE TARGET REACHED (Watchers.met). A job Mimi may do by herself, so its
    # words live here like every other one the host can read and change before
    # handing it over (WALK-LOG journey 3: it was the one guest message on the
    # jobs screen with no "What guests get").
    {"met.headcount",
     %{
       row: "watch:met",
       label: "When enough people are coming",
       default: "{title} is on – we have the numbers. Thanks for saying yes, see you there.",
       slots: ~w(title),
       via: :notify,
       voice: true
     }},
    {"met.amount",
     %{
       row: "watch:met",
       label: "When the total is reached",
       default: "We did it – {title} is at {total}. Thank you, every one of you who chipped in.",
       slots: ~w(title total),
       via: :notify,
       voice: true
     }}
  ]

  # What each slot turns into, in the host's terms — the sheet shows these
  # beside the text so `{count}` is never a mystery.
  @slot_help %{
    "title" => "the event's name",
    "commitments" => "what that person took on",
    "time" => "the time it starts",
    "rounds" => "how many rounds there were",
    "rounds_label" => "weeks, months or rounds",
    "count" => "the number",
    "date" => "the date",
    "chance" => "the chance of rain",
    "day" => "the day",
    "high" => "the high temperature",
    "air" => "how bad the air is",
    "aqi" => "the air quality number",
    "round" => "the round's number",
    # Sent lowercase (`LifecycleSweeper.maybe_round_wrap/3` downcases it).
    "round_label" => "week, month or round",
    "item" => "what's needed",
    "question" => "the question you asked",
    "still_coming" => "whether the people who said yes before there was a day can still make it",
    "note" => "the note you write, if any",
    "next" => "when the next one is",
    "short" => "how many still need a lift",
    "answer" => "the answer from the details",
    "floor" => "what it needed",
    "total" => "where the total stands",
    "changes" => "what changed (the new day, time or place)",
    "address" => "where to find the new address, when the place moved",
    "still_stands" => "that their answer still stands – or, when the day moved, whether they're still coming",
    "reason" => "the reason you give, if any",
    "was_when" => "when it was going to be",
    "when" => "when it is",
    "how_soon" => "how soon it is – \"tomorrow\", \"in 3 days\" – right for the day it goes",
    "details" => "where, and what to bring",
    "schedule" => "the first things on the schedule",
    "still_to_sort" => "what's still unclaimed",
    "what" => "what was kept out – photo, message, review…",
    "rides" => "spare seats for anyone needing a lift",
    "host" => "your name",
    "date_and_time" => "the day and time, e.g. Saturday, Oct 12 · 7 PM",
    "place" => "where it is, by name – the street stays on the event",
    "event" => "the event's name",
    # MULTIDAY-PLAN: the daily line's facts.
    "day_number" => "which day of the event it is – 2 on the second day",
    "days" => "how many days the event runs",
    "first_up" => "the first thing on that day's schedule, with its time",
    # UX-AUDIT-4 M1: the waitlist's countdown line.
    "position" => "their place on the waitlist – 2 for second in line",
    # UX-AUDIT-4 M2: the address that bounced, as the guest typed it.
    "email" => "the address that bounced, as they typed it",
    # UX-AUDIT-6 M1: whoever is bringing them.
    "bringer" => "the guest bringing them",
    # UX-AUDIT-6 M3: the price per head, after a call-off.
    "amount" => "the price per head, e.g. $40",
    # ASKING-PLAN: why the last call is the last.
    "closes" => "why it's the last call – \"RSVPs close tomorrow\", \"it's tomorrow\" or \"voting closes tomorrow\""
  }

  # The rows for messages that belong to no job – they go out because the
  # host did something (invited, let someone in, called it off) or once
  # (Mimi's hello). The desk lists them under "Other messages guests get".
  @notice_rows ~w(notice:invite notice:joining notice:off notice:mimi)

  @doc "The rows for messages that belong to no job."
  def notice_rows, do: @notice_rows

  @doc "Every entry id, in table order."
  def ids, do: Enum.map(@entries, &elem(&1, 0))

  @doc "The table, for tests."
  def table, do: @entries

  @doc "One entry, or nil."
  def entry(id), do: Enum.find_value(@entries, fn {k, m} -> if k == id, do: m end)

  @doc "What a slot means, for the sheet."
  def slot_help, do: @slot_help

  # ── sending ────────────────────────────────────────────────────────────────

  @doc """
  The sentence a guest gets: the host's words for this event if they changed
  them, Mimi's otherwise, with `vars` filled in. The tail is the sender's to
  append. Never raises — a broken override falls back to the default, because
  a failed read must not cost a guest the message.
  """
  def text(build, id, vars \\ %{}) do
    meta = entry(id) || raise ArgumentError, "unknown words id #{inspect(id)}"
    vars = with_how_soon(build, id, vars)
    row = stored(build_id(build))
    mimi = mimi_text(row, id, meta)

    case host_text(build_id(build), row, id) do
      t when is_binary(t) ->
        case fill(t, vars) do
          "" -> fill(mimi, vars)
          filled -> filled
        end

      _ ->
        case fill(mimi, vars) do
          "" -> fill(meta.default, vars)
          filled -> filled
        end
    end
  rescue
    e in ArgumentError -> reraise e, __STACKTRACE__
    _ -> fill(entry(id).default, vars)
  end

  @doc """
  The words this event speaks in where they are not the platform's own,
  `%{id => text}`: Mimi's words written for THIS event (`VoicePass`) under
  the host's own. What `EventBrief` carries as a FACT so the watchers can
  speak in them and stay pure.
  """
  def overrides(build_id) when is_integer(build_id) do
    row = stored(build_id)
    Map.merge(voiced(row), host_texts_of(row))
  rescue
    _ -> %{}
  end

  def overrides(_), do: %{}

  @doc """
  ONLY what the host wrote themselves, `%{id => text}` – what "make this my
  usual" carries to their next events. Mimi's words for one event are that
  event's, never the host's usual.
  """
  def host_texts(build_id) when is_integer(build_id), do: build_id |> stored() |> host_texts_of()
  def host_texts(_), do: %{}

  @doc """
  `text/3` over overrides already in hand (a brief's `:words` fact). Pure.
  """
  def render(overrides, id, vars) when is_map(overrides) do
    default = entry(id).default

    case Map.get(overrides, id) do
      t when is_binary(t) and t != "" ->
        case fill(t, vars) do
          "" -> fill(default, vars)
          filled -> filled
        end

      _ ->
        fill(default, vars)
    end
  end

  def render(_, id, vars), do: render(%{}, id, vars)

  @doc """
  Fill `{slot}`s from `vars` (string or atom keys). A slot with no value
  renders empty, and the spaces it leaves are tidied — "rain ." never reaches
  a guest. Pure.
  """
  def fill(template, vars) when is_binary(template) do
    vars = Map.new(vars || %{}, fn {k, v} -> {to_string(k), v} end)

    ~r/\{([a-z_]+)\}/
    |> Regex.replace(template, fn _full, name ->
      case Map.get(vars, name) do
        nil -> ""
        v -> to_string(v)
      end
    end)
    |> String.replace(~r/[ \t]{2,}/, " ")
    |> String.replace(~r/–\s*([.,!?])/u, "\\1")
    |> String.replace(~r/\s+([.,!?;:])/, "\\1")
    # A dash left dangling at the very end by empty trailing slots
    # ("invited you to X – ") goes with them.
    |> String.replace(~r/\s*–\s*$/u, "")
    |> String.trim()
  end

  # ── the host's side ────────────────────────────────────────────────────────

  @doc """
  Change one message. `""` or Mimi's own words resets it. Refuses a name in
  braces the platform cannot fill, and anything over the length a device
  shows whole.
  """
  def set(build, "auto:" <> _ = id, text), do: set_automation(build, id, text)

  def set(build, id, text) when is_binary(text) do
    with %{} = meta <- entry(id) || {:error, "That message isn't one Mimi sends."},
         :ok <- check(meta, text) do
      clean = String.trim(text)

      case meta do
        %{delegate: :care} -> set_coverage(build, clean)
        _ -> put_override(build_id(build), id, if(clean == mimi_text(stored(build_id(build)), id, meta), do: nil, else: clean))
      end

      {:ok, message_json(Sandbox.get_build!(build_id(build)), id)}
    end
  end

  def set(_, _, _), do: {:error, "Those words didn't come through."}

  # ── one message off (Sep 17 2026) ──────────────────────────────────────────
  #
  # The countdown paused only as a whole: a host who wanted "the day before"
  # and not "a week out" had no way to say so. Each of the platform's own
  # scheduled messages can be switched off by itself now. ONLY those rows –
  # the countdown and the room's lines. A watcher's message is on or off with
  # its job (handed to Mimi or not), and a second switch on the words would be
  # two controls for one thing.
  @switchable_rows ["arc"]

  @doc "May this message be switched off on its own?"
  def switchable?(id) do
    case entry(id) do
      %{via: :email} -> false
      %{row: row} -> row in @switchable_rows or String.starts_with?(row, "room:")
      _ -> false
    end
  end

  @doc "Is this message on for the event? Default yes; never raises."
  def on?(build, id) do
    case Sandbox.Store.get_raw(build_id(build), @store_key, nil) do
      %{"off" => off} when is_list(off) -> id not in off
      _ -> true
    end
  rescue
    _ -> true
  end

  @doc "Switch one message on or off."
  def set_on(build, id, on?) when is_boolean(on?) do
    if switchable?(id) do
      id_ = build_id(build)

      current =
        case Sandbox.Store.get_raw(id_, @store_key, nil) do
          %{} = m -> m
          _ -> %{}
        end

      off = current |> Map.get("off", []) |> List.wrap() |> List.delete(id)
      off = if on?, do: off, else: [id | off]
      Sandbox.Store.put_quiet(id_, @store_key, Map.put(current, "off", off))
      {:ok, message_json(Sandbox.get_build!(id_), id)}
    else
      {:error, "That message goes with its job – switch the job instead."}
    end
  end

  def set_on(_, _, _), do: {:error, "That didn't come through."}

  @doc """
  Several switches in ONE write, `%{id => on?}` – for a control that moves a
  group of lines together ("When Mimi asks" switches an ask's RSVP and vote
  lines as one). Only switchable lines; nothing rendered back.
  """
  def set_switches(build, %{} = switches) do
    id_ = build_id(build)
    current = stored(id_)
    wanted = Map.filter(switches, fn {id, on?} -> is_boolean(on?) and switchable?(id) end)
    off = current |> Map.get("off", []) |> List.wrap() |> Enum.reject(&Map.has_key?(wanted, &1))
    off = off ++ for({id, false} <- wanted, do: id)
    Sandbox.Store.put_quiet(id_, @store_key, Map.put(current, "off", off))
    :ok
  end

  @doc "Back to Mimi's words."
  def reset(_build, "auto:" <> _), do: {:error, "This one's words live on the page – change them instead."}

  def reset(build, id) do
    case entry(id) do
      %{delegate: :care} ->
        set_coverage(build, "")
        {:ok, message_json(build, id)}

      %{} ->
        put_override(build_id(build), id, nil)
        {:ok, message_json(build, id)}

      nil ->
        {:error, "That message isn't one Mimi sends."}
    end
  end

  @doc """
  Every message one "Runs by itself" row sends, as the host's sheet shows it:
  the editable words, Mimi's default, what a guest actually receives for THIS
  event, the slots, and how it arrives.
  """
  def for_row(build, "auto:" <> _ = row_id), do: automation_messages(build, row_id)

  def for_row(build, row_id) when is_binary(row_id) do
    facts = facts_for(build)

    @entries
    |> Enum.filter(fn {_, m} -> m.row == row_id end)
    # The vote's asks only where the group is picking a day – anywhere else
    # they are three lines this event can never send.
    |> Enum.reject(fn {id, _} -> String.starts_with?(id, "ask.vote.") and Map.get(build, :lifecycle) != "tbd" end)
    # …and the place's only while the group picks the place.
    |> then(fn entries ->
      if Enum.any?(entries, fn {id, _} -> String.starts_with?(id, "ask.place.") end) and not Autogenesis.PlaceVote.open?(build),
        do: Enum.reject(entries, fn {id, _} -> String.starts_with?(id, "ask.place.") end),
        else: entries
    end)
    |> Enum.map(fn {id, _} -> message_json(build, id, facts) end)
  end

  def for_row(_, _), do: []

  @doc "Does this row send anything a host can read? Cheap, for the list."
  # A QUEUED ONE-OFF IS NOT A HOME FOR WORDS. Its message either lives inline
  # in the deferred entry (not in the tree, so there is no path to rewrite) or
  # belongs to a page action every other run of it shares — editing it from
  # here would read as changing this one reminder and quietly change them all.
  # The row says what it will send and offers the honest control, which is to
  # call it off. (UX-AUDIT-10 H1.)
  def speaks?("auto:once:" <> _), do: false
  def speaks?("auto:" <> _), do: true
  def speaks?(row_id), do: Enum.any?(@entries, fn {_, m} -> m.row == row_id end)

  @doc """
  Send ONE message to the host asking, exactly as a guest would get it, with
  the event's real details. `draft` tests unsaved words — the host should not
  have to commit to a sentence to see it land. Push plus in-app, marked test.
  """
  def test(build, id, user_id, draft \\ nil)

  def test(build, id, user_id, draft) when is_integer(user_id) do
    if Autogenesis.SpamGuard.allow?({:words_test, user_id, build_id(build)}, [{12, 3600}]) do
      with {:ok, line} <- test_line(build, id, draft) do
        Autogenesis.Notifications.deliver(
          %{
            id: nil,
            user_id: user_id,
            build_id: build_id(build),
            channels: ["push"],
            display_text: "Test · " <> (presence(Map.get(build, :title)) || "Mimi")
          },
          %{
            rule_id: nil,
            origin: :mine,
            user_id: user_id,
            build_id: build_id(build),
            topic: "app",
            message: line,
            data: %{"kind" => "words_test", "test" => true, "words_id" => id}
          }
        )

        {:ok, line}
      end
    else
      {:error, "That's a lot of tests – try again in a bit."}
    end
  rescue
    e ->
      Logger.warning("Words.test #{id} failed for build #{build_id(build)}: #{Exception.message(e)}")
      {:error, "Couldn't send the test."}
  end

  def test(_, _, _, _), do: {:error, "Couldn't send the test."}

  defp test_line(build, "auto:" <> _ = id, draft) do
    case Enum.find(automation_messages(build, row_of_auto(id)), &(&1["id"] == id)) do
      nil ->
        {:error, "That message is no longer part of this event."}

      m ->
        bindings = m["bindings"] || %{}

        case draft do
          # A page binding has no value outside a real run, so a test says
          # "this" where it would go — the same stand-in `test_fire` uses.
          d when is_binary(d) and d != "" ->
            with :ok <- check_braces(d, Map.keys(bindings)),
                 do: {:ok, fill(d, Map.new(bindings, fn {k, _} -> {k, "this"} end))}

          _ ->
            {:ok, m["preview"]}
        end
    end
  end

  defp test_line(build, id, draft) do
    with %{} = meta <- entry(id) || {:error, "That message isn't one Mimi sends."} do
      facts = facts_for(build)
      vars = line_vars(build, facts, id)

      body =
        case draft do
          d when is_binary(d) and d != "" ->
            with :ok <- check(meta, d), do: fill(d, vars)

          _ ->
            current_text(build, id, meta) |> fill(vars)
        end

      case body do
        {:error, _} = e -> e
        "" -> {:error, "There's nothing to send yet."}
        b -> {:ok, dress(build, meta, b <> tail_preview(build, meta))}
      end
    end
  end

  # ── validation ─────────────────────────────────────────────────────────────

  # An entry may carry its own `max`: a button label or an email subject is a
  # few words, and 320 characters of either would break the email before it
  # broke anything else (UX-AUDIT-4 L3).
  @doc "The words a message goes with on this event now (the host's, else Mimi's)."
  def current(build, id) do
    case entry(id) do
      %{} = meta -> current_text(build, id, meta)
      _ -> nil
    end
  end

  @doc "Mimi's own words for this message on this event (what a reset puts back)."
  def mimi_words(build, id) do
    case entry(id) do
      %{} = meta -> default_text(build, id, meta)
      _ -> nil
    end
  end

  @doc "Would these words save for this message? `:ok` or `{:error, words}`."
  def valid_words(id, text) do
    case entry(id) do
      %{} = meta -> check(meta, text)
      _ -> {:error, "That message isn't one Mimi sends."}
    end
  end

  defp check(meta, text) do
    t = String.trim(text)
    max = Map.get(meta, :max, @max)

    cond do
      String.length(t) > max -> {:error, "That's too long to arrive whole – keep it under #{max} characters."}
      binding?(t) -> {:error, binding_error()}
      true -> check_braces(t, meta.slots)
    end
  end

  # A PAGE BINDING IN A HOST'S TEXT IS A READ, NOT A WORD. `notify_all` runs
  # every message through `inject_state_into_string`, which resolves
  # `$state.x`, `$context.x` and `$member.<id>.<facet>` — so a sentence carrying
  # one would reach every guest with a value from the page, or somebody's
  # profile, substituted in. Refused where it is typed.
  @doc false
  def binding?(text), do: Regex.match?(~r/\$[A-Za-z_]/, text)

  @doc false
  def binding_error, do: "Words can't include a $ name – use the ones in braces instead."

  @doc false
  def check_braces(text, slots) do
    unknown =
      ~r/\{([^{}]*)\}/
      |> Regex.scan(text, capture: :all_but_first)
      |> List.flatten()
      |> Enum.reject(&(&1 in slots))
      |> Enum.uniq()

    case unknown do
      [] ->
        :ok

      names ->
        can =
          case slots do
            [] -> "This one doesn't fill anything in."
            s -> "You can use " <> Enum.map_join(s, ", ", &"{#{&1}}") <> "."
          end

        {:error, "Mimi can't fill in " <> Enum.map_join(names, ", ", &"{#{&1}}") <> " here. " <> can}
    end
  end

  # ── the sheet's shape ──────────────────────────────────────────────────────

  defp message_json(build, id, facts \\ nil) do
    meta = entry(id)
    facts = facts || facts_for(build)
    text = current_text(build, id, meta)
    default = default_text(build, id, meta)

    %{
      "id" => id,
      "row" => meta.row,
      "label" => meta.label,
      "text" => text,
      "default" => default,
      "custom" => is_binary(text) and text != "" and text != default,
      "slots" => Enum.map(meta.slots, &%{"name" => &1, "means" => Map.get(@slot_help, &1, &1)}),
      "via" => Atom.to_string(meta.via),
      "tail" => presence(tail_preview(build, meta)),
      "preview" =>
        case text do
          t when is_binary(t) and t != "" -> dress(build, meta, fill(t, line_vars(build, facts, id)) <> tail_preview(build, meta))
          _ -> nil
        end,
      "editable" => true,
      "resettable" => true,
      # Sep 17 2026: one scheduled message can be switched off on its own.
      "switchable" => switchable?(id),
      "on" => on?(build, id),
      # A row with several audiences (the countdown) titles each group.
      "group" => group_of(id, meta.row)
    }
    |> with_lead(build, id)
  end

  # DAYS-AND-SLOTS-PLAN §B9: the one message timed by a LEAD – how long
  # before each person's own time – carries it, so the sheet can change it.
  defp with_lead(json, build, "arc.soon" = id) do
    times = Autogenesis.MessageTimes.get(build_id(build))

    Map.merge(json, %{
      "lead" => Autogenesis.MessageTimes.lead(times),
      "when" => Autogenesis.MessageTimes.when_label(build, id)
    })
  rescue
    _ -> json
  end

  defp with_lead(json, _build, _id), do: json

  # WHO a countdown line reaches, as the section it sits under in the sheet.
  defp group_of(id, "arc") do
    cond do
      String.starts_with?(id, "ask.place.") -> "To people who haven't voted on the place"
      String.starts_with?(id, "ask.") -> "To people who haven't answered"
      String.ends_with?(id, ".waitlist") or String.ends_with?(id, ".pending") or id == "arc.waitlist_closed" -> "To people waiting for a spot"
      id in ["chase.subject", "email.open_button"] -> "On Mimi's emails"
      true -> "To people coming"
    end
  end

  defp group_of(_id, _row), do: nil

  defp current_text(build, id, meta) do
    case meta do
      %{delegate: :care} ->
        Autogenesis.Care.settings_for(build)["coverage_template"]

      _ ->
        row = stored(build_id(build))
        host_text(build_id(build), row, id) || mimi_text(row, id, meta)
    end
  end

  # "Mimi's words" in the sheet: hers for THIS event when the pass wrote
  # some, the platform's otherwise. Reset goes back to these.
  defp default_text(_build, _id, %{delegate: :care}), do: Autogenesis.Care.default_template()
  defp default_text(build, id, meta), do: mimi_text(stored(build_id(build)), id, meta)

  # What the guest actually sees around the words.
  defp dress(build, %{via: :notify}, body), do: Attribution.stamp(body, "mimi", build)
  defp dress(_build, _meta, body), do: body

  defp tail_preview(build, %{tail: tail}) when not is_nil(tail) do
    Autogenesis.Workers.LifecycleSweeper.tail_for(build, tail)
  rescue
    _ -> ""
  end

  defp tail_preview(_, _), do: ""

  # ── preview values ─────────────────────────────────────────────────────────
  #
  # The event's REAL details wherever the platform has them, so a host
  # previews their own event rather than a stock one; a plausible stand-in
  # where the number only exists on the day (a forecast, a headcount).

  defp facts_for(build) do
    Autogenesis.EventBrief.build(build_id(build))
  rescue
    _ -> %{}
  end

  # A countdown line said without `how_soon` (a caller that predates it) gets
  # the day it actually goes on this event, never a dangling "is".
  defp with_how_soon(build, "arc." <> key, vars) when key in ["d7", "d1", "d0"] do
    vars = vars || %{}

    if Map.has_key?(vars, "how_soon") or Map.has_key?(vars, :how_soon),
      do: vars,
      else: Map.put(vars, "how_soon", Autogenesis.MessageTimes.how_soon_for(Autogenesis.MessageTimes.get(build_id(build)), key))
  end

  defp with_how_soon(_build, _id, vars), do: vars

  # One line's sample: the shared one, with how soon the event is on the day
  # THIS countdown line goes (`MessageTimes`), so a moved line previews true.
  defp line_vars(build, facts, id) do
    vars = sample_vars(build, facts)

    case id do
      "arc." <> key when key in ["d7", "d1", "d0"] ->
        Map.put(vars, "how_soon", Autogenesis.MessageTimes.how_soon_for(Autogenesis.MessageTimes.get(build_id(build)), key))

      _ ->
        vars
    end
  end

  @doc false
  def sample_vars(build, facts \\ %{}) do
    event_date = Autogenesis.Occurrence.date_of(to_string(Map.get(build, :lifecycle_next) || Map.get(build, :lifecycle_param) || ""))
    round = safe(fn -> Autogenesis.Epochs.round_number(build_id(build)) end, 2)
    label = safe(fn -> Autogenesis.Occurrence.round_label(build) end, "Round")

    %{
      "title" => presence(Map.get(build, :title)) || "Your event",
      "commitments" => "you're bringing the ice",
      "time" => "2 PM",
      "rounds" => if(is_integer(round) and round > 1, do: round, else: 6),
      "rounds_label" => String.downcase(label) <> "s",
      "count" => positive(Map.get(facts, :photos)) || 3,
      "date" => if(event_date, do: Autogenesis.Announce.long_date(event_date), else: "Sat, Sep 12"),
      "chance" => 70,
      "day" => if(event_date, do: Calendar.strftime(event_date, "%A"), else: "Saturday"),
      "high" => "31°C",
      "air" => "unhealthy",
      "aqi" => 160,
      "round" => if(is_integer(round) and round > 0, do: round, else: 2),
      "round_label" => label,
      "item" => "a vegetarian dish",
      "answer" => presence(Map.get(facts, :when_line)) || "It's Saturday at 7 PM",
      "floor" => safe(fn -> Autogenesis.Outcome.floor_phrase(build) end, nil) || "6 people",
      "total" => "$520 of $500",
      # Sep 17 2026: the per-case messages, previewed with this event's facts
      # where it has them.
      "changes" => "the time is now 7:30 PM",
      "address" => nil,
      "still_stands" => "Your answer still stands.",
      # ROUND-DAY-PLAN: the day arriving, and one round off.
      "still_coming" => "Still coming on " <> (if(event_date, do: Autogenesis.Announce.long_date(event_date), else: "Sat, Sep 12")) <> "?",
      "note" => nil,
      "next" => "The next one is " <> (if(event_date, do: Autogenesis.Announce.long_date(Date.add(event_date, 7)), else: "Sat, Sep 19")) <> ".",
      "reason" => nil,
      "was_when" => "It was going to be " <> (if(event_date, do: Autogenesis.Announce.long_date(event_date), else: "Sat, Sep 12")) <> ".",
      "when" => sentence_or(Map.get(facts, :when_line), "It's tomorrow at 7 PM."),
      "how_soon" => "tomorrow",
      "details" => sentence_or(Map.get(facts, :details_line), nil),
      "schedule" => nil,
      "still_to_sort" => "Still to sort: ice and a speaker.",
      "rides" => nil,
      # Moderation: what was kept out ("photo", "message", "review", …).
      "what" => "photo",
      "host" => presence(safe(fn -> Attribution.host_name(build) end, nil)) || "Sam",
      "date_and_time" => presence(safe(fn -> Autogenesis.ShareCopy.when_phrase(build) end, nil)) || "Saturday, Oct 12 · 7 PM",
      "place" => safe(fn -> Autogenesis.ShareCopy.place_phrase(Map.get(build, :location)) end, nil) || "at Rosa's",
      "event" => presence(Map.get(build, :title)) || "Your event",
      # MULTIDAY-PLAN: the daily line, previewed as its second morning.
      "day_number" => 2,
      # `&&` answers FALSE on a one-day event, and `safe/2` only catches a
      # raise – so the host's preview of the daily line read "Day 2 of false".
      "days" => safe(fn -> (Autogenesis.Occurrence.multi_day?(build) && Autogenesis.Occurrence.span_length(build)) || 3 end, 3),
      "first_up" => "Hike at 9 AM",
      # UX-AUDIT-4 M1: previewed as second in line.
      "position" => 2,
      # UX-AUDIT-4 M2: the typo the notice is about.
      "email" => "ana@gmial.com",
      # ASKING-PLAN: the last call's reason, as this event would say it.
      "closes" => if(present_deadline?(build), do: "RSVPs close tomorrow", else: "it's tomorrow")
    }
  end

  defp safe(fun, fallback) do
    fun.() || fallback
  rescue
    _ -> fallback
  end

  defp positive(n) when is_integer(n) and n > 0, do: n
  defp positive(_), do: nil

  defp present_deadline?(build), do: is_binary(Map.get(build, :rsvp_deadline)) and Map.get(build, :rsvp_deadline) != ""

  @doc """
  A fact line as a sentence, or nil when there is none – the shape every
  sentence-sized slot takes ("{when}" is "It's tomorrow at 7 PM." or nothing,
  and `fill/2` tidies the gap).
  """
  def sentence(nil), do: nil

  def sentence(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> if String.last(t) in [".", "!", "?", "…"], do: t, else: t <> "."
    end
  end

  def sentence(_), do: nil

  defp sentence_or(s, fallback), do: sentence(s) || fallback

  # ── the delegates ──────────────────────────────────────────────────────────

  defp set_coverage(build, text), do: Autogenesis.Care.set(build, %{"coverage_template" => text})

  # ── page automations ───────────────────────────────────────────────────────

  defp automation_messages(build, row_id) do
    case String.split(row_id, ":", parts: 3) do
      ["auto", kind, id] ->
        build_id(build)
        |> Autogenesis.Automations.messages(kind, id)
        |> Enum.map(fn m ->
          %{
            "id" => "#{row_id}:#{m.n}",
            "row" => row_id,
            "label" => "What it sends",
            "text" => m.text,
            "default" => nil,
            "custom" => false,
            "slots" => Enum.map(m.bindings, fn {name, _} -> %{"name" => name, "means" => "filled in from the page"} end),
            "bindings" => Map.new(m.bindings),
            "via" => m.via,
            "tail" => nil,
            "preview" => m.preview,
            "editable" => m.editable,
            "reason" => m.reason,
            "resettable" => false
          }
        end)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp set_automation(build, id, text) when is_binary(text) do
    with [_, kind, auto_id, n] <- String.split(id, ":", parts: 4),
         {n, ""} <- Integer.parse(n),
         t when t != "" <- String.trim(text) || {:error, "The message can't be empty."},
         true <- String.length(t) <= @max || {:error, "That's too long to arrive whole – keep it under #{@max} characters."},
         :ok <- Autogenesis.Automations.set_message(build_id(build), kind, auto_id, n, t) do
      row = "auto:#{kind}:#{auto_id}"
      {:ok, Enum.find(automation_messages(build, row), &(&1["id"] == id))}
    else
      {:error, _} = e -> e
      "" -> {:error, "The message can't be empty."}
      _ -> {:error, "That message is no longer part of this event."}
    end
  end

  defp set_automation(_, _, _), do: {:error, "Those words didn't come through."}

  defp row_of_auto(id), do: id |> String.split(":") |> Enum.take(3) |> Enum.join(":")

  # ── storage ────────────────────────────────────────────────────────────────

  defp stored(nil), do: %{}

  defp stored(build_id) do
    case Sandbox.Store.get_raw(build_id, @store_key, nil) do
      %{} = m -> m
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp host_texts_of(%{"texts" => %{} = texts}), do: Map.filter(texts, fn {_k, v} -> is_binary(v) and v != "" end)
  defp host_texts_of(_), do: %{}

  defp voiced(%{"voiced" => %{} = v}), do: Map.filter(v, fn {k, t} -> is_binary(t) and t != "" and voiced?(k) end)
  defp voiced(_), do: %{}

  # The host's words for one message, or nil.
  defp host_text(build_id, row, id) do
    case Map.get(host_texts_of(row), id) do
      t when is_binary(t) -> t
      _ -> legacy_host_text(build_id, row, id)
    end
  end

  # Mimi's words for one message on this event: the pass's, else the table's.
  defp mimi_text(row, id, meta), do: Map.get(voiced(row), id) || meta.default

  # ASKING-PLAN: words a host wrote for what the asks replaced – the chase's
  # one approved line, the countdown's "are you coming?" lines – are theirs,
  # so they carry to the ask that took over. Adopted into the row ONCE (a
  # later reset then really does go back to Mimi's words), and only while the
  # host has not written the ask's own words.
  @legacy_asks %{"ask.early" => "arc.d7.unsure", "ask.last" => "arc.d1.unsure"}

  defp legacy_host_text(build_id, %{"legacy_asks" => true}, _id) when is_integer(build_id), do: nil

  defp legacy_host_text(build_id, row, id) when is_integer(build_id) and id in ["ask.early", "ask.halfway", "ask.last"] do
    texts = host_texts_of(row)
    chase = Autogenesis.AutoChase.legacy_words(Autogenesis.AutoChase.get(build_id))

    adopted =
      for ask <- ["ask.early", "ask.halfway", "ask.last"],
          not Map.has_key?(texts, ask),
          t = Map.get(texts, Map.get(@legacy_asks, ask, "")) || chase,
          is_binary(t),
          into: %{},
          do: {ask, t}

    next = row |> Map.put("texts", Map.merge(adopted, Map.get(row, "texts") || %{})) |> Map.put("legacy_asks", true)
    Sandbox.Store.put_quiet(build_id, @store_key, next)
    Map.get(adopted, id)
  rescue
    _ -> nil
  end

  defp legacy_host_text(_, _, _), do: nil

  # ── Mimi's words for one event (ASKING-PLAN §2) ───────────────────────────

  @doc """
  The messages the voice pass may write for an event: the ones marked
  `voice: true` – the lines that carry the occasion's personality and go to
  the group. Called off, refunds, removals, confirmations, subjects, buttons
  and the chat's lines are never voiced: they must say exactly what happened.
  """
  def voiced_ids, do: for({id, %{voice: true}} <- @entries, do: id)

  @doc "May the voice pass write this message?"
  def voiced?(id), do: match?(%{voice: true}, entry(id))

  @doc """
  Keep the pass's lines that are safe to send, `%{id => text}` in, the kept
  ones out. A line is kept when it is a voiced message, within its length,
  carries no page binding, fills in nothing the platform cannot, and keeps
  EVERY fill-in the platform's own line uses – so a moved date or a new title
  can never leave a wrong fact in a message. House style: en dashes.
  """
  def keep_voiced(lines) when is_map(lines) do
    for {id, text} <- lines,
        voiced?(id),
        is_binary(text),
        meta = entry(id),
        clean = text |> String.replace("—", "–") |> String.trim(),
        clean != "",
        check(meta, clean) == :ok,
        Enum.all?(used_slots(meta.default), &String.contains?(clean, "{#{&1}}")),
        into: %{},
        do: {id, clean}
  end

  def keep_voiced(_), do: %{}

  @doc "Store the pass's kept lines for one event (replacing any earlier set)."
  def put_voiced(build_id, %{} = lines) when is_integer(build_id) do
    row = stored(build_id)
    Sandbox.Store.put_quiet(build_id, @store_key, Map.put(row, "voiced", keep_voiced(lines)))
    :ok
  end

  @doc "Has this event had its lines voiced?"
  def voiced_already?(build_id) when is_integer(build_id), do: Map.has_key?(stored(build_id), "voiced")
  def voiced_already?(_), do: false

  @doc false
  def used_slots(template) do
    ~r/\{([a-z_]+)\}/ |> Regex.scan(template, capture: :all_but_first) |> List.flatten() |> Enum.uniq()
  end

  # The row also holds the switched-off messages ("off"), so only "texts" is
  # rewritten here.
  defp put_override(build_id, id, text) do
    row =
      case Sandbox.Store.get_raw(build_id, @store_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    texts =
      case row do
        %{"texts" => %{} = t} -> t
        _ -> %{}
      end

    next = if is_nil(text), do: Map.delete(texts, id), else: Map.put(texts, id, text)
    Sandbox.Store.put_quiet(build_id, @store_key, Map.put(row, "texts", next))
  end

  defp build_id(%{id: id}) when is_integer(id), do: id
  defp build_id(id) when is_integer(id), do: id
  defp build_id(_), do: nil

  defp presence(s) when is_binary(s) and s != "", do: s
  defp presence(_), do: nil
end
