# Mimi Product Flow

*plans for now. memories for later.*

Everything a host and a guest can do on Mimi – and everything they can’t – traced from the code as it runs today, not from plans. Every rule here was read at the server check that enforces it.

## The two AIs

- **The AI developer** – Turns one sentence into the event’s page: a ready-made page for that kind of occasion, written in the host’s own words. Builds anything the host adds to it afterwards, and edits it when asked. Host-facing only.
- **The AI coordinator – Mimi** – Watches the event, raises what needs attention on the host’s desk, and acts only on jobs the owner hands over. Host-facing only.
- **For guests** – No assistant. Guests only ever get words a host approved. An AI button a page offers is part of that event, not an assistant.

## Who’s who

| Role | Who | What it means |
|---|---|---|
| **Host** | The owner – whoever created the event. | Every power on the event. The only person who can edit the page, change how it looks, let Mimi change the page, run it again, start it over, name or remove co-hosts, or delete it. Exempt from every rate limit. |
| **Co-host** | A member the owner makes a co-host. Needs an account. | Runs the event alongside the host: details, the event’s name, who can get in, the invite message, messages, approvals, lock-ins, join requests, the desk, Mimi’s jobs when the owner lets co-hosts hand them over, the words guests get, calling it off and putting it back on. Edits the page and its look by hand or by asking Mimi in Make it yours (Sep 26; asking since Sep 29). Can’t let Mimi change the page on her own, run it again, start it over, change what kind of event it is, name or remove co-hosts, or delete. Exempt from rate limits except photo uploads and Ask Mimi. |
| **Member** | An account on the event’s list by the host’s say-so: accepted an invite, was approved, redeemed an invite code, came along to a copy of the event, or was kept by a host. | Everything a guest can do, plus any page button that isn’t marked for hosts. Still gets in once the event is invite-only. Can send email invites unless the host limits invites to hosts, and sees who was invited (names and answers, never addresses) where the guest list allows. |
| **Signed-in guest** | Has an account, arrived by the event’s link. | Sees the page and uses what the page opens to visitors. Once they RSVP, vote, sign the guestbook, post in chat, join the waitlist, tap Pay or add a photo, they’re recorded as having **come by the link** – not a member. They keep the guest experience (messages, the event on their home, can be made co-host), but can’t get in once the event is invite-only unless a host keeps them, can send invitations only while the host lets guests invite, at most 20 a day, don’t see who was invited, and don’t get other people’s payment handles, contact details or profile cards through the event. |
| **Link guest** | No account – tapped the share link. Known by a token saved on their device. | RSVPs, votes, chats and joins in without installing anything. Must give a name to RSVP or chat, and an email to say going or maybe. Can’t add photos or invite. |
| **Outsider** | No link, no invite, private event. | Denied. With an account they can ask to join (3 times a day); the owner gets a push. Without an account they’re told to sign in. |

**Invited is a status, not a role** (corrected Sep 15). Anyone above can hold a pending invite – invited, not yet answered. It lets them in on any rung and they can accept or decline; accepting makes them a member. (The server used to support a read-only look before accepting; no app version ever asked for one, and it was deleted with My Page in Sep 2026.)

### How people move between roles

- **Signed-in guest → came by the link** on their first RSVP, vote, guestbook entry, chat post, waitlist join, pay tap or photo – recorded only once it has gone through. Nothing tells them; the host hears “Sam joined … by the link”.
- **Link guest → came by the link** when they give their name – the same standing as a signed-in guest who took part.
- **Came by the link → Member** when the host invites them, approves them, or keeps them (People’s *Keep them*, or the keep-them question when the event goes invite-only), or when they redeem an invite code.
- **Link guest → account** when they sign in on the same device: everything the device’s guest token did, on every event, moves onto the account – but it only brings a place on an event’s list where the link still opens that event, unless they were invited.
- **Member → Co-host** only by the owner, from the guest list. Co-hosts must already be on the list with an account; making someone who came by the link a co-host makes them a member, and they stay one if it’s taken back.
- **Anyone → removed** by a host. Removal isn’t a ban: on an anyone-with-the-link event they can come straight back through the link.
- **Left or removed after the event** – they keep the memory, lose the door. **Before it** – the event disappears from their memories.

## The event’s life at a glance

| | Plan | Invite | Run-up | The day | After |
|---|---|---|---|---|---|
| **Host** | Type one sentence<br>The page is ready in seconds<br>Fix the details, pick a look and artwork on the page<br>Add what they want from the suggestions<br>Shape the page in edit mode | Share the link, QR or poster<br>Invite by email, contacts, CSV or friends<br>Choose invite-only or anyone with the link | Mimi’s desk flags what needs doing<br>Message people, approve, lock in a date<br>Hand jobs to Mimi – or don’t | Day-of countdown goes out<br>Let people off the waitlist<br>Photo drop opens | Wrap message and photo asks<br>Memories grid and album<br>Run it again next time |
| **Guest** | – | Tap the link – no account needed<br>See the page, the date, who’s going (if the host allows) | RSVP with plus-ones, needs, rides<br>Vote on dates, claim what to bring, chat<br>Hear the week-out and day-before reminders | Day-of message<br>Add photos (with an account) | Photos arrive in their memories<br>Like photos, see who came |

## The host’s journey

### 1. Create the event

- Tap **Create event**. The sheet asks for **one sentence** – a paperclip adds images, a PDF or a spreadsheet, and a microphone dictates.
- An optional **When** row says whether it’s one day, repeats, has a goal, or the group picks the day. Skip it and Mimi reads it from the sentence.
- Or **Browse** templates: preview one, tap *Use this template*, then set name, when, where and who. Or **Add past event** from Memories for something that already happened.
- Mimi’s quick first read picks the title and emoji, reads facts like the date, and quietly turns non-event requests into the occasion around them (“track my habits” becomes a 30-day challenge).
- It declines only for: things the platform can’t do (texting people, other apps, real payments, AI images, hardware), harmful content, gibberish, business software, and games Mimi has no block for (chess, tetris).

**Can’t:**

- Build more than **30 events a day** by prompt (templates and past events don’t count).
- Retry a failed build – it’s gone, and the day’s slot is spent.
- Pick who can see it, a look or artwork on this sheet – those are on the page the moment it opens.
- Name co-hosts on this sheet – invite them as co-hosts once the page is up. (A template or a past event still asks on its details step.)

### 2. The page opens

- There’s no waiting screen. The host stays on their events, the new one shows as building for a few seconds, and it **opens by itself** the moment it’s ready.
- Mimi picks a ready-made page for that kind of event – a gathering, a series, a trip, a drive, a day’s schedule or a group decision – and writes its words for this one: the name, the pitch, the section titles, and the starter items on a bring list.
- It opens with **Make it yours** for the host only – in the right-hand column on a wide window, as a bar along the bottom of a device (tap it to open, fold it back to look). It is the same panel the pencil opens later (see *Shape the page*); on this first open it also shows **What Mimi read** from the sentence – date, time, place, cost, spots and who can see it, each one tap to fix. If Mimi guessed one day and they meant every Friday, they can change that here.
- Nothing is required. Everything in the panel waits for **Save**; closing without saving keeps the event exactly as it was (it asks first when something is waiting). The first Save leads to inviting people.
- If people have already voted and the host removes the vote, Mimi asks first.
- Now and then Mimi can’t match the sentence to a ready-made page, and builds it from scratch instead – that takes a few minutes, and the event opens when it’s done.

**Can’t:**

- Add co-hosts from this panel – that is **People › Invite**.
- Change the kind of time (one day ↔ repeats) once people know the event – see *Change what kind of event it is* under Who can do what.
- See a friendly error when the event can’t be created – it shows raw technical text.

### 3. Shape the page

- **Make it yours** (the pencil – every host; there is no gear any more) is one panel for everything about the event: two sides behind one switch – **Details** (the name, When, Where, Who, Memories) and **Design** (the look, the components, Decorate, and Fixes when Mimi spotted some) – with the **Ask Mimi** box at its foot. Ask in your own words: a new name, date or place goes to the event's details, a look to its colours and fonts, new artwork to the artwork, a rewrite of the words to the words, an addition onto the add queue, and anything about people, messages or questions to the desk in one tap. Each ask gets one reply over the box (what changed, where it went, what waits for Save, with Undo); a block's “Ask Mimi to change …” puts a chip on the box; the next ask can be typed while Mimi works; and while Mimi redoes the whole event its hand edits wait. While it is open the event beside it is being edited: tap its words, and every block’s own tools – drag, add after, show or hide, colours, ask Mimi about this block, move, delete – whatever page the panel is on. **Add to it** is where new blocks come from, with Mimi’s ideas for the page on show first.
- **Everything in it waits for Save** – the page, the look, the details and every setting – and nobody else sees any of it until then. **Preview** shows how the event runs with the changes, and **Guest view** (in Preview) shows it as a guest would. Undo, redo and the edit history are one button. Leaving with something unsaved asks *Save*, *Discard* or *Keep editing*. What stays immediate: the cover picture, calling it off, handing it over, running it again, and the host using their own event (a song, the open sign, locking in a date from the vote).
- **Settings** (a row of Make it yours) holds the platform facts: when, where, RSVPs and spots, address and guest list privacy, photos, call it off. Hosts and co-hosts; run it again and start it over are the owner’s. A desk card that changes a detail waits for Save too, and says so.
- **Ideas for this event** (owner only, on the desk – *Run it*): up to six ideas, picked for the kind of event – a waitlist and a photo wall for a party, an availability grid for a group decision, a progress chart for a fundraiser. Three show, the rest behind *Show more*. Anything the page is actually MISSING is not an idea but a *Still needs doing* row with its own reason and **Add it**. The × on an idea means *not for this event*: it is not offered again there, and the next idea takes its place. Nothing is suggested that the page already has, and live weather only for an outdoor or partly outdoor event, or a trip – never indoors or online (the page's own weather follows the same indoor/outdoor setting in Settings).
- **Add** (an idea) or **Add it** (a row) and it’s **built in the background** while the host carries on – the desk never closes and edit mode never opens. The row says *Adding…* where it was tapped. When it lands, the event shows *Added to your event* with **Undo** and **Keep** for six seconds (above the desk, so it can be tapped even with the desk open on a device); tapping the words closes the desk, scrolls to the new block and makes it glow. **Undo** takes out that block and the names it brought – not a version rollback, so anything that landed since stays; it can’t once the block was deleted or rewired, and then says so. Every word in it can be tapped and changed like the rest. If it fails the row says *That didn’t work* with **Try again**. It’s saved as a version too. (Until Sep 17 these were a *Want any of these?* chip rail over the top of the page, and a desk row’s *Add it* took over the screen with edit mode.)
- **Edit with AI**: describe a change and the AI makes it, 150 a day. Inside a draft it lands in the draft.
- **Edit history**: jump back to any published version.
- **Artwork**: quiet, bold, photo or none; other looks; colours; words over the art; or *Make new artwork*.
- **Your looks** (Sep 17; each host their own): *Save this look* on *Make it yours › Look* keeps the whole look – colours, font, surface and style, corners, spacing, light or dark, background photo and treatment, motion – under a name, on the account. Saved looks show first in the look strip, drawn on this event; one tap wears it (staged into the draft while editing, live otherwise). Long-press or *…* on one: *Rename*, *Use on new events*, *Delete*; the same list is in Profile settings › *Your looks*. The one marked *Use on new events* is laid over whatever look Mimi picks on every new event – from a sentence, a template or *Add past event*. The artwork follows the colours. A cover photo is not part of a look.
- **Who can get in**: invite-only or anyone with the link (corrected Sep 17 – Public folded into the link; who is *shown* the event is **Show it to people you know**).
- **The event’s address**: `mimi.example/<handle>/<event-name>`. It follows the title, and every earlier address keeps opening the same event. A host with no username gets one the first time an event needs an address. Or **Get a custom address** like `name.mimi.example` on any event – Share then sends that; it can be changed or removed.

**Can’t:**

- Move the date of a one-day event whose day has passed – run it again for a new date, or make it repeat. (An event added as a past event keeps its date editable.)
- Turn an event that is over into an always-on or “date to be picked” one – that is a new occasion, so it runs again as a copy.
- Reset or rotate the share link. Going invite-only keeps members but not people who only came by the link: the host is asked “N people came by the link – keep them?” – *Keep all*, *Review* or *Remove all* (removing isn’t a ban) – from People’s *Who can get in*, Ask Mimi or *Publish* in the edit box, and a desk row holds the question until it’s answered, however the event went invite-only. Their open pages close with “This event is invite-only now – ask the host to let you in.” People marks each one “came by link”, with *Keep them*.
- Open a link-only event to strangers with a custom address – that only works on public events.

### 4. Invite people

- **Share** sends the invite text and link through the device’s share sheet. Everyone on the event can share.
- The **Invite** panel: email (optionally as co-host), a single friend, all friends at once, a CSV file, or device contacts. Plus a **QR code** and **Shareables** – the poster, link-preview card and invite message.
- The owner decides whether members may invite or only hosts.

**Can’t:**

- Invite by phone number – there’s no SMS.
- Send more than 20 email invites a minute or 100 an hour; import more than 20 addresses at a time.

### 5. Run it with Mimi

- **Run it** opens the host’s desk: the event’s phase, the rows that need you, Mimi’s two-line read, her jobs, and the latest of what ran.
- Each row has one action: open a message Mimi drafted, post in chat, or tap *Do it* on one of Mimi’s fixed actions. Words to guests always confirm first.
- The **ask box**: ask Mimi anything about the event. She can propose up to two actions per answer – every one is a button the host taps. **Everything Settings, People and the artwork sheet can do is askable** (Sep 17): who sees the address and guest list, who may invite, chat replies, the photo drop and checking photos first, RSVP rules, check-in, what done looks like, calling it off and putting it back on – and for the owner, naming or removing a co-host, new artwork or its look, one of their saved looks (“use my brand look”), the custom address, running it again, and changing the page (*Change the event* › *Do it*). Each comes back as a card showing before → after, and the tap writes through the same save as the static door (`host_card.ex`). Mimi never offers delete or *Start it over* – she says where they are.
- **Watching for you**: “tell me when 20 are going”. Mimi shows the sentence she understood; *Watch it* saves exactly that.
- **Mimi’s jobs**: every job is Off, *Tell me* or *Handle it* (a job Mimi can only run, like the countdown, is just Off or *On*). The owner flips them; co-hosts can hand a job over only while the owner allows it, and any host can take one back. **Let Mimi handle it all** (top of Mimi’s jobs, and on the create wait screen) turns every job on at once – the chase in Mimi’s own words if the host never wrote any, change notices, reminders to people who took something on, the page, and anything the host had paused. It first shows *What guests may get from Mimi*, with the button at the top so it is one tap for a host who knows. It is a shortcut, not a mode: afterwards every job is still its own switch. **What guests get** lets the host read, rewrite, reset and test every message a guest can receive – the rule since Sep 17: if a guest can get it, the host can read and edit it. Messages that belong to no job (invitations, letting someone in, calling it off and back on, Mimi’s hello) are under **Other messages guests get** at the foot of Mimi’s jobs. Each shows exactly what goes out, with this event’s details filled in, at any time – none is written by a model.
- Once a day, handed-over jobs act and anything important goes into **one push per event**. Mimi stays awake until 3 days after the event.
- **Check people in** (optional, off by default – Settings › RSVPs and spots, or ask Mimi): every guest who is going or maybe gets a code next to their RSVP, a QR plus eight characters to read out. Hosts and co-hosts open the door from the desk on the day or from People any time: scan codes, type one, tick guests off the list, add walk-ins, fix how many came, undo a wrong tick. The door shows **here · going · spots** side by side. Nobody is ever turned away by it. Only hosts see who has arrived – unless the host turns on **Show guests who’s here**, which puts a *here* mark beside arrived guests in the RSVP list for anyone the guest-list setting already lets see it. Once anyone is checked in, the memory counts and names who actually came instead of the RSVPs; each round of a series starts empty.

**Can’t:**

- Let Mimi move the date or the details, start over, or run it again (that makes a new event, not this one) – never automatic, whatever the switches say. (Telling everyone about a change and reminding people who took something on can be handed over since Sep 17.)
- Let Mimi change the goal floor, identity, co-hosts, roles or visibility – no such action exists.
- Pause “telling people about changes”, “photos waiting” or Mimi’s first hello (each countdown message and each room line CAN be switched off on its own since Sep 17 – Mimi’s jobs › the job › its words).

### 6. Message people and change plans

- **Message people**: everyone, members, guests, going, maybe, haven’t answered, or picked people – in-app, push and email. Guests without accounts get email.
- **Edit what you sent** from Messages → Sent (the pencil, or a long-press): the words change in everyone’s app, marked *edited*. Pushes and emails already sent keep the old words – nothing is sent again. Sends from before Sep 17 2026 can’t be edited.
- **When plans change**, the save offers *Blast*, and a desk row stays until someone does. Sending clears it, so nobody is told twice. With the change notice handed to Mimi, the save says instead that she will tell everyone about ten minutes after the last edit – so three tweaks to the time are one message.
- **Lock in** the winning date, weekly slot or place from a vote – the event becomes dated, weekly, or gets its venue.
- **Repeating events** reset each round by themselves the day after, or by hand with *Start next round*.
- **Goal and floor**: set what done looks like, a target and a minimum. Mimi warns as the deadline nears – and can call it off if the owner handed that job over.
- **The countdown**: guests hear a week out, the day before, on the day and the day after (repeating events get a shorter set). Hosts get a day-before brief.

**Can’t:**

- Send a guest a word that can’t be filled in – every sentence is checked, 320 characters max.

### 7. Manage people

- **Approvals**: when RSVPs need approval, “N people want in” opens Approve / Not now. When photos are checked first, hosts show each photo to everyone or keep it hidden – on the page or in the photo drop – and can hide an approved one again later. Hiding never deletes; the person who added it still sees it.
- **Join requests** from outsiders come to the owner as a push with approve and decline.
- From the guest list: make or remove a co-host (owner), remove someone, **remove and don’t let back in** (a ban from this event – no link, invite, join request or open page gets them back; a guest is kept out by device and email), or block them platform-wide. *Not allowed back* lists who is banned, with *Let back in*.
- **Chat**: hosts delete any message. When someone reports a message, hosts get a push and a desk row with *Remove message* / *Keep it*; reports about a host’s own words go to Mimi’s team only.

**Can’t:**

- See who reported a message – reports never name the reporter.
- Keep a determined guest out for good – a guest who clears their device and gives another email can come back by link.

### 8. End it

- **Call it off** (owner): everyone is told in the same tap – even people who muted – calendars get the cancellation, nothing is deleted. **Put it back on** tells them again.
- **Change it in words** (host): ask Mimi or type it in the edit box – “move it to the 12th”, “we’re at Rosa’s now”, “make it monthly”. Mimi answers with a card showing before → after, one tap to apply; in edit mode it waits for Save with the rest of the changes. Settings does the same by hand.
- **Make it repeat** (owner): a one-day event becomes a series – if its day has passed it becomes the first round, and everyone stays on. A series can be extended or ended, even after it finished.
- **Run it again** (owner): a new event with the same page, details and artwork. The host picks who is invited along – the people who came, everyone who said yes, or nobody – and can make the copy a different kind of event.
- **Start it over** (owner): same event, answers and guest list cleared – refused once it has happened and holds other people’s photos, messages or guests.
- **Delete** (owner, from the home card): shows the toll first – photos, messages, guests, and whose memories it removes.

**Can’t:**

- Call off an event quietly – the notice always goes.


## The guest’s journey

### 1. Arrive

- Tap the link from the group chat. **No account, nothing to install** – the page opens on the web.
- **Anyone with the link** events open for anyone who has any of the event’s addresses. **Invite-only** events open only for the list and invite codes; anyone else lands on *Ask to join*.
- Invited by email without an account? The link carries a code that lets them in on any event, private included.
- Signed in and not allowed in? *Ask to join* pings the owner.

**Can’t:**

- Open a link-only event from its custom address – strangers only get in by address on public events.
- Ask to join without an account.
- Preview an invite before accepting – the server supports it, the app doesn’t offer it.

### 2. Look around

- The page draws for **each viewer**. The host decides whether guests see the **street address** (always, after answering, or once approved – and optionally not before a set time, with a countdown until then) and the **guest list** (everyone, after answering, or hosts only – guests then see counts).
- Nobody but hosts sees other people’s dietary needs, rides, answers to the host’s questions, the waitlist or pending answers.
- *Add to calendar* is on the guest bar for events with a date.

**Can’t:**

- See who asked a question or left a sticker unless that block allows it. The host sets it on the block: questions to hosts, everyone or nobody (default hosts); stickers to hosts or everyone (default everyone). Guests are told before they act, and a change never shows more than they were told.

### 3. RSVP

- **Going, maybe or can’t**, with plus-ones (up to 10, or the host’s cap), the names of who they bring, their dietary and access needs, how they’re getting there, and up to six questions from the host.
- Link guests give a name, and an email to say going or maybe. The first *going* returns a calendar link.
- Full? They’re offered the waitlist. Needs approval? They see “waiting for the host”.
- When the host checks people in, going and maybe guests get **Show code** under their answer – their own QR and code for the door, which turns into “You’re checked in” once they are.

**Can’t:**

- RSVP after RSVPs close – by the host, the deadline, the event ending or being called off. Hosts still can.
- Take a seat past capacity.
- Answer for someone else, or give ride-sharing consent on their behalf.

### 4. Take part

- **Vote** in a date poll (one vote per person per date), an availability grid or a poll.
- **Claim** things to bring, sign up for slots, tick shared checklists.
- **Guestbook**, **stickers**, **reviews** (1–5 stars), **questions to the host**, **reactions**, **comments**, shared **games**.
- Any other page button works if the page **opens it to visitors**. The builder opens safe ones automatically – adding a record, reacting, a single notify – and never opens checkout, live-data refresh, AI, export or payments.
- Change or remove **their own** entries.

**Can’t:**

- Lock a date, settle a slot or place, seat someone, close RSVPs or answer questions.
- Type into shared live fields on the page – guests draft on their device and submit.
- Change or remove someone else’s entry.

### 5. Chat

- Everyone admitted can **read** the event chat. Writing takes an account (owner, Sep 25 2026) – a link guest gets *Sign in to write* – and makes a signed-in guest a member.
- A guest’s message stops notifying people past 40 people; a host’s always notifies.
- **Edit** your own message (long-press or …): everyone sees the new words marked *edited*, and nobody is notified again. A report keeps the words as they were reported.

**Can’t:**

- Edit someone else’s message – only the sender can. (Anyone can **delete** their own message and **report** someone else’s – the reported message disappears for them at once.)
- Talk to Mimi – the assistant is the host’s, enforced on the server. Guests do **meet** her (Sep 17): the first thing Mimi sends a guest on an event – a nudge, a change notice, a chat post – ends with one line, “Hi, I’m Mimi 👋 I’m helping Sam with Taco night.”, never again after that (`mimi_intro.ex`). Tapping *Mimi* on her notices in the group chat opens *Who’s Mimi?* – a panel in the event’s colours – in her own voice, two lines: Sam’s helper for the event, and questions go to Sam. ONE door since Sep 17 (owner: “overdone”): the *Who’s Mimi?* links on Alerts rows and Just you rows, and the one on the end of the introduction, are gone – the signature (“Mimi, for Sam:”) and the one introduction give a guest the context. Nothing about her was ever in a push or an email except that introduction line.

### 6. Hear from the event

- The countdown (week out, day before, day of, day after), host messages, chat digests, approval and waitlist news.
- Accounts with the app get **push**; everyone else gets **email** – link guests only if they left one, and chat emails at most every 3 hours.

**Can’t:**

- Mute a change of plan, a cancellation or a restoration – those always arrive.

### 7. Step back

- **Mute** the event (accounts, from Messages → Just you). **Unsubscribe** from event emails (link in every email). Change the RSVP to no or clear it – clearing works even after RSVPs close.
- **Report** a guestbook entry, review or voice clip.

**Can’t:**

- Mute as a link guest – no button.
- Block someone out of event chat – blocking doesn’t reach chat or pages.

### 8. Come back later

- **Sign in on the same device** and everything the guest did moves onto the account.
- **New device as a link guest**: “I have a code” moves their name, role and RSVP across.
- The guest identity on a device lasts **90 days** without a code.

### Mimi’s actions – what can run without a tap

| Action | Runs by itself? | Who may tap it |
|---|---|---|
| Message a group | Yes – with chase handed over (approved words to people who haven’t answered) or coverage handed over (the host’s coverage words to everyone) | Host, co-host |
| Post in chat | Yes – with questions (a when/where answer from the details) or weather (the forecast line) handed over | Host, co-host |
| Answer a question on the page | Yes – with questions handed over, when a drafted answer exists | Host, co-host |
| Let the next person in | Yes – with waitlist handed over (also messages that person) | Host, co-host |
| Close or reopen RSVPs | Yes – when the host’s own alert fires and alerts are handed over | Host, co-host |
| Call it off | Yes – with shortfall handed over, when the floor was missed after its deadline | Host, co-host |
| Tidy the page | Yes – with “shape the page” on: one change a day, never on the day, never a delete | Owner |
| Add to the page | Yes – with “shape the page” on: one a day, never on the day, not during an edit draft | Owner |
| Update the details | In practice only from a tap | Host, co-host |
| Move the date | Never | Host, co-host |
| Blast a change to everyone | Yes – with change notices handed over, about 10 minutes after the last edit | Host, co-host |
| Remind people who took something on | Yes – with reminders handed over | Host, co-host |
| Send the plan for tomorrow | Yes – with the plan for tomorrow handed over, the day before, to everyone coming | Host, co-host |
| Run it again | Never | Owner only |

## Memories for later

**Before the day**

- No photo box yet. Events with no date show it straight away.
- If the page has its own gallery, that’s the home for photos instead.

**On the day and after**

- The **Photos** block: *Add photos or videos* picks up to 20 at a time – a video plays on every device, and shows a still with a play mark on its tile. Tap any tile to open them full screen: swipe through, play a video, heart it, save this one or all of them, and – as a host – *Make cover*. Long-press your own photo – or any, as a host – to take it down.
- Link guests see the photos and a line: *Sign in to add photos – they stay yours, and they follow you into your own memories.*
- With **Check photos first** on, a new photo shows only to whoever added it and the hosts until approved.

**The day after**

- The wrap message goes out, with a photo ask when the occasion leaves photos.
- About a day after it ends, **live data freezes** – weather and scores keep their last value.

**As photos arrive**

- After a 5-minute pause, everyone who was there with an account gets one “photos added” notification, and the chat hears it too.
- Nothing the platform schedules goes out later than the day after – the wrap’s photo ask is the last word. Anything later is the host’s, scheduled by hand.

**Memories**

- The **Memories** button on home opens a grid of every past event – and every series still running, from its first finished round – each wearing its best face: the host’s pin, the most-liked photo, the first photo, the cover, or the artwork.
- Tap one for the **Memory**: photos on black, captions, the round, the date, how many came, who came (if the guest list allows), a heart per photo, *Make cover* for hosts, and save – this one or all of them.
- **Photos & files** is the album – every photo and video from every event, newest first, with the same heart, *Make cover* for hosts, and save one at a time.
- **Saving**: on a device a photo or video goes straight into the photo library, in an album named after the event (it asks once for permission to add). In a browser a single one downloads, and *Save all* downloads the event as one zip. Everyone who can see a photo can save it – link guests too. A video just added may take a minute before it can be saved.
- **Add past event** records something that already happened; its guest list becomes the attendance.

**Can’t:**

- Link guests can’t add photos, and have no memories, likes or album – those need an account.
- Nobody can add a picture from an outside link.
- The album saves one at a time – *Save all* lives on each event, not across every event at once.
- Members can’t take down someone else’s photo; nobody can un-approve one.
- Mimi can’t approve photos for the host – deliberately.
- Past events aren’t on the home list – they live behind the Memories button.

## Money

- The host saves **Venmo, Cash App or PayPal** handles in their profile, and can set a **cost per person** in Settings.
- A **Pay** button opens the host’s Venmo, Cash App or PayPal – or a pasted payment page like a Stripe link – **outside Mimi**, with the amount filled in where the provider allows.
- A **Cart** lets guests order: checkout counts stock down, totals the order and records it unpaid in one step. The host checks their Venmo and **marks it paid by hand**.
- **Settlement** splits shared costs: each balance and the fewest payments to square up, with a Pay chip on your own debt that opens the other person’s handle.
- Cancelling an order puts the stock back. No money moves.

**Can’t:**

- Take card payments, hold money, pay out, charge fees or show “payment successful” – Mimi never touches money.
- Refund – “cancel order” only restocks.
- Sell tickets with inventory or take ticket payments – capacity comes from the RSVP. (Door check-in exists, as a record of who arrived, never a gate – see Run it.)
- Pay a link guest through the app – payment handles only exist on accounts, and they only open between two people with a debt between them in the settle-up (with no settle-up, both must be members the guest list lets see each other).
- Read a member’s payment handle from the page – only the host’s own handles are public.

## What a page can contain

| Family | Blocks | Guests can | Only the host can |
|---|---|---|---|
| Event essentials – RSVP | Rsvp | Answer Going / Maybe / Can't, add plus-ones, a note, the host's questions ("asks"), dietary and access needs, how they are getting there. Join the overflow waitlist when full. | Close or open RSVPs, answer for someone else, approve waiting guests, set capacity and deadline (host = owner or co-host). |
| Event essentials – choosing the date / slot / place | DatePoll, AvailabilityGrid, Poll (with "settles": "place") | Vote on dates (one vote per person per date). Take their own vote back (`bc.ex:2342-2394`). Mark grid cells and vote in polls, if the page opens those actions (visitor rule). | "Lock in" the date (turns a "date to be decided" event into a dated one, `bc.ex:2451-2460`). Settle a weekly slot (`bc.ex:2529-2538`). Settle the venue from the winning poll option (`bc.ex:2587-2595`). Add or remove candidate dates (`bc.ex:2005-2020`, `autogenesis/lib/autogenesis/host_editors.ex:59`). |
| Event essentials – schedule and "next up" | NextUp, Agenda, Countdown, Calendar, DayStrip, Timeline | View only. | Set the next date, time and place (NextUp host editor → `set_when`, `bc.ex:2657-2665`). Add, change or remove Agenda rows on the normal page (`bc.ex:2012`, `host_editors.ex:36`). |
| Event essentials – seats, slots, waitlist, open/closed | SeatingChart, SlotBoard, SlotPicker, Waitlist, OpenSign | Take or leave a seat or slot through the page's claim action (visitor rule). Join the waitlist and see their place. Leave the waitlist: own row only (`bc.ex:4405-4419`, `bc.ex:4486-4509`). | Seat someone else (`bc.ex:2819-2828`). Free up or delete slots and add openings (SlotBoard host view, `host_editors.ex:53`). Pause/Resume "taking orders/bookings" (OpenSign writes through the host-only field door, `bc.ex:4741-4748`). Remove waitlist rows. |
| Collecting from guests – forms and inputs | Form, CollectionForm, FormCard, ContactCapture, TextInput, TextArea, NumberInput, SearchInput, Select, RadioGroup, MultiSelect, Checkbox, Toggle, Slider, RangeSlider, Stepper, Counter, CounterRing, DatePicker, DateRangePicker, Rating, SegmentedControl, TagInput, CategoryField, MemberPicker, PlaceInput, MapPicker, FileInput, SignaturePad, VoiceRecorder | Fill in drafts on their own device and submit through a visitor-open action (usually "add a record"). | – (structure changes need edit mode) |
| Collecting from guests – lists, checklists, status | Checklist, CheckRow, StatusToggle, StatusButton, StatusFlow, Kanban, Matrix, List / Table with rows | Add rows, tick shared items, bump tallies (communal). Change or remove **only their own rows** when the action is visitor-open (`dates.ex:32-53`, `dates.ex:251-262`). | Edit Checklist rows directly on the page (`host_editors.ex:45`). Change or remove anyone's row (hosts bypass every own-only rule, `dates.ex:238-241`). By default, StatusFlow advance buttons show to the owner only (`cref.ex:738-739`). |
| Social | Guestbook, StickerWall, Reviews, QABox, ReactionBar, CommentThread, ChatThread, AvatarGroup, SocialRow | **Guestbook / stickers:** sign or drop one; remove their own (`bc.ex:1821-1905`, `bc.ex:1918-1945`). **Reviews:** 1–5 stars plus text (`bc.ex:2053-2110`). **Q&A:** ask (the box says who will see their name); remove their own (`bc.ex:2127-2177`, `bc.ex:1932`). **Reactions:** one per person per post (`ae.ex:4052-4063`). **Comments:** post; delete their own. | Remove any guestbook entry, sticker or review. Answer Q&A questions (only answered ones show publicly). All through the host collection door (`bc.ex:1686-1702`). |
| Media and photos | Image, Icon, Avatar, ImageViewer, PdfViewer, PhotoGallery, Collage, Carousel, HeroCard, MediaCard, AudioPlayer, VoiceNote, VideoEmbed, AttachmentList, Currently | View. Link guests **cannot** add to the platform photo drop: an account is needed (`bc.ex:2194-2200`, `bc.ex:2246-2247`). Signed-in guests can add, and adding a photo records them as having come by the link – not a member (`sandbox.ex record_participation/2`). Remove their own photo (`bc.ex:2298-2311`). | Fill the page's photo grid, collage, video and song slots, and remove any photo (`bc.ex:4741-4748`, `bc.ex:2310`). **Currently** (book/film wall) is **owner-only**, not co-host (`bc.ex:4530-4538`). |
| Live outside data | WeatherCard, AirQualityCard, StandingsTable, Scoreboard, LocalTime, AsyncContent (loading wrapper) | See data fetched when anyone opens the page (on-open fetches run for every viewer, `autogenesis/lib/autogenesis/builds.ex:253-313`). A guest "refresh" button works only if the author opened it to visitors. Fetches are never auto-opened (`vgr.ex:120-125`). | Nothing extra: data is not host-gated. Retiming or pausing scheduled refreshes is **owner-only** (see automations). |
| Games | Quiz, SlideMergeGrid, WordGuess, MemoryGrid, DiceRoller, CardDeck, TicTacToe, ConnectFour, Minesweeper, SlidingPuzzle, SpinWheel, Bracket, Leaderboard, Timer, IntervalTimer, Calculator | Play on their own device. Shared-board TicTacToe/ConnectFour moves go through `game_move`, which guests can use too. Posting a score or advancing a bracket needs a visitor-open action. | – |
| Stats and charts | Chart, Sparkline, Funnel, StatCard, StatRow, StatCluster, Stat, Gauge, ProgressBar, ActivityRings, KeyValue, DefinitionList, List, ListRow, MediaRow, Table, Match, Steps | View (what they see is shaped by the page's read scopes). | – |
| Layout and text | Page, Band, Container, Section, Flex, Card, Divider, Modal, Spacer, Heading, Text, Markdown, Overline, Badge, Alert, Callout, Skeleton, Banner, Chip, ChipGroup, EmptyState, Accordion, Tabs, TabPanel, TabView, Sidebar, NavBar, PageHeader, ProfileHeader, StickyBar, Fab, Tile, Menu, Toolbar, Button, Link, EditInline, QRCode | View and navigate. | Fix the event's words in place (EditInline and editable headings) without edit mode. Restructure the page (edit mode is owner-only). |
| Money | PayButton, Cart, Settlement | Tap Pay; pay or ask someone they owe on a settle-up row; place an order when the event opens it to them. | Set the payment link and the cost per person. |

## Everyone’s account

- **Sign in** – Email link and 6-digit code in the same email, Google, Apple, or a password. Asking for a link with a new email creates the account.
- **Home** – One list of events down a date spine: what’s building, **Today** (today’s events plus always-on pages), then forward by date, events friends show them, marked *From*, and a **No date yet** section at the end. Past events live behind **Memories**.
- **The bell** – Everything that reached you – deliveries, friend requests, invites, event activity – grouped by day, with notification settings behind the gear.
- **You** – Name, handle and email; *Edit profile* (username, signature, photo, pronouns, language, region, time zone, your looks, hide my email, blocked users, password, log out, delete account) and *People*.
- **People** – Friend requests, your community, people you’ve met, search, and direct messages – friends only (the sender can edit or delete theirs).
- **Notifications** – Quiet hours (push only) and a channel grid – in-app, email, push – for messages, Mimi, your alerts and event activity.
- **Delete account** – First shows what happens to each event they host, then type DELETE. Every live connection closes. An event they host with other people on it passes to a co-host, else to whoever joined earliest (people who came by the link last), who is told; one where only guests or past participants took part is kept as a memory under a platform account (called off if it hadn’t happened yet); only events nobody else took part in are deleted. Everything they added to other events – photos, guestbook lines, RSVPs, likes, check-ins – is removed, and their files are deleted in the background.

## Who can do what

Every capability once, as the server enforces it today. The five columns are the people in *Who’s who*: the host (the owner), a co-host, a member (on the guest list by invitation), a signed-in guest (an account that came by the link) and a link guest (no account). ✓ can · ✗ can’t · a phrase means *sometimes*, and says when · – doesn’t apply.

### Creating and shaping

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Create an event from one sentence (with images, a CSV or PDF) | ✓ | ✓ (as host of the new event) | ✓ (as host of the new event) | ✓ (as host of the new event) | ✗ (needs an account) | Create event sheet; paperclip in the sentence field | `user_channel.ex handle_in("create_build") – daily quota; request_prompt_upload_url` |
| Start from a template or add a past event (no AI call) | ✓ | ✓ (as host of the new event) | ✓ (as host of the new event) | ✓ (as host of the new event) | ✗ (needs an account) | Browse › Preview › Use this template; Memories › Add past event | `user_channel.ex clone_template_to_build / create_past_event` |
| Change the event's details (place, spots, cost, plus-ones, RSVP deadline, goal…) | ✓ | ✓ (not Make it yours on a brand-new event) | ✗ | ✗ | ✗ | Settings; Make it yours › Details on a new event | `build_channel.ex set_event_details – host gate; user_channel.ex set_build_facts – owner` |
| Change when it happens, or let the group pick the day or place | ✓ | ✓ | ✗ | ✗ | ✗ | Settings › When; NextUp; Ask Mimi; edit mode "Vote on a date/place" | `build_channel.ex set_when / set_group_picks / apply_fact_change – host gate` |
| Change what kind of event it is (one day, repeats, a drive…) | some moves only while it's fresh – otherwise Run it again | ✗ | ✗ | ✗ | ✗ | Settings › What kind of event; Ask Mimi; Make it yours on a new event | `build_channel.ex apply_fact_change – FactChange.owner_only? (shape); shape_options; set_build_facts shape lock` |
| Rename the event or change its emoji | ✓ | ✓ | ✗ | ✗ | ✗ | Home card › Edit name & icon | `user_channel.ex update_title / update_icon – Helpers.fetch_hosted` |
| Change who can get in (invite-only or anyone with the link) | ✓ | ✓ | ✗ | ✗ | ✗ | People › Who can get in; Ask Mimi | `user_channel.ex set_visibility → Sandbox.set_visibility – host gate; apply_fact_change` |
| Get, change or remove a custom address | ✓ | ✗ | ✗ | ✗ | ✗ | People › Get a custom address | `build_channel.ex set_slug → Sandbox.set_slug – owner` |
| Edit the event in edit mode (blocks, palette, undo, versions, publish) | ✓ | ✗ | ✗ | ✗ | ✗ | Event › Edit; edit bar; version history | `build_channel.ex draft_start / draft_node_op / draft_undo / select_version / publish_draft / discard_draft – owner` |
| Change the event's look (theme presets, colours) | ✓ | ✗ | ✗ | ✗ | ✗ | Make it yours › A look; edit mode › Style | `build_channel.ex draft_theme / draft_clear_styles; user_channel.ex set_build_theme – owner` |
| Change it by asking (Edit with AI) | ✓ (daily limit) | ✗ | ✗ | ✗ | ✗ | Edit bar; "Edit with AI" on a block | `build_channel.ex evolve → Inputs.do_evolve – owner, generation quota` |
| Change or remake the artwork, its colours, words over it or cover picture | ✓ (new artwork has a daily limit) | ✗ | ✗ | ✗ | ✗ | Make it yours › Artwork; artwork sheet | `build_channel.ex pick_motif / set_motif_* / set_cover_image / regenerate_motif – Hosting.with_motif_owner` |
| See, add or turn down Mimi's ideas; undo one that landed | ✓ | ✗ | ✗ | ✗ | ✗ | Run it → Ideas for this event (and a row's Add it); Try again or Clear on a failed one; Undo on the landing notice | `build_channel.ex list_additions / accept_addition / dismiss_addition / decline_idea / undo_addition – owner` |
| Fill in host content on the live event (payment link, video, song, photos) | ✓ (staged into their draft while editing) | ✓ (lands live, never in the owner's draft) | ✗ | ✗ | ✗ | Tap-to-edit on the event | `build_channel.ex update_owner_field / media_link_resolve / currently_add – host gate` |
| Run it again (a fresh copy) or start it over | ✓ (start over only if nobody else left things on it) | ✗ | ✗ | ✗ | ✗ | Settings › Run it again or start over; desk "Do it again" | `build_channel.ex fork_event / reset_event – owner; manager_act reuse_fork owner-only` |
| Call it off or put it back on | ✓ | ✓ (the other hosts are told who did it) | ✗ | ✗ | ✗ | Settings › Call it off; the banner or desk to put it back on | `build_channel.ex cancel_event / restore_event – host gate` |
| Delete the event | ✓ | ✗ | ✗ | ✗ | ✗ | Home card › Delete, with its toll shown first | `user_channel.ex delete_build – Helpers.fetch_owned` |

### Running it with Mimi

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Open the desk (Mimi's read, jobs, history) | ✓ | ✓ | ✗ | ✗ | ✗ | Run it | `build_channel.ex host_desk → Hosting.host_desk_reply – host gate` |
| Ask Mimi in the desk ask box | ✓ (daily ceiling, no per-minute limit) | ✓ (per-minute and daily limits) | ✗ | ✗ | ✗ | Desk ask box | `build_channel.ex ask_assistant – host gate; Editing.ask_assistant_guarded (spam_guard :assistant)` |
| Tap "Do it" on a desk row (tell everyone, remind them, let the next one in…) | ✓ | ✓ (except Do it again) | ✗ | ✗ | ✗ | Desk rows | `build_channel.ex manager_act – host gate; Manager.owner_only? (reuse_fork)` |
| Hand a job to Mimi (Let Mimi act, weather, coverage, auto-chase) | ✓ | only while the owner lets co-hosts hand jobs to Mimi | ✗ | ✗ | ✗ | Mimi's jobs; chase sheet | `build_channel.ex set_manager / set_care / set_auto_chase – Manager.may_hand_over?/2` |
| Take a job back from Mimi | ✓ | ✓ | ✗ | ✗ | ✗ | Mimi's jobs | `build_channel.ex set_manager / set_care / set_auto_chase – switching off is any host's (Manager.hands_over?)` |
| Let Mimi shape the page, let co-hosts hand jobs over, or apply a tidy by hand | ✓ | ✗ | ✗ | ✗ | ✗ | Mimi's jobs › The page itself; desk "Hide it" | `build_channel.ex set_manager ("shape", "cohosts") / manager_shape – owner` |
| Pause or resume something that runs by itself | ✓ (own alerts only; a few safety rows never pause) | ✓ (own alerts only; a few safety rows never pause) | ✗ | ✗ | ✗ | Mimi's jobs | `build_channel.ex running_set → Running.set_enabled (guards?: not_pausable)` |
| Change what Mimi says to guests (words, coverage words, send a test) | ✓ | ✓ | ✗ | ✗ | ✗ | Mimi's jobs › Words | `build_channel.ex words_for_row / words_set / words_reset / words_test – Writes.with_host_build; set_care coverage_template` |
| Put a desk concern down (or undo it), or answer Mimi's check | ✓ | ✓ | ✗ | ✗ | ✗ | Desk rows | `build_channel.ex dismiss_concern / undismiss_concern / host_check – host gate` |
| See the event's full history and what's coming | ✓ | ✓ | ✗ | ✗ | ✗ | Latest › See all | `build_channel.ex host_activity – host gate` |
| Set a custom alert (preview, then Watch it) | ✓ | ✓ | ✗ | ✗ | ✗ | Desk ask box; Watching for you | `build_channel.ex preview_watch / commit_watch – host gate` |
| Have an alert close or reopen RSVPs when it fires | only while the alerts job is handed to Mimi | only while the alerts job is handed to Mimi | ✗ | ✗ | ✗ | Watching for you | `Notifications.run_event_actions – rule owner is a host, act switch and alerts family on` |
| Draft a message with Mimi | ✓ | ✓ (rate-limited) | ✗ | ✗ | ✗ | Nudge sheet | `build_channel.ex draft_nudge – host gate; spam_guard :assistant` |
| Message everyone, a group (going, maybe, not answered) or people you pick | ✓ | ✓ | ✗ | ✗ | ✗ | Message people; nudge sheet | `build_channel.ex broadcast_notification / notify_members – host gate` |
| See and correct what you sent | ✓ (their own sends) | ✓ (their own sends) | ✗ | ✗ | ✗ | Messages › Sent | `build_channel.ex list_sent_messages / edit_sent_message – host gate, sender's own` |
| Start the next round of a repeating event | ✓ | ✓ | ✗ | ✗ | ✗ | NextUp round line; desk | `build_channel.ex epoch_rollover – host gate` |
| See past rounds and who came | ✓ | ✓ | names if the guest list is shown to them | names if the guest list is shown to them | names if the guest list is shown to them | Past rounds | `build_channel.ex epoch_history – host or GuestPrivacy.list_allowed?` |
| Edit host lists on the event, seat someone, or move the plan | ✓ | ✓ | ✗ | ✗ | ✗ | Tap-to-edit on a schedule, checklist, slots or claim list | `build_channel.ex host_list_op / claim_assign / move_plan – host gate` |

### People and invitations

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Share the event link | ✓ | ✓ | ✓ | ✓ | ✓ | Share button | `join reply public_url (Access.public_url_for) – every admitted viewer` |
| Change the invite message | ✓ | ✓ | ✗ | ✗ | ✗ | Shareables › Write your own message | `build_channel.ex set_share_text – host gate` |
| Save the poster or link card | ✓ | ✓ | links reach them; no screen offers it | links reach them; no screen offers it | links reach them; no screen offers it | Shareables | `channel_serializer.ex build_detail "shareables" – ungated on purpose` |
| Invite by email, CSV, device contacts or friends | ✓ | ✓ | unless the host limits invites to hosts | once they've taken part, unless hosts only; 20 a day | ✗ (no account) | Invite panel | `build_channel.ex invite / invite_csv / invite_contacts / invite_friend / invite_friends → Invites.may_invite?/2 (admitted_member?); Invites.send link-guest daily cap` |
| See who was invited | ✓ (with addresses) | ✓ (with addresses) | names and answers if the guest list shows them | counts only | counts only | Invite list | `build_channel.ex list_invites – hosts / names / counts` |
| Approve or decline a pending RSVP | ✓ | ✓ | ✗ | ✗ | ✗ | Approvals sheet; desk | `build_channel.ex rsvp_approve – host gate` |
| Answer a request to join | ✓ | ✓ (the first host to answer settles it for all) | ✗ | ✗ | ✗ | Every host's push | `user_channel.ex respond_join_request – Sandbox.host?` |
| Name or remove co-hosts (also when creating or inviting) | ✓ (they must already be on the list) | ✗ (the co-host flag on an invite is dropped) | ✗ | ✗ | ✗ | Guest list › Make co-host; invite toggle; details step when creating | `build_channel.ex set_cohost – owner; invite (as_cohost owner-only); user_channel.ex declared_facts cohost_emails` |
| Remove someone, keep them out for good, or let them back in | ✓ (never the owner) | can't remove another co-host | ✗ | ✗ | ✗ | Guest list › Remove; Not allowed back | `build_channel.ex remove_member → Members.remove; unban_member → Members.unban – host gate` |
| Keep or remove people who came by the link | ✓ | ✓ | ✗ | ✗ | ✗ | "Keep them?" sheet after going invite-only; desk row | `build_channel.ex link_participants / resolve_link_participants – host gate` |
| Choose who sees the address and guest list, who may invite, and chat replies | ✓ | ✓ | ✗ | ✗ | ✗ | People › Who can get in; Settings | `build_channel.ex set_event_details (guest_privacy, guest_list, reveal_at, invite_policy, chat_closed) – host gate` |

### Arriving and taking part

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Open the event (or ask to join) | ✓ | ✓ | ✓ | invite-only events: ask to join, three a day | invite-only events: only with an invitation's code | Its address, custom address or old /e/ link; denied screen | `Access.authorize_join; Support.fetch_authorized; user_channel.ex request_join` |
| Accept an invitation or use a code (new device, another address) | – | – | ✓ (the person invited) | ✓ (the person invited) | rejoin code works only while the link is open | Invite card; name prompt › I have a code | `user_channel.ex respond_invite; build_channel.ex claim_participant (rate-limited per event)` |
| See the street address and arrival note | ✓ | ✓ | per the host's setting; never before a reveal time | per the host's setting; never before a reveal time | per the host's setting; never before a reveal time | Event details, map, calendar | `GuestPrivacy.address_allowed? / gate_detail` |
| See who's coming (names, People sheet) | ✓ | ✓ | per the host's guest-list setting | per the host's guest-list setting | per the host's guest-list setting | RSVP block; People | `GuestPrivacy.list_allowed? / gate_rsvp / gate_roster; build_channel.ex list_members` |
| See others' needs, lifts, answers, waitlist and contact left | ✓ | ✓ | ✗ (counts only; question tallies hidden too) | ✗ (counts only) | ✗ (counts only) | RSVP block; People sheet | `GuestPrivacy.gate_rsvp; Access.with_participant_contact – hosts only` |
| Tap a name to open someone's card (photo, handle, pronouns, links, events you've been to together, what they're hosting; *Add to community* / *Requested* / *Accept request*; *Message* only when you're in each other's community) | ✓ | ✓ | names shown, and both invited or already acquainted | names shown, and only people they already know | ✗ (only their own) | RSVP list; People | `build_channel.ex person_card – list gate, on roster, PersonCard.event_verdict/4; together: both there, it happened, the guest list lets the viewer see them (`person_card.ex mutual_events/2`); Message: `Messaging.can_message?/2`, the rule sends refuse on` |
| Answer going, maybe or no (plus-ones and their names) | ✓ (closed RSVPs refuse their own answer too) | ✓ (closed RSVPs refuse their own answer too) | ✓ | ✓ (counts as taking part) | with a name, and an email for going or maybe | RSVP block | `build_channel.ex rsvp_set → write_rsvp (by_host? false)` |
| Answer from the Home rail | ✓ (their own) | ✓ (their own) | ✓ | once they've taken part | ✗ (no rail) | Home card | `user_channel.ex rsvp_set – Sandbox.member?; BuildChannel.write_rsvp` |
| Answer the host's questions, needs and how you're getting there | ✓ (for anyone on the list; never someone's consent) | ✓ (for anyone on the list; never someone's consent) | ✓ (their own) | ✓ (their own) | their own, once they've answered with a name | RSVP going step, or later | `build_channel.ex rsvp_answer / rsvp_answer_for; write_rsvp (needs, transport, share_transport)` |
| Join or leave the waitlist | ✓ (can remove anyone) | ✓ (can remove anyone) | ✓ (their own spot) | ✓ (their own spot; counts as taking part) | with a name and an email | RSVP block; Waitlist | `build_channel.ex waitlist_join / waitlist_leave (own_only unless host)` |
| Answer for someone else, or close and reopen RSVPs | ✓ | ✓ | ✗ | ✗ | ✗ | RSVP list; desk; RSVP block | `build_channel.ex rsvp_set_for / rsvp_answer_for / rsvp_close / rsvp_open – host gate` |
| Vote in a date poll | ✓ | ✓ | ✓ (their own vote) | ✓ (their own vote; counts as taking part) | ✓ (no name needed) | Date poll block | `build_channel.ex date_poll_vote; names follow Writes.refresh_list_gate` |
| Lock in the date, repeating slot or place from a vote | ✓ | ✓ | ✗ | ✗ | ✗ | Date poll, availability grid, poll | `build_channel.ex date_poll_lock / slot_lock / poll_lock – host gate` |
| Turn check-in on and check people in (scan, code, list, walk-ins, undo) | ✓ | ✓ | ✗ | ✗ | ✗ | Settings › RSVPs and spots; People › Check people in; desk on the day | `build_channel.ex set_event_details (check_in); check_in_* → CheckInDoor.with_check_in_host` |
| Show your own check-in code | when going or maybe and check-in is on | when going or maybe and check-in is on | when going or maybe and check-in is on | when going or maybe and check-in is on | when going or maybe and check-in is on | RSVP block › Show code | `Components.rsvp_payload → CheckIns.guest_payload; app shows it on a going or maybe answer` |
| See who has arrived | ✓ (while check-in is on) | ✓ (while check-in is on) | if the host shows it and names are shown | if the host shows it and names are shown | if the host shows it and names are shown | RSVP block | `CheckIns.mark_here (check_in_public) after the guest-list gate` |
| Sign the guestbook or place a sticker | ✓ | ✓ | ✓ | ✓ (counts as taking part) | stickers freely; a guestbook entry needs a name first | Guestbook; sticker wall | `build_channel.ex guestbook_sign – Access.unnamed_guest? (name_required), stickers exempt` |
| Remove a guestbook entry, sticker or question | ✓ (anyone's) | ✓ (anyone's) | ✓ (their own) | ✓ (their own) | ✓ (their own) | The wall | `build_channel.ex sticker_remove (own_only; hosts bypass)` |
| Leave a review | ✗ (reviews are for guests; composer hidden) | ✗ (reviews are for guests; composer hidden) | ✓ | ✓ | once they've given a name | Reviews block | `build_channel.ex review_submit – refuses hosts (code "host"), name_required` |
| Ask a question in the Q&A box | ✓ | ✓ | ✓ | ✓ | ✓ (no name needed) | Q&A box | `build_channel.ex qa_submit` |
| Answer questions, tidy lists, and keep or remove a reported message | ✓ | ✓ | ✗ | ✗ | ✗ | Q&A box; list edit; desk row | `build_channel.ex owner_collection_op / resolve_report – host gate` |
| Read the event chat | ✓ | ✓ | ✓ | ✓ | ✓ | Chat | `build_channel.ex list_messages – any joined viewer` |
| Post in the event chat | ✓ (even with replies off) | ✓ (even with replies off) | unless replies are off | unless replies are off; counts as taking part | with a name, unless replies are off | Chat | `build_channel.ex send_message → Inputs.send_message_guarded (chat_closed)` |
| Take back or correct a chat message | ✓ (remove anyone's; correct only their own) | ✓ (remove anyone's; correct only their own) | their own; correcting stops when replies are off | their own; correcting stops when replies are off | their own; correcting stops when replies are off | Chat › message menu | `build_channel.ex delete_message / edit_message → ChatModeration` |
| Report a chat message, guestbook entry, review or voice clip | ✓ | ✓ | ✓ | ✓ | chat reports need a name; others stored without a reporter | Report menu | `build_channel.ex report_message → ChatModeration.report_message; report_content → Moderation.report` |
| See what this event will send you, and mute it | ✓ | ✓ | ✓ | ✓ | ✓ (server allows; the switch lives in the account view) | Messages › Just you | `build_channel.ex whats_coming / mute_event – any joined viewer` |
| Add to calendar | ✓ | ✓ | ✓ (the street only if the address is shown to them) | ✓ (the street only if the address is shown to them) | ✓ (the street only if the address is shown to them) | Guest bar; event details | `GuestPrivacy.ics_url_for / ics_claim_allows?; share_controller.ex ics` |
| Leave the event | – (it's theirs) | ✓ (stops being a co-host) | ✓ | once they've taken part | ✗ (no account) | Home card menu › Leave this event | `user_channel.ex leave_build → Memberships.release` |

### Memories

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| See the event's photos | ✓ (all, including waiting and hidden) | ✓ (all, including waiting and hidden) | with approval on: approved ones and their own | with approval on: approved ones and their own | with approval on: approved ones only | Photos block, from the day of the event | `Access.memories_payload; Memories.items_for (approval gate)` |
| Add photos or videos | ✓ | ✓ | ✓ | ✓ (counts as taking part) | ✗ (asked to sign in) | Photos block › Add photos or videos | `build_channel.ex request_memory_upload_url / request_memory_video_upload / memory_add – account; drop open for adds` |
| Take down a photo | ✓ (any) | ✓ (any) | ✓ (their own) | ✓ (their own) | ✗ | Long-press a tile | `build_channel.ex memory_remove (own_only unless host)` |
| Like a photo | ✓ (likes show as counts, never names) | ✓ | ✓ | ✓ | ✗ (needs an account) | Heart in the viewer, the Memory screen and the album | `build_channel.ex memory_like (Access.drop_ref?); user_channel.ex memory_like (Helpers.memorable)` |
| Switch the photo drop or approval, and approve or hide waiting photos | ✓ | ✓ | ✗ | ✗ | ✗ | Settings › Photos; tile markers; desk row | `build_channel.ex set_event_details (photo_drop, photo_approval); list_pending_memories / approve_memory / hide_memory – Writes.with_media_gate` |
| Set the cover photo | ✓ | ✓ | ✗ | ✗ | ✗ | Make cover in the viewer, Memory screen or album | `build_channel.ex memory_pin; user_channel.ex memory_pin – host gate` |
| Save one photo, or all of them | ✓ | ✓ | ✓ | ✓ | ✓ (only what they can see) | Save in every full-screen viewer; Save all | `build_channel.ex media_download_url / memory_zip_url; MediaExport` |
| Hear when photos are added | ✓ | ✓ | if they answered going or maybe | if they answered going or maybe | ✗ | Push; Alerts | `ArchiveActivity audience (hosts + going/maybe accounts)` |
| Memories wall and each memory (photos, who came) | ✓ | ✓ | ✓ | once they've taken part | ✗ | Home › Memories; tap a tile | `user_channel.ex list_builds / list_memories / archive_memory → Helpers.memorable` |
| See the names of who came on a memory | ✓ | ✓ | if the guest list is shown to them | if the guest list is shown to them | ✗ | Memory screen | `Archive.memory – GuestPrivacy.list_allowed?` |
| Keep a memory after leaving or being removed | – | ✓ | ✓ | once they'd taken part | – | Memories wall (the event itself no longer opens) | `Memberships.release → Attendances.record; Memberships.memory_builds` |
| Photo album across events | ✓ | ✓ | ✓ | once they've taken part | ✗ | Memories › Photos & files | `user_channel.ex list_album → Helpers.album_builds` |

### Money

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Set the event's payment link | ✓ | ✓ | ✗ | ✗ | ✗ | "Set up payments" card | `build_channel.ex update_owner_field – host gate` |
| Tap Pay | ✓ (opens the payment link set on the event) | ✓ | ✓ | ✓ | ✓ | Pay button on the event | `device only – opens the link set on the event; no server call` |
| Set your own payment handles | ✓ (their own account) | ✓ (their own account) | ✓ (their own account) | ✓ (their own account) | ✗ (no account) | Profile settings | `user_channel.ex update_profile (payments)` |
| Set the cost per person | ✓ (their device sets the currency if none yet) | ✓ (never sets the currency) | ✗ | ✗ | ✗ | Settings | `build_channel.ex set_event_details – host gate; owner_locale only for the owner` |
| Pay or ask someone you owe | only someone in a settle-up debt with them | only someone in a settle-up debt with them | only someone in a settle-up debt with them | same; counts as taking part | same, once they've given a name | Settle-up row › Pay chip | `build_channel.ex pay_member_intent → Access.pay_capability → MemberProfile.payment_verdict (rate-limited)` |
| Receive money through a pay tap | once their handles are set | once their handles are set | once their handles are set | once their handles are set | ✗ (guests have no payment handles) | Their handles open on the payer's device | `MemberProfile.resolve_payment – account subjects only` |
| Mark a payment settled | ✓ | ✓ | the app offers it to the two people in it | the app offers it to the two people in it | the app offers it to the two people in it | Settlement row | `the page's own settle button under ordinary page rules` |
| Place an order | ✓ | ✓ | ✓ | never opened automatically; or once they've taken part | only if the page opens it – never automatically | Cart block › checkout | `build_channel.ex dispatch_action → Writes.authorize_tier / authorize_action; VisitorGateRepair never opens checkout` |
| Cancel an order and restock | ✓ (any order) | ✓ (any order) | their own if the button is marked own-only | if opened to everyone; own if marked own-only | if opened to everyone; own if marked own-only | Order list | `ActionExecutor void_order – own_only bypass is the hosting team` |

### Page buttons

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Tap an ordinary button (sign up, claim, add to a list) | ✓ | ✓ | ✓ | if opened to everyone, or once they've taken part | only if the page opens it to everyone | Any block on the event | `build_channel.ex dispatch_action → Writes.authorize_tier / authorize_action (open_to everyone); Writes.acting_tier (the list read live)` |
| A button kept for the owner or for hosts | ✓ | host buttons yes; owner buttons refused | ✗ | ✗ | ✗ | Any block; the words' pencil is a host button | `Writes.authorize_action owner_only / host_only; Writes.word_save_gate` |
| Type into a shared field | ✓ | ✓ | ✓ | once they've taken part | ✗ (fields are closed to anyone by the link) | Shared inputs on the event | `build_channel.ex update_input – external tier refused; declared binds only; Writes.acting_tier (the list read live)` |
| Play a shared game board | ✓ | ✓ | ✓ | ✓ | ✓ | Tic-tac-toe, Connect Four | `build_channel.ex game_move → GameEngine seat and turn rules` |
| Change a page value or run an on-device effect (go, copy, share) | ✓ | ✓ | ✓ | device-only steps open automatically; others if opened | device-only steps open automatically; others if opened | Counters, switches, timers; any button | `Writes.authorize_tier; VisitorGateRepair (sanctioned client effects, $local writes)` |
| Add to a list, or tick or count on a shared row | ✓ | ✓ | ✓ | Mimi opens these to everyone unless the page says otherwise | Mimi opens these to everyone unless the page says otherwise | Bring lists, sign-ups, shared checklists and tallies (anyone's row) | `VisitorGateRepair (@guest_array_add, @guest_array_communal, collection ops)` |
| Change, remove or set a field on a row someone added | ✓ (any row) | ✓ (any row) | any row, but only their own on buttons open to everyone | their own rows, on buttons opened to everyone | their own rows, on buttons opened to everyone | Row edit, remove or status buttons on lists and forms | `ActionExecutor Dates.own_guard (@guest_row_ops, guest_open); Writes.authorize_write_scope (row_scope author)` |
| React, vote or reveal | ✓ | ✓ | ✓ | reactions and reveals open automatically; votes if opened | reactions and reveals open automatically; votes if opened | Reaction bar, poll, secret-santa reveal | `VisitorGateRepair (react, secret_reveal sanctioned; vote is not)` |
| Costly or bulk buttons (clear a list, draws, points, timers, live data, AI) | ✓ | ✓ | ✓ | never opened automatically; or once they've taken part | only if the page opens it – never automatically | Reset buttons, raffles, "Refresh", "Summarise", "Snap a receipt" | `VisitorGateRepair @never and unsanctioned ops; Support llm_prompt / ai_extract` |
| Download a CSV | ✓ | ✓ | ✓ (only what their own screen shows) | never opened automatically; or once they've taken part | only if the page opens it – never automatically | Export buttons | `ActionExecutor export_data → project_for_export` |
| Tell one person (e.g. tell the host someone signed up) | ✓ | ✓ | ✓ | ✓ (opens automatically; recipients are people on the list) | ✓ (opens automatically; recipients are people on the list) | Sign-up and booking buttons | `ActionExecutor notify – members only, never on page open` |
| Email a guest who left their address (e.g. "your spot opened") | ✓ | ✓ | ✗ (silently does nothing) | ✗ (silently does nothing) | ✗ (silently does nothing) | Waitlist button | `ActionExecutor notify_contact → contact_notify_allowed? (owner, host or automation)` |
| Pay, contact, book or share with a person through a button | ✓ (handles only where that person's settings allow) | ✓ (handles only where that person's settings allow) | ✓ (handles only where that person's settings allow) | never opened automatically; or once they've taken part | only if the page opens it – never automatically | Page-built buttons | `Access.resolve_capability_effects → MemberProfile verdicts; VisitorGateRepair @never` |

### Accounts

| Capability | Host | Co-host | Member | Signed-in guest | Link guest | Where | Enforced at |
|---|---|---|---|---|---|---|---|
| Sign up or sign in (email link or code, Google, Apple, password) | ✓ | ✓ | ✓ | ✓ | ✓ (becomes an account) | Sign-in screen | `api/auth_controller.ex send_magic_link / verify_code / oauth / login_with_password` |
| Bring guest history into an account | – | – | – | ✓ (automatic when they sign in) | ✓ (by signing in on that device) | Automatic after signing in on the same device | `user_channel.ex absorb_guest → Identity.absorb_signed (token held)` |
| Set username, profile, photo or password | ✓ | ✓ | ✓ | ✓ | ✗ | Profile settings | `user_channel.ex update_profile / set_username / change_password` |
| Home rail | ✓ | ✓ | ✓ | once they've taken part; friends' events show "From" | ✗ (no rail) | Home | `user_channel.ex list_builds (owner or on the list) / list_friends_events` |
| Bell and alerts feed | ✓ | ✓ | ✓ | ✓ | ✗ | Home › bell | `user_channel.ex list_notifications` |
| Send, answer or cancel friend requests, or unfriend | ✓ (sending needs a username) | ✓ (sending needs a username) | ✓ (sending needs a username) | ✓ (sending needs a username) | ✗ | People › find people | `user_channel.ex send_friend_request (require_username, rate-limited) / respond_friend_request / unfriend` |
| Block or unblock someone | ✓ (across the whole platform) | ✓ (across the whole platform) | ✓ (across the whole platform) | ✓ (across the whole platform) | ✗ | People › person menu; Profile settings › Blocked users | `user_channel.ex block_user / unblock_user → Social` |
| Search for people | ✓ | ✓ | ✓ | ✓ | ✗ | People › find people | `user_channel.ex search_users → Social.search_users (rate-limited)` |
| Direct messages | friends only | friends only | friends only | friends only | ✗ | People › Message; guest list › Message | `user_channel.ex send_dm → Messaging.send_message (Social.connected?)` |
| Notification settings, quiet hours and push | ✓ | ✓ | ✓ | ✓ | ✗ (email unsubscribe only) | Alerts › gear; Notification settings | `user_channel.ex update_profile (notification_prefs) / set_quiet_hours / register_push_token` |
| Unsubscribe from email in one click | ✓ (turns off Mimi's alert emails) | ✓ (turns off Mimi's alert emails) | ✓ (turns off Mimi's alert emails) | ✓ (turns off Mimi's alert emails) | ✓ (stops all email from that event) | Link in every email | `participant_controller.ex unsubscribe / unsubscribe_account` |
| Delete your account | ✓ (events they host pass to a co-host or member) | ✓ | ✓ | ✓ | – | Profile settings › Delete account | `user_channel.ex delete_account_preview / delete_account → Accounts.Removal` |

## Limits and numbers

### Creating

- **Events from a sentence** – 30 a day per account
- **AI edits** – 150 a day, owner only; a failed create gives its slot back (up to 5 a day)
- **Suggestions added** – count as AI edits; at most 4 build at once on an event (and up to 10 across the platform).
- **Suggestions shown** – 6 at a time
- **Attachments** – images 4.5 MB, PDF 8 MB, spreadsheets 2 MB – first 3 images, 2 spreadsheets, 1 PDF used
- **Capacity · plus-ones · cost** – 1–99,999 · 0–10 · 0–999,999.99
- **Custom address** – 3–40 letters, digits and hyphens
- **Undo in edit mode** – 10 steps
- **Make new artwork** – 20 a day

### Guests, per person per event

- **Page taps, RSVPs, votes** – 60 a minute, 2,000 a day
- **Chat** – 10 a minute, 300 a day, 2,000 characters
- **Guestbook and stickers** – 3 a minute, 20 a day, 500 characters
- **Reviews** – 2 a minute, 10 a day, 1,000 characters
- **Questions** – 3 a minute, 15 a day, 500 characters
- **Waitlist joins** – 3 a minute, 10 a day
- **Photos** – 20 upload links a minute and 200 a day per event (each host: 60 a minute, 1,000 a day); 20 per pick. Every account also stops at 30 links a minute, 1,000 a day and 3 GB a day. Each link carries its size and lasts 2 minutes: images 15 MB, PDFs 8 MB, CSVs and voice 2 MB.
- **Ask to join** – 3 a day
- **AI page buttons** – one per connection every 5 seconds, 1,000 a day per event

### Hosts and Mimi

- **Email invites** – 20 a minute, 100 an hour
- **CSV or contacts** – 3 imports per 5 minutes, 20 addresses each
- **Invite all friends** – 100 per tap, no rate limit
- **Ask Mimi** – co-hosts 10 a minute, 100 a day; 200 a day for everyone, the owner included
- **Everything else** – the owner and co-hosts are exempt from the guest limits above, except photo uploads
- **Proposals per answer** – 2
- **Guest sentences** – 320 characters; 12 self-tests an hour
- **Chase** – at most 2 per person in any seven days (promised); each round of a series starts from zero
- **Mimi’s chat posts** – 6 a day per event
- **Digest** – one push per event per day, until 3 days after
- **Page changes by Mimi** – one a day, never on the day
- **Page schedules** – every 15 minutes to once a week, 5 per event

### Accounts

- **Sign-in link** – 3 per 5 minutes per email
- **Code** – 6 digits, valid 15 minutes
- **Password** – 8–72 characters
- **Username** – 3–30 letters, digits, underscore
- **Direct message** – 4,000 characters
- **Guest identity on a device** – 90 days

## Switched off, still wired

- **The waiting screen** – The live card, style and details form a new event used to open on. Still in the app and still drawn in the device tests, but nothing opens it: the page is ready in seconds and opens on its own, with *Make it yours* docked to it. Kept for events that have to be built from scratch.
- **Mimi’s follow-up questions at create** – “Who will use this?” and the gentle counter-offer for endless solo logs. Built, switched off in config.
- **Pick a look on the create sheet** – The server narrows generation by look; the app never sends one.
- **Mute for link guests** – The server keys mutes on the guest token; the only switch needs an account.
- **An ongoing time shape** – Valid on the server; there’s no chip for it.
- **Retired blocks** – 21 blocks (Grid, Breadcrumbs, Wizard…) still draw on old events but are never offered to the AI again.
- **The floating assistant card, “Addressed to”, the Done and Weather settings pages** – Kept, no longer linked.

## What we found

### Security and privacy

*Things a person outside the rules could see or reach.*

- **FIXED Sep 17 (ADDRESS-PLAN) – the link is no longer a secret, and a number opens nothing.** Events have readable addresses; every address resolves to the join key and a bare id never does (`share_view/2`, `resolve_token`). Was: **The share link’s secret can be read off a guessable event number** (confirmed in code) – A link-only event is meant to open only for people holding its unguessable link. But the old `/e/<number>` address, the calendar file and a custom address all redirect to the full secret link. Event numbers count up, so every link-only event can be found by walking them. The public API already refuses exactly this. `share_controller.ex:32-43, :316-318; public_controller.ex:88-100`
- **FIXED Sep 17 – taking a photo down takes its file down.** The file stops loading at once and is deleted after 10 minutes unless something else still uses it; deleting an event deletes its files after an hour with the same check, and files are cached privately for a day. Upload links now carry a size and type limit and last 2 minutes (`build_channel.ex memory_remove`, `uploads.ex`, `workers/upload_reclaimer.ex`). Was: **Taking a photo down doesn’t remove the file** (found by reading) – A removed photo stays at its address with a one-year cache, and photo files are served to anyone holding the address. Approval hides the row, not the file. The upload link also has no size limit. `file_controller.ex:15-23; uploads.ex:118-161, 247-275`
- **FIXED Sep 17 – taking part is no longer membership.** Someone who takes part is recorded as having come by the link: they can’t get in once the event is invite-only unless a host keeps them, send invitations only while the host lets guests invite (20 a day – Sep 16 2026), and don’t see who was invited or other people’s handles and contact details (`sandbox.ex record_participation/2`, `build_channel/members.ex`). Was: **Taking part silently makes a signed-in guest a full member** (found by reading) – Their first RSVP, vote or chat post adds them to the list. From then on they get in even if the event goes private, can invite others, and can see every invitee’s email address. `writes.ex:566-574; sandbox.ex:773-801; build_channel.ex:4944-4956`
- **FIXED Sep 17 – privacy holds on the server, not just on screen.** A guest receives answered questions and their own only, wherever a page loads them. Date-poll voter names never reach a guest the guest-list setting holds back – they get the dates and their own vote. Contact fields in page lists (email, phone and the like) are stripped from other people’s rows for everyone but hosts, and CSV exports cut the same; each person keeps their own row, and a page can share a field on purpose (`state_projection.ex pii_trusted?/1`). Was: **Privacy that only holds on screen** (found by reading) – Unanswered anonymous questions reach every device (the app hides them). Date-poll voter names ignore the “hosts only” guest-list setting. The server’s default hiding of email addresses and phone numbers in page lists never fires, because every viewer carries a role. `build_channel.ex:2119-2121, 2370-2383; state_projection.ex:726-728`
- **FIXED Sep 17 – people search is no longer an address book.** Names and usernames match from 3 letters; an email only finds someone when typed in full, and never someone who hides it. Searches are rate limited (`social.ex search_users/2`). Was: **People search matches email addresses** (found by reading) – Typing part of an email (a company domain) lists matching people, even when they chose “Hide my email”. `social.ex:398-409`
- **FIXED Sep 17 – deleting an account no longer takes other people’s memories.** Events they host pass to a co-host or the earliest member (who is told), or stay as a memory when only guests took part; only events nobody else took part in are deleted. What they added elsewhere leaves with them, so nothing is left broken (`accounts/removal.ex`, `workers/account_cleanup.ex`). Was: **Deleting an account breaks other people’s memories** (found by reading) – Their uploaded files are deleted but their photo rows stay in other events, which show broken images. Their own events are deleted too, taking everyone else’s memories of them. `accounts.ex:323-417; uploads.ex:165-197`

### Broken product promises

*Where what happens contradicts a rule the product stands on.*

- **FIXED – the plan for tomorrow reaches the people coming.** Every send checks one audience list (`Rsvps.blast_audiences/0`), which includes “coming”; an audience off the list sends nothing instead of reaching everyone. Was: **“The plan for tomorrow” goes to everyone, including people who never answered** (confirmed in code) – Mimi asks for the people coming. The send path only knew everyone, members, guests, going, maybe and not answered – anything else became everyone. `watchers.ex:408-411, 783-786; build_channel.ex:651-655; action_executor.ex:4370-4374`
- **FIXED – guests only get words the host read.** *Watch it* reads a sentence that isn’t an event pattern before the tap, and the row shows the exact message guests would get, in full; the tap saves what was shown, with no model call after it. Any other door that would save a message to everyone is refused (`watch.ex general_preview`, `automation_router.ex apply_spec words_read`, `host_desk_sheet.dart`). Was: **A model-written message can reach guests unread** (confirmed in code) – the fallback ran the general automation builder after the tap, which could create a scheduled message to everyone whose words nobody had read. `watch.ex:140-141, 205-224; automation_router.ex:363-383`
- **BY DESIGN – page AI buttons are part of the event.** An AI button on a page (a comedy night’s “tell me a joke”) is a feature of that event, and guests pressing it is intended. The no-guest-AI rule is about Mimi talking with guests, not about what a page does. Was listed as: **Page AI buttons put model output in front of everyone**. `support.ex:713-737; visitor_gate_repair.ex:120-125`
- **CHANGED Sep 17 – two a week, not two ever.** A lifetime cap spent itself in a long run-up's first days and in a series' first round; the cap is now two in any seven days, and a new round resets it (`auto_chase.ex sends_in_window/2`, `Epochs.rollover`). **FIXED – a chase stops at two per person, whichever way it goes out.** Every chase nobody tapped goes through one gate (`AutoChase.chase/3`): the scheduled moments and the “quiet for N days” row both count toward the two. The send now reaches only the people the gate picked – before, it counted them but sent to everyone who hadn’t answered. The quiet row keeps one id for a quiet spell, so it fires once, and when everyone is at the cap the host is told instead (`care.ex act/4`, `watchers.ex quiet_id/3`). Was: **Chase may go past its two-per-person promise** (found by reading) – With chase handed over, the daily sweep could also message people who hadn’t answered from a separate row, once a day for up to about 12 days, uncounted. `auto_chase.ex:9-11; watchers.ex:1992-2008; care.ex:273-277`
- **FIXED – scheduled AI refreshes fill.** The schedule runner hands AI steps to `LlmResult.run_effects/3`, the same write-back a tapped step uses. Was: **Scheduled AI refreshes never run** (found by reading) – The scheduler threw that step away but saved the loading flag, so the block could shimmer forever. `schedule_runner.ex:163, 345; support.ex:713`
- **FIXED – a suggestion too big for a quick add goes to the full builder.** When the quick planner gives up on a suggestion the host accepted, the same request runs through the ordinary edit (staged into an open draft), so the planner’s “nothing is lost” is true. Real failures still show *That didn’t work* with *Try again* (`addition_runner.ex escalate/4`). Was: **A failed suggestion promises a fallback that never runs** (confirmed in code) – the row said *That didn’t work*, and *Try again* made the same attempt. `scoped_edit.ex` (system prompt, “Escalating is free”); `addition_runner.ex:146, 151`
- **FIXED – checkout prices come from the page.** Every line is priced from the page’s own row – `stock` for limited items, `price_list` for the rest (food-truck declares its menu), or the one list that holds every item on pages built before `price_list` existed. A line with no row stops the checkout, and each recorded line carries the page’s price. The validator requires one of the two, and the builder is taught it (`derivations.ex checkout_unit_prices/4`, `action_shape_validator.ex`). Was: **Checkout trusts the device’s prices** (found by reading) – The “server-checked total” used the prices sent by the guest’s device unless the page set a stock price. `action_executor.ex:1988-1996`
- **Settlement’s *Mark paid* is only hidden on screen** (found by reading) – Anyone who can reach the event can record a payment between two other people. Left as is on purpose: no money moves, the row stamps on the server who recorded it, and settle-up names people by roster names, not accounts, so there is no identity to hold it to. `render_navigation.dart:1718-1723`

### Co-host gaps

*Where the app and server disagreed about what a co-host is.*

- **FIXED – co-hosts run the event, and see only what they can do.** Owner ruling: a co-host is invited to run it. Any host can now call it off and put it back on (the other hosts are told who did), hand jobs to Mimi and approve the chase and the words guests get, answer join requests, and fix the event’s words with the pencil. *Run it again* and *Start it over* are hidden from co-hosts, and the call-off refusal no longer talks about running it again. The nudge sheet opens with a draft for any host (fixed earlier, CLEANUP-PLAN). Was: **Co-hosts see buttons that refuse them** and **Co-hosts can do more on the server than the app lets them** (found by reading). `build_channel.ex cancel_event, restore_event, set_manager, set_care, set_auto_chase; writes.ex word_save_gate/3; ast_repair/navigation.ex; host_desk_sheet.dart; event_details_sheet.dart`
- **FIXED – the other co-host gaps.** Join requests reach every host, and the first answer settles them all. Co-hosts are exempt from rate limits except photo uploads and Ask Mimi, which is paid work. Only the owner can remove a co-host, the same as naming one. The event’s name and emoji were already fixed Sep 17. Still the owner’s by ruling: let Mimi change the page, edit mode, run it again, start it over, visibility and time shape, delete. Was: **Other co-host gaps** (found by reading) – join requests reached only the owner, co-hosts were rate-limited like guests, and co-hosts could remove other co-hosts. `user_channel.ex request_join, respond_join_request; notifications.ex settle_join_requests/3; access.ex spam_guard/3; members.ex remove/3`

### Dead ends and confusing behaviour

*Places a person gets stuck, or a switch does something unexpected.*

- **FIXED – Mimi’s “N photos waiting” row opens the photos.** The row carries a *Review* button: every waiting photo, each with *Show everyone* or *Keep hidden*. The host still decides each one; Mimi never does (`watchers.ex photos_waiting/3`, `host_desk_sheet/photos_waiting_sheet.dart`). Was: the desk row only pointed at the photo drop.
- **FIXED – a failed build can be tried again.** The request is kept with the event, and the failure snackbar offers *Try again* – the same sentence, attachments and declarations, on the same row. A failure that was ours gives its daily slot back (at most five a day); a decline is an answer and offers no retry. A crash reads “Something went wrong making this event – try again.” instead of the exception, and hitting a limit shows the limit’s own words (“You’ve made a lot of events today – you can make more tomorrow.”), not the raw reply (`builds.ex retry_generation/2`, `spam_guard.ex refund_generation_quota/2`, `user_channel.ex retry_build`). Was: no retry, the slot spent, the failed event deleted, raw technical text. `builds.ex:1007; home_screen.dart:1070-1082; edit_mode_bar.dart:255-262`
- **Left as is (owner, Sep 16) – reports.** Chat reports reach the event’s hosts; reports on DMs, hosts’ own messages, guestbook entries, reviews and voice clips are emailed to the moderation inbox. Hosts are already told, and that is enough for now. `moderation.ex`, `report_mail.ex`
- **FIXED – invite links work.** A signed-in person with an emailed invite code gets into a private event and becomes a member. The emailed rejoin link carries the guest’s RSVP to the new device, the same step the typed code runs (`access.ex reclaim_guest/3`). *Add to calendar* on a private event is a link signed for that viewer; it stops working if they are removed, and change emails leave out a link nobody could open (`guest_privacy.ex ics_url_for/2`, `share_controller.ex ics/2`). Was: the code refused, the RSVP left on the old device, the calendar link a 404. `access.ex:96-114, 181-216; share_controller.ex:201`
- **FIXED and ruled – doors.** Link guests can mute (the switch shows for them and works). *Message* on the guest list shows only for people in the viewer’s community, the rule the server sends by (`access.ex with_can_message/2`). The share link is not a secret any more – every address hands it out – so resetting it would change nothing; making the event invite-only is how a host shuts the link. Was: *Message* offered to everyone and refused after typing. `member_panels.dart; messaging.ex:27-28`
- **FIXED – switches do what they say.** *Let people add photos* off stops new photos and Mimi asking; photos already added stay on the album, the export and in account deletion (`memories.ex accepts?/2, spec_for/2`). Direct messages have their own switch (inheriting the old *Messages* choice), and friend requests are read at last, on all three channels. An in-app switch is honoured on the server: the row is kept already read, so the badge never counts what the list hides, on any device (`notifications.ex deliver/2`, `accounts.ex notification_channel_muted?/3`, `UserChannelService.bellCount`). Was: photos hidden everywhere, DMs under group chat, friend requests unread, a badge over an empty list.
- **FIXED – edit-mode rails.** Removing the RSVP asks first, and removing the last one (deleted or hidden) is refused while the address or the guest list opens only to people who answered, with what to change (`editing.ex rsvp_removal_ok/3`). The record page and the shells can no longer be cloned by name through the gallery door (`templates.ex server_owned_slug?/1`). The waiting screen’s theme writes to the page on purpose: nobody has seen it yet. Was: any RSVP deletable, `looking-back` cloneable as a forthcoming event. `draft.ex:655-676; templates.ex:559-561`
- **FIXED – paid model calls have ceilings.** New artwork 20 a day, the ask box 200 a day (the owner too), a page’s AI buttons 1,000 a day per event with five seconds between presses on a connection – `ai_extract` included, and a refused press settles its block instead of shimmering. Accepting a suggestion counts as an AI edit, at most four build at once, and a full registry drops failed records, never one still building (`spam_guard.ex @generation_quotas`, `pending_adds.ex`). Was: no limit on any of them. `build_channel.ex regenerate_motif, accept_addition; support.ex dispatch_effects`

### Wording

*Copy that says something untrue.*

- **FIXED – claims that can be false.** The called-off row says what the notice actually did: told everyone, or that Mimi couldn't and the host should (`announce.ex cancel_told/1`). Mimi's call-off summary and its confirm say "everyone on the event", which is who is told. *Make cover* refuses with "Only a host". Was: "Everyone on it was told" even when delivery failed; "Everyone who answered" while telling the whole list; "Only the host" to a co-host. `event_brief.ex cancelled_rows/2; manager.ex call_off; watchers.ex shortfall`
- **FIXED – em dashes in server copy.** The daily limits, "Invite them first – …" and "Could not save – try again." use the en dash. `spam_guard.ex quota_words/1; build_channel.ex`

*"Who wrote it" was removed (owner, Sep 16): signing Mimi on messages a host edits is by design.*

## Corrections to the old brief

- The home no longer pins undecided-date events above Today – they sit in a **No date yet** section at the end, and past events have left the list for the **Memories** button.
- A guest-facing AI was ruled out firmly until 12 September; it’s now an open question. The page AI buttons above are the closest thing that exists today.
