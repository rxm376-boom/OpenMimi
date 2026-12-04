defmodule Autogenesis.Funnel do
  @moduledoc """
  Privacy-conscious product funnel events, one append-only table.

  Design rules:
    * CLOSED event vocabulary — free-text event names rot into unqueryable soup.
    * Best-effort, never load-bearing: `track/2` swallows every failure. An
      analytics hiccup must never fail an auth request or a socket connect.
    * No IPs, no raw user agents, no tokens, no fingerprinting — only the safe
      correlation ids (install_id / client_session_id / attempt_id / conn_id)
      and the validated client descriptor.
    * props is a WHITELISTED small map (strings/numbers/bools), size-capped.

  Retention: raw rows are meant to be pruned at ~180 days by the DataPruner
  worker (rollups first if you want history beyond that).
  """

  import Ecto.Query
  alias Autogenesis.Repo

  # PAST-PLAN: `past_event_submitted` (client, off the past shell) and
  # `past_event_created` (server, off the door) are the past-event lane's two
  # halves. Two events rather than a prop on `build_cloned`, because the
  # question is how many people reach for this at all and a prop cannot be
  # counted without first knowing to look for it.
  #
  # TIME-SHAPE-PLAN / MODERATION-PLAN (Sep 16 2026): each carries `door` or
  # `path` in props so the two-doors rule can be measured – which door hosts
  # actually use, how often a card is offered and not applied, how often a
  # change is refused and why.
  #   fact_change_offered / _applied / _refused   a card or check, a write, a no
  #   fact_changes_staged / _published            the edit box's draft half
  #   shape_changed                               from / to / kind / round_closed
  #   version_restored                            path + whether votes moved
  #   member_removed / member_unbanned / ban_refused
  #   chat_message_deleted / chat_message_reported / chat_report_resolved
  #   dm_deleted / dm_reported / photo_hidden / photo_shown / report_emailed
  #
  # ADDRESS-PLAN (Sep 17 2026) – where events live:
  #   address_resolved     the app opened an address (props via: slug | address
  #                        | token | id, resolved, current – false when it was
  #                        an old handle, an old title's path or an /e/ link,
  #                        which is what says whether link history earns its
  #                        keep); crawlers stay on link_hit
  #   handle_minted        a host with no username got one (props reused)
  #   handle_changed       a person changed a username they had (the old one
  #                        stays theirs and keeps opening their events)
  #   custom_address_set   claimed / changed / removed / refused
  #   address_shared       the address left the People card or the desk
  #                        (props how: share | copy | qr | desk_share, kind:
  #                        custom | handle | token)
  #   access_changed       who can get in, from the People sheet (props from,
  #                        to, legacy_public – an old client still saying
  #                        "public"); Ask Mimi and Settings stay on
  #                        fact_change_applied
  #
  # PUBLIC PAGE (PUBLIC-PAGE-PLAN, Sep 18 2026) – mimi.example/<handle> and
  # the two website embeds:
  #   public_page_opened     the page was served (props bot, events,
  #                          memories, current – false for an old handle)
  #   embed_loaded           an embed was served (props kind: all | one,
  #                          site – the embedding site's host name only,
  #                          never the full address; state for kind one)
  #   public_event_tapped    somebody went from the page or an embed to the
  #                          event (props from: page | all | one)
  #   public_page_shared     the host copied or shared their page link (props
  #                          how: copy | share)
  #   embed_code_copied      the host copied an embed (props kind: all | one,
  #                          builder – the site builder they picked, or none)
  #   embed_code_sent        the host sent an embed to whoever runs their
  #                          website (props kind)
  #   public_page_set        an event went on or off the public page (props
  #                          on, door: settings | desk | ask)
  #   public_page_customized the host changed their page (props what: theme,
  #                          words, layout, pins – comma-joined; door:
  #                          settings | ask_mimi)
  #   public_page_switched   the host turned their page on or off (props on,
  #                          door: settings | ask_mimi) – Sep 27 2026, the page
  #                          is off until switched on
  #
  # EDIT (Sep 17 2026) – a sender corrects what they sent; nothing is resent:
  #   chat_message_edited   by (host | member)
  #   dm_edited
  #   sent_message_edited   in_app_copies (rows that changed), scope
  #
  # WHO SEES WHO DID IT (Sep 17 2026, Autogenesis.GuestNames):
  #   question_asked    identity (anonymous | hosts | everyone), named
  #   sticker_left      identity (hosts | everyone)
  #   guest_names_set   a host changed a block's identity (component, from,
  #                     to, collection – the people list the block shows, ""
  #                     for a Q&A box or sticker wall); from/to are the
  #                     levels in force, the block's default when absent
  #
  # MEDIA (Sep 16 2026) – videos in the drop, hearts everywhere, saving:
  #   memory_media_added      kind (image | video); counts what lands in the drop
  #   memory_video_refused    reason (sign_in | rate_limited | not_ours |
  #                           stream) – why a clip did not get in
  #   media_liked             surface (drop | memory_or_album), liked
  #   memory_cover_set        surface (drop | memory_or_album), cleared
  #   media_download_requested  surface (event | account), kind (upload |
  #                           video | external | refused), result (ok |
  #                           pending | error) – "pending" is how often Save
  #                           beat Stream's MP4
  #   media_zip_requested     surface (event | account)
  #   media_zip_served        entries, written, skipped, halted (bool) – the
  #                           server's side of a browser's Save all
  #   media_saved             client: to (library | download | share |
  #                           failed), kind, all (bool), count, waiting
  #
  # CHECK-IN (Sep 17 2026) – the host's door record; `by` is owner | cohost:
  #   check_in_set        on, door (settings_form | ask_mimi | …) – who turns it on
  #   check_in_visibility_set  public, door – a host showing guests who is here
  #   check_in_recorded   method (scan | code | list | walk_in), result (new |
  #                       already), party, rsvp (going | maybe | no | none)
  #   check_in_refused    reason (unreadable | other_event | not_found), method
  #   check_in_undone     method of the check-in taken back
  #   check_in_code_viewed  client: a guest opened their code (checked_in bool)
  #
  # CALLS (CALLS-PLAN, Sep 26 2026) – the personal join link and Zoom:
  #   join_page_opened    the /j/ page was fetched (scanners included – the
  #                       gap to join_tapped is how much of it is robots)
  #   join_tapped         service (zoom | meet | … | other), result (recorded |
  #                       already | early), rsvp (going | maybe | no | none)
  #   join_refused        reason (not_found | banned | turned_away | no_link | unreadable)
  #   zoom_connected / zoom_disconnected   door (settings)
  #   call_created        provider, door (settings | ask_mimi | desk | mimi), recurring
  #   call_sync_failed    provider, op (update | delete | recreate | register)
  #   zoom_participants_matched  registrant, email, none (counts) – whether
  #                       registration is worth pushing
  #   recording_received / recording_copied (seconds) / recording_removed
  #
  # EGRESS REDACTION (Sep 16 2026) – what the per-viewer cut took, once per
  # join (never per push), one row per kind and only when something was taken:
  #   date_poll_names_hidden    rows (votes whose voter was cut), level (the
  #                             guest-list gate in force), identity (the
  #                             poll's own level: guest_list | hosts)
  #   list_names_hidden         rows (other people's rows on the page's people
  #                             lists whose names were cut, once per list),
  #                             lists, identity (the levels that cut them),
  #                             level (the guest-list gate in force)
  #   pii_fields_redacted       fields ({key, field} pairs the default contact
  #                             redaction stripped), keys, role
  #   questions_alias_filtered  rows (questions dropped from a query target,
  #                             data_source or derived key other than the box's
  #                             own collection)
  #
  # UPLOADS (Sep 17 2026) – the file layer's refusals and lifecycle:
  #   upload_refused          reason (too_large | bad_type | rate_limited |
  #                           quota | outdated_client | not_uploaded |
  #                           removed | not_yours), kind, door (prompt |
  #                           memory | audio | memory_add) – why a file did not
  #                           get in; not_yours = another account's upload
  #                           handed to memory_add
  #   upload_delete_scheduled reason (memory_removed | event_deleted), count,
  #                           blocks_serving
  #   upload_file_deleted     reason – the reclaimer deleted an object + thumb
  #   upload_removed_served   thumb (bool) – /files answered 404 for a key that
  #                           was taken down (a stale link or cached page)
  #   image_metadata_stripped door (stored | served | zip), format (jpeg | png |
  #                           webp), gps (bool – a location was among it),
  #                           bytes (removed) – UX-AUDIT-4 L2: a photo's
  #                           metadata came out (Workers.ImageScrub). "stored"
  #                           rewrote the original; "served"/"zip" stripped it
  #                           on the way out, so those fall to zero as old
  #                           photos are cleaned
  #
  # PEOPLE SEARCH + LEAVING (Sep 17 2026, Social / Accounts.Removal):
  #   people_search_refused     reason (rate_limited), door (search |
  #                             friend_request) – the enumeration brake firing
  #   people_search_email       matched (bool) – a whole-address lookup, the
  #                             only way an email finds anybody now
  #   account_deletion_previewed  hosting, to_cohost, to_member, memories,
  #                             deleted, media_elsewhere – the warning shown
  #   account_deleted           events_transferred / _to_cohost /
  #                             _kept_as_memories / _deleted, rows_removed,
  #                             media_removed, rsvps_removed, likes_removed,
  #                             check_ins_removed, videos_queued, cleanup
  #                             (queued | not_queued)
  #   account_cleanup_finished  result (ok | retry | gave_up), attempt,
  #                             uploads_ok, videos_deleted, videos_left,
  #                             kept_for_events, kept_keys – page pictures of
  #                             handed-on / co-hosted events that were kept
  #   notification_suppressed   reason (steward), door (deliver | reach_out),
  #                             topic – a delivery addressed to the steward
  #                             account that holds kept memories, dropped
  #
  # TOOK PART IS NOT A MEMBERSHIP (Sep 17 2026) – how people get on the list
  # and what the member-only doors refuse:
  #   member_joined          a place on the list was written: source (invite |
  #                          approved | claim | owner_copy | link), subject
  #                          (account | guest), visibility
  #   link_review_offered    the "came by the link – keep them?" sheet about to
  #                          show after going invite-only: count, visibility,
  #                          door (people_sheet | settings | ask_mimi |
  #                          edit_box | desk_row)
  #   link_review_resolved   decision (keep | remove | review), offered, kept,
  #                          removed, by (owner | cohost), door (as above)
  #   access_closed          an open page the event no longer admits was shut
  #                          on the switch: subject, tier, via_link
  #   invite_list_redacted   list_invites answered below the hosts' rung: level
  #                          (names | counts), viewer (member | link | guest |
  #                          visitor), invites
  #   privileged_refused     a member-only call said no: call (pay | contact |
  #                          person_card | rename | icon | resolve_link), reason
  #                          (not_in_settle_up | link_only | list_hidden |
  #                          not_on_event | rate_limited | not_known | not_host),
  #                          door (event | account) on person_card – the event
  #                          door refuses link_only / list_hidden / not_on_event
  #
  # The broken-promises pass (PRODUCT-FLOW "What we found"):
  #   chase_capped           an automatic chase had people still unanswered and
  #                          nobody it may send to: moment (week_out |
  #                          before_deadline | day_before | quiet), waiting,
  #                          at_cap
  #   checkout_settled       an order was recorded: price_source (stock |
  #                          price_list | inferred), lines, repriced (lines the
  #                          device priced differently from the page)
  #   checkout_refused       a checkout stopped: reason (unpriced), price_source
  #                          (… | none), lines
  #   addition_escalated     an accepted suggestion was too big for the quick add
  #                          and went on: card, why, draft, to (change – the
  #                          small-change rungs first, then the full builder)
  #
  # Ideas on the desk (Sep 17 2026 – the suggestion rail moved off the page):
  #   idea_accepted          accept_addition: card, door (idea | gap)
  #   idea_declined          "Not for this event" on an idea: card
  #   addition_landed        an accepted addition is live: card, lane (quick |
  #                          full), marked (the page could point at the block)
  #   addition_undone        Undo on the landing notice: card, lane, within_s
  #   mimi_handle_all        "Let Mimi handle it all" turned every job on:
  #                          door (create | desk), by (owner | cohost)
  #
  # The co-host pass (PRODUCT-FLOW "Co-host gaps"). Each carries by (owner |
  # cohost), which is the question the pass raises:
  #   event_cancelled        called off: lifecycle, reason (none | given), by.
  #                          Tracked since ANNOUNCE-PLAN and never registered,
  #                          so every row was dropped until now
  #   event_restored         put back on: by
  #   mimi_jobs_set          a host changed what Mimi may do: door (manager |
  #                          care | auto_chase), keys, by
  #   join_request_answered  resolution (approved | declined), by, door (desk –
  #                          absent from the home Alert)
  #
  # Who is Mimi (Sep 17 2026) – the introduction a guest gets the first time
  # Mimi speaks to them, and the sheet that explains her:
  #   mimi_intro_delivered   server: a Mimi send carried the introduction:
  #                          channel (app | email | chat), count (recipients;
  #                          1 for chat, which is one post for the room)
  #   mimi_explainer_opened  client (guest-reportable): "Who's Mimi?" opened:
  #                          door (chat), host (bool). The alerts and just_you
  #                          doors were removed Sep 17 2026 (owner: one place,
  #                          where Mimi already is); older rows carry them
  #
  # The person card (Sep 17 2026) – who somebody is to you, and what you can
  # do from there:
  #   person_card_opened           server: a door handed out a card: door
  #                                (event | account), relationship (self |
  #                                community | requested | awaiting_you | none
  #                                | blocked | unavailable), can_message,
  #                                mutual (events together), socials, hosting
  #   person_card_request_sent     client: Add to community landed from the
  #                                card: door, mutual
  #   person_card_request_accepted client: Accept request landed from the card:
  #                                door, mutual
  #   person_card_message_tapped   client: Message opened a DM thread: door
  #   person_card_event_tapped     client: a tile in "events together": door,
  #                                position, has_cover
  #
  # TWO DOORS (Sep 17 2026) – Ask Mimi's cards for the host controls that are
  # not facts (Autogenesis.HostCard), FactChange.track's shape under their own
  # names: props kind (details | call_off | back_on | cohost | artwork |
  # custom_address | again), keys, door (ask_mimi), step (offer | apply), code
  # on a refusal (same | invalid | forbidden | rate_limited | …):
  #   host_card_offered / host_card_applied / host_card_refused
  # (kind `look` is the saved-look card, `[[look: <name>]]`, owner only.)
  #
  # SAVED LOOKS (Sep 17 2026) – a host's named looks, applied across their
  # events (Autogenesis.SavedLooks):
  #   look_saved            user channel save_look: door (when the client sends
  #                         one), theme_keys (tokens the host's theme carried
  #                         after sanitizing, before completion)
  #   look_applied          build channel apply_look wrote: door (make_it_yours
  #                         | edit_mode | ask_mimi), staged (true = into an open
  #                         edit session, false = live)
  #   look_renamed / look_deleted
  #   look_default_set      "Use on new events" changed: on (bool)
  #   look_default_applied  a new event started wearing the default: door
  #                         (prompt | template | past_event)
  #
  # SCREENING (Sep 18 2026) – Mimi checks what guests add (Autogenesis.Screening).
  # Never the content, never the description – only what was checked and how
  # it came out:
  #   screen_checked   subject (photo | message | report), verdict (ok | flag
  #                    | error), category, mode (tell | handle)
  #   screen_decided   subject, decision (show | hide | keep | remove |
  #                    release), by (mimi | host)
  #   screen_set       on (bool) – the job switched on or off
  #   screen_blurred   BLUR (Sep 27 2026): a flag the model said a blur fixes –
  #                    subject, result (ready | no_boxes | still_flagged |
  #                    failed), boxes, category, mode
  #   screen_blur_set  a host turned blur on or off – on, works_here (libvips
  #                    on this server)
  #   screen_rules_set has_rules (bool), chars – the host wrote, changed or
  #                    cleared their own rules (never the words)
  #
  # PUBLIC-MEMORIES-PLAN (Sep 18 2026) – memories on profiles:
  #   memory_visibility_changed  the host's public/private memory, effective
  #                              value moved (props from, to, explicit – the
  #                              host set it rather than it following
  #                              who the event is shown to, door)
  #   profile_memory_set         a person's own switch on one memory (props
  #                              what: shown, on, hosting, door: gallery |
  #                              profile – the memories gallery's hold sheet
  #                              or the ✕ on their own card, Sep 27 2026)
  #   public_memory_opened       somebody who was not there opened a public
  #                              memory (props door: profile | alert | address)
  #   friend_memory_notified     "new memory from Sam" went out (props people
  #                              told, friends grouped into the line)
  #   friend_photos_notified     "Sam added 4 photos" went out (props people,
  #                              added)
  #   memory_door_closed         somebody who was not there reached a past
  #                              event's address (props public – whether the
  #                              memory was offered instead, viewer)
  #   memory_door_took_part      an account that never answered came back
  #                              into a past event because something of
  #                              theirs is on it (a vote, a bid)
  #   person_card_memory_tapped  client: a tile in a card's "Memories" (door,
  #                              position, mine – the viewer was there)
  #   custom_address_released    an event became a memory and its custom
  #                              address went back to everybody (props why:
  #                              ended | cancelled), or came back (restored)
  # PERSON-MUTE (Sep 18 2026):
  #   person_muted               somebody muted or unmuted a person (props on)
  # FRONT-DOOR (Sep 18 2026) – the logged-out landing and the notification ask.
  # Landing taps are queued on the device and only arrive if the visitor signs
  # in, so they measure which door converted, not raw traffic:
  #   landing_cta_tapped         props cta (create | get_started | sign_in),
  #                              layout (wide | narrow)
  #   push_prompt_shown          our own "Turn on notifications" screen opened
  #                              (once per device, after sign-in)
  #   push_prompt_answered       props choice (allow | not_now | dismissed),
  #                              result (allowed | blocked | ask | unavailable –
  #                              where the system prompt left the device; allow
  #                              only)
  # RENDER TELEMETRY (Sep 18 2026) – a real event failed to draw on a device.
  # Nothing renders the pages the model writes before a person opens them, so
  # this is the only way to learn it happened. Also a GUEST event: guests are
  # most of the people who open a page. Never content:
  #   render_failed              props component (the node type), kind (crash –
  #                              the section shows "hit a snag" | unknown_type –
  #                              nothing draws it), error (the thrown TYPE, never
  #                              its message), path (node indices), viewer
  #                              (owner | member | guest). Once per problem per
  #                              page view, not per rebuild.
  # UX-AUDIT-2 (Sep 18 2026) – the follow-through: taps, answers, reach.
  #   push_opened                client: a tapped notification was routed
  #                              (props kind)
  #   invite_answered            an account answered an invitation in one tap
  #                              (props answer, rsvp: saved | refused)
  #   invites_resent             the host's Resend for unopened invitations
  #                              (props email, app – how many of each)
  #   invite_stopped             an invitation was NOT sent because that person
  #                              had stopped hearing from this host: door. The
  #                              host is told nothing (SEND-PLAN §1) – the send
  #                              answers as though it went – so this row is the
  #                              only place the outcome is recorded, and it is
  #                              ours. Read it against invite_sent to know what
  #                              the stop list is actually costing a host.
  #   invite_by_mail             contacts made ready for the host to MAIL
  #                              themselves, from their own client (SEND-PLAN
  #                              §4): asked, ready. Nothing is sent by the
  #                              platform, so there is no `invite_sent` beside
  #                              it and no delivery row for any of them.
  #   invite_by_text             phone-only contacts made ready to text (props
  #                              asked, ready)
  #   push_held                  a push waited out quiet hours instead of being
  #                              dropped (props category)
  #   host_message_in            a guest wrote to the hosts privately (props
  #                              source: ask | rsvp_note | email_reply)
  #   host_message_out           a host answered one privately
  #   signin_returned_to_create  client: "Make your own" signed in and landed on
  #                              create
  #   guest_keep_memory_tapped   client: "Keep this memory" on a past event's
  #                              guest bar
  #   guest_brand_tapped         client: "Made with Mimi" on the guest bar (walk
  #                              Sep 23: the brand link, in a new tab on the web)
  #   guest_bar_rsvp_tapped      client: the guest bar's RSVP, shown until the
  #                              guest answers (owner, Oct 1 2026)
  # And four that were already sent and never registered, so every one was
  # dropped: email_reply_received, guest_confirmation_sent,
  # invite_import_batch, signin_returned_to_event.
  # UX-AUDIT-3 H1 (Sep 19 2026), a forwarded invitation:
  #   invite_held                a link opened an invitation another device holds
  #   invite_reclaim_requested   "I'm Ana" – a fresh code went to the invitee
  #   invite_released            "Not Ana?" – a device handed an invitation back
  # MULTIDAY-PLAN §8 (Sep 19 2026):
  #   rsvp_days_picked   a going guest answered "Which days?": picked (days
  #                      chosen), of (days the event runs), all (bool), by_host
  #   date_poll_locked   a DatePoll lock-in wrote the lifecycle: kind (day |
  #                      range), days (span length; 1 for a single day)
  #   multiday_daily_line_sent  the morning "Day 2 of …" line went out: day,
  #                      days, not_that_day (guests skipped by "Which days?")
  #   notice_calendar_attached  a change / call-off / back-on email carried the
  #                      updated .ics: kind (change | cancel | back_on)
  # fact_change_applied also carries last_day (set | changed | cleared) and
  # days (span length) when a dated event's last day moved, and the create
  # doors (generation_started, build_cloned, past_event_created) carry days.
  # UX-AUDIT-4 M1 (Sep 19 2026) – the countdown by where each person stands:
  #   countdown_sent             one countdown line went to one audience:
  #                              milestone (d7 | d1 | d0 | daily | wrap),
  #                              audience (going | unsure | waitlist | pending |
  #                              everyone – an event that never asks), people
  #                              (named recipients; absent for the unsure and
  #                              everyone sends, which are "all but")
  #   waitlist_closed_sent       "no spot opened" reached the people still in
  #                              line: people, kind (dated | series_end | round)
  # UX-AUDIT-4 M3 (Sep 19 2026) – answering from the invitation or chase email.
  # Both are client events a GUEST may report (in @guest_events below):
  #   email_answer_opened        the event opened with an answer picked from an
  #                              email button: answer (going | maybe | no).
  #                              Once per page load; a scanner that follows the
  #                              link runs no app, so it never counts here
  #   email_answer_confirmed     that guest tapped to send an answer: offered
  #                              (the button they came by), answer (what they
  #                              sent), changed (bool – they picked another)
  # UX-AUDIT-4 M2 (Sep 19 2026) – an address that bounced, on a guest record:
  #   guest_email_bounced        one guest record newly marked by the bounce
  #                              webhook: stage (invited – never opened it |
  #                              joined – their own RSVP address | named – a
  #                              contact the host added)
  #   bounce_fixed               a corrected address saved: by (host | guest),
  #                              stage (as above), sent (what went to the new
  #                              address: invite | confirmation | none)
  #   bounce_notice_shown        a guest's own event carried "We couldn't reach
  #                              you" on open (once per join)
  # UX-AUDIT-4 M4 (Sep 19 2026) – somebody put on the list by name:
  #   guest_added_by_name        door (people | ask_mimi), answer (going |
  #                              maybe | no), party (heads), contact (none |
  #                              email | phone)
  #   guest_contact_added        a contact for somebody already on the list by
  #                              name: kind (email | phone), sent (invite |
  #                              text | none)
  # UX-AUDIT-4 M6 (Sep 19 2026) – pictures a screen reader can read:
  #   picture_described          a host wrote or cleared an Image's description
  #                              from the edit sheet ("Describe this picture"):
  #                              component (the node type), cleared (bool)
  # UX-AUDIT-4 M6 (Sep 19 2026): media_described – a picture moderation did
  # not check was described for screen readers (described bool, input_tokens,
  # output_tokens). A checked one is described inside its screen_checked call.
  # UX-AUDIT-5 M4 (Sep 19 2026) – a host writing first to one guest:
  #   host_thread_started        a host opened a private thread: entry (people |
  #                              person_card | desk | thread | mimi), how (app |
  #                              email | page), by (owner | cohost)
  #   host_thread_refused        a host's first word was refused: reason (not_host
  #                              | host | removed | not_on_list | pending | muted |
  #                              opted_out | bounced | no_contact | rate_limited),
  #                              entry, fresh (bool)
  #   host_thread_answered       the guest answered a thread a host started: via
  #                              (ask | email_reply | rsvp_note)
  # UX-AUDIT-5 M1 / L1 (Sep 19 2026) – backing out frees the bring list:
  #   claims_freed               claim rows naming somebody were freed: trigger
  #                              (no | left | removed), count, shape (quota |
  #                              holder), storage (state | collection)
  #   guest_left_event           a link guest took themselves off an event:
  #                              answered (bool – they had an answer), had_email
  #                              (bool), freed (claims freed), standing (bool –
  #                              they had an "every week")
  # UX-AUDIT-5 M5 (Sep 19 2026) – handing the event to a co-host
  # (Autogenesis.HostOffers):
  #   host_offer_offered         the owner offered it: then (cohost | leave),
  #                              door (settings | ask_mimi)
  #   host_offer_withdrawn       the owner took it back: then, door, days_open
  #   host_offer_accepted        the co-host said yes and it moved: then, door,
  #                              days_open
  #   host_offer_declined        the co-host said no: then, door, days_open
  #   host_offer_expired         it lapsed unanswered: why (expired |
  #                              not_cohost | owner_changed), then, door
  #   host_offer_refused         an offer was refused: code (forbidden |
  #                              invalid | not_cohost | pending), door, step
  # UX-AUDIT-5 H2 / L3 / L4 / M6 (Sep 19 2026) – what happens after an answer:
  #   rsvp_step_redirect         a one-tap Going from outside the event was sent
  #                              to the event's Going step: door (rail | invite)
  #   rsvp_step_finished         (client) the card opened on that Going was sent
  #                              or put away: outcome (sent | put_away), answer
  #   rsvp_party_growth_asked    somebody already let in asked for more seats:
  #                              extra
  #   rsvp_party_growth_decided  a host answered it: decision (approve |
  #                              decline), extra
  #   rsvp_turned_down           a host turned a request down: told (bool)
  #   standing_overflow          a round opened with more regulars than seats:
  #                              people (to the waitlist), platform_waitlist
  # UX-AUDIT-5 M2 (Sep 19 2026) – a moved day asks again (Autogenesis.DayMove):
  #   day_moved                  the DAY moved away from what guests were told:
  #                              unconfirmed (going/maybe answers now "said
  #                              before the move"), multi_day, lifecycle
  #   day_move_told              the change notice that asks "Still coming on
  #                              …?" went out: unconfirmed, auto (bool)
  #   day_move_reconfirmed       somebody whose yes predated the move answered:
  #                              answer, was, by_host, door (page | home |
  #                              invite | host). The Nudge itself is blast_sent
  #                              with audience "unconfirmed".
  # UX-AUDIT-7 (Sep 19 2026):
  #   standing_dormant           a round opened and the platform STOPPED
  #                              writing some regulars' Going, because nobody
  #                              had seen them for a run of rounds: people (now
  #                              dormant), regulars (how many there are). The
  #                              number that says whether the 4-round / 3-week
  #                              floor is right, which only live data can.
  #   guest_rejoin_requested     somebody asked for their way back in rather
  #                              than becoming a second guest on the same
  #                              event: door (email). Against `guest_joined` on
  #                              the same build it answers how often a returning
  #                              link guest arrives with no token at all — the
  #                              one number UX-AUDIT-7 M2 could not state.
  # ASSISTANT-BLUEPRINT (Sep 21 2026) – THE TRUST LOOP. Do hosts hand things
  # to Mimi, and do they keep them handed over?
  #   desk_opened              the desk drew for a host: tab (needs|coming|done)
  #   desk_tab_opened          a host switched tab: tab
  #   concern_acted            a host acted on a Needs-you row: family, door
  #                            (desk|decision|email|ask), edited (bool)
  #   concern_dismissed        a host put one down ("Not now"): family
  #   job_position_set         one job moved: job, from, to, door (jobs|all|ask)
  #   mimi_intent_held         Mimi planned a send: job, hold_min
  #   mimi_intent_sent         it went: job, auto (true), recipients
  #   mimi_intent_stopped      a host stopped one: job, door (desk | preview)
  #   mimi_intent_edited       a host changed the words: job, always (bool)
  #   mimi_intent_sent_now     a host sent it early: job
  #   mimi_intent_moved        a host changed WHEN one goes: job
  #   mimi_intent_skipped      it was no longer needed at send time: job, reason
  #   scheduled_message_edited   a host changed their own scheduled message: what (words | time)
  #   scheduled_message_sent_now a host sent their own scheduled message early
  #   scheduled_message_deleted  a host took one back for good
  #   (scheduled_message_set carries channel (alerts | chat) and door (composer | chat))
  #   chat_schedule_opened     the chat's schedule picker opened (app)
  #   chat_scheduled_opened    a host opened one of the chat's scheduled messages (app)
  #   place_vote_suggested     a place put up for the vote: picked (from search), host
  #   place_vote_cast          a vote on a place: host
  #   place_vote_removed       a place taken off the list: by (host|guest), host
  #   place_vote_locked        the host settled the place from the vote
  #   mimi_fixed               a host corrected something Mimi sent: job
  #   ask_mimi_asked           a question to Ask Mimi: lookups, cards, ms
  #   ask_mimi_card_tapped     one of its cards: kind
  #   ask_mimi_do_all          "Do all" on a plan: cards
  #   decision_opened          a notification opened its one decision: kind,
  #                            frame ("column" when a wide event's desk turned
  #                            to the row instead of a popup, Sep 29 2026)
  #   automation_add_opened    the desk's Add on "Your alerts and automations"
  #                            primed the ask box (Sep 29 2026)
  #   decision_answered        answered from the popup or email: door, answer
  #   answer_saved             a saved answer added: source (seed|desk|chat|jobs)
  #   answer_used              Mimi answered with one: surface (chat|page|draft)
  #   host_defaults_saved      "Use on new events" for Mimi: parts
  #   host_defaults_applied    a new event started from them: parts
  #   host_brief_sent          the one morning message: events, needs, did
  # PLAY-IT-THROUGH-PLAN (Sep 21 2026) – "How your event runs". Is it the
  # check the owner wants – opened after edits, not just once?
  #   run_opened               the surface drew: door (intro|edit_bar|saved|
  #                            desk|tab), items, changed (how many were marked)
  #   run_played               play pressed: from (the phase it started in)
  #   run_completed            a play reached the end
  #   run_dot_tapped           one moment opened: lane, state
  #   run_edit_from            a control used from the detail card: action
  #                            (words|off|stop|resume)
  #   run_intro_dismissed      the first-time card put down without playing
  # ROUND-DAY-PLAN (Sep 22 2026) – one round off, days announced or voted.
  #   round_called_off         door (details|ask_mimi), when (ahead|after),
  #                            current (it was the round the event was on),
  #                            floating
  #   round_day_set            a floating round got its day: by (host|vote),
  #                            cadence, into_round (days since the round
  #                            opened), ahead (days before the day itself)
  #   round_lapsed             a floating round ended with no day set
  #   date_announced           a host-announced one-off got its date: door,
  #                            waited (days since it was created)
  #   day_by_set               who picks the day changed: to, lifecycle, door
  # BRAND AND SIZE (owner, Sep 22 2026) – a host's logo and colours
  # (Autogenesis.Brand), and sizes both doors can set:
  #   brand_logo_saved       client: a logo went into the brand – slot (light |
  #                          dark), door (profile | event), moved (a light mark
  #                          put in the light slot was saved as the dark one)
  #   brand_logo_removed     client: slot
  #   brand_colors_saved     client: source (logo | picked), door, count
  #   brand_new_events_set   client: "Start new events in these colours" – on
  #   brand_colors_applied   server: a new event started in the brand colours –
  #                          door (prompt | template | past_event)
  #   brand_colors_worn      client: "Your brand" tapped in the colour controls –
  #                          door (edit_mode | wait | public_page)
  #   picture_colors_opened  client: "From a picture…" – door
  #   picture_colors_applied client: its colours went on – door, count
  #   logo_prompt_tapped     client: an empty logo block's "Add your logo"
  #   photo_colour_offered / photo_colour_applied  client: the cover photo's
  #                          colour offered / used (ok). Sent since EVENT-PAGE-
  #                          PLAN §2 and dropped until now – never allowlisted.
  #   block_size_set         client: a size or look control in a block's style
  #                          sheet – type, prop, value
  #   cover_height_set       server: the event's photo height – height (auto |
  #                          short |
  #                          medium | tall), door
  # AI-DOOR-PLAN (Sep 22 2026) – the AI door learns phases; adds wait for
  # the host once guests have the event.
  #   ai_add_placed          server: an AI edit from a page tab added blocks –
  #                          page (where they landed: before | after), tab,
  #                          count, rung (COMPONENT-CONTRACT-PLAN §9)
  #   event_first_outside_open  server: somebody outside the hosting team
  #                          opened the event for the first time – door
  #                          (account | link), hours_since_created. From here
  #                          on, what Mimi writes waits in the host's draft.
  #   edit_exit_with_adds    server: the host left edit mode with adds still
  #                          building – choice (save_now | discard), count
  #   draft_reviewed         client: the desk's "aren't live yet" row tapped –
  #                          waiting (how many accepted ideas it names)
  #   adds_fanned_out        server: one edit-box sentence ran as several small
  #                          adds – count (started), asked, tab
  # READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026):
  #   block_added            server: a host added a block from the palette –
  #                          part (the block, e.g. hero), design (the look they
  #                          picked, e.g. hero.photo; equal to part for the
  #                          default look and for a block with only one),
  #                          page (before | after | inner – the screen it went on)
  # PARTS AND PAGES (COMPONENT-CONTRACT-PLAN §8, Sep 24 2026), the host's door:
  #   part_preset_set        server: a platform part's look set – part, preset
  #                          ("" = back to the default), door
  #   part_slot_filled / part_slot_emptied  server: a block added to or taken
  #                          out of a part's slot – slot, block
  #                          (§5 later waves: the same three names from Mimi's
  #                          edits too, with part and door "mimi" – PartLooks)
  #   block_pages_set        RETIRED Sep 24 2026 with the "Shows on" chips – each
  #                          page is its own screen now. Kept so old rows read.
  #   after_page_set         RETIRED Sep 25 2026 with the Memories switch (every
  #                          event shows Memories once over). Kept so old rows read.
  # AUTOMATIONS (UX-AUDIT-12 M4, Sep 26 2026) – the pass shipped with none:
  #   automation_read        server: Mimi read a host's "when…" sentence back –
  #                          shape, acts, tells_everyone, page_edit, door (new |
  #                          change), role (owner | cohost)
  #   automation_refused     server: she could not – reason (too_complex |
  #                          cant_change_page | unreadable | error), door, role
  #   automation_set_up      server: the host tapped it – shape, does
  #                          (tell_host+rsvp+change+page_edit+tell_everyone),
  #                          door, role
  #   automation_fired       server: a host's alert or automation ran – source
  #                          (alert | schedule | trigger), ok, acts. A page's
  #                          own baked-in schedules are not counted.
  #   automation_page_edit   server: the page change it carries – outcome
  #                          (applied | reconciled | stuck)
  #   running_set            server: one row of what runs by itself paused or
  #                          resumed – row (countdown | alert | automation | message |
  #                          job), enabled, role
  #   running_cancelled      server: a one-moment reminder called off – row, role
  #   automation_deleted     server: a host deleted one of their automations –
  #                          kind, role
  # MESSAGE TIMES (UX-AUDIT-12 M2, Sep 26 2026) – every one of Mimi's messages
  # can go on another day and at another time:
  #   message_time_moved     server: a countdown line or an ask moved – job (arc
  #                          | chase), moment, door (desk | preview | ask_mimi)
  #   message_time_reset     server: one put back on Mimi's own time – job, moment
  # HIDE FROM MY MEMORIES (owner, Sep 25 2026):
  #   memory_hidden_set      server: a person hid a past event from their own
  #                          memories gallery, or brought it back – hidden
  #   memory_removed         server: removed for good from Hidden memories
  #                          (Sep 27 2026) – hosting
  #   cover_focus_set        server: the point every crop of the cover photo keeps
  #                          was set (Sep 27 2026) – by: auto | host | auto_asked
  #   own_profile_opened     app: a person opened their own card from the You
  #                          sheet or Profile settings – door (sheet | settings)
  # THE CO-HOSTS CHAT (owner, Sep 25 2026):
  #   host_chat_opened       server: a host opened the hosts' room – team (size)
  #   host_chat_sent         server: a host posted in it – team (size)
  # MESSAGES-PLAN (owner, Sep 25 2026) – conversations in Messages, one composer:
  #   cohosts_empty_opened   app: a host opened Co-hosts with nobody to talk to
  #                          yet (the add-a-co-host empty state's reach)
  #   guest_lines_opened     app: a host opened Messages → Guests – waiting (n)
  #   guest_line_opened      app: a host opened one guest's private line from
  #                          it – waiting (the guest's newest words unanswered)
  #   guest_line_reply_tapped app: a guest tapped Reply on a one-way message in
  #                          Alerts (it opens their line to the hosts)
  #   blast_composed         (existing) now carries door: desk | mimi | row |
  #                          reminder | next_round | people
  # SEVERAL VOTES (COMPONENT-CONTRACT-PLAN §3b, Sep 24 2026):
  #   vote_added             server: a page gained a vote – door (host | mimi |
  #                          platform | create), votes (how many it carries
  #                          now: 2+ is a second vote on one event), settles
  #                          ("place" when the new vote decides the place)
  # WALK (Sep 22 2026): sixteen names the app and server were already sending
  # and this list had never been told, so every one was dropped in silence.
  # funnel_vocabulary_test now holds every tracked name in both trees here.
  #   create_signed_out_opened  client: the create sheet opened before sign-in
  #                          – door. create_signed_out_built: Build tapped
  #                          there – door, time_shape (CREATE-PLAN §16)
  #   picker_opened / picker_searched / picker_picked  client: the picture
  #                          picker – door; tab, how; tab, position
  #   look_menu_opened / look_save_opened  client: saved looks – door
  #   poster_saved / poster_shared  client: the shareables poster
  #   page_ready             client: the web visit's first real screen – ms,
  #                          event_head, repeat (EVENT-PAGE-PLAN §1b). A guest
  #                          event too: most visits it measures are signed out
  #   add_email_started / add_email_confirmed  server: a second address
  #   email_unsubscribed     server: a guest left an event's emails
  #   guest_list_exported    server: the host exported the guest list
  #   chat_mail_set / reply_route_set  server: the event's mail switches
  # CHAT, THE GUEST'S COLUMN AND THE SAVED DRAWINGS (owner, Sep 25 2026):
  #   chat_post_refused      server: a signed-out visitor tried to write in the
  #                          chat – reason (signed_out)
  #   chat_sign_in_tapped    client (guest-reportable): "Sign in to write" in
  #                          the chat – door (chat | send)
  #   chat_sign_in_returned  client: the chat opened signed in on a device where
  #                          "Sign in to write" was tapped for this event
  #   side_column_opened / side_column_folded  client (guest-reportable): a
  #                          guest opened or put away the chat-and-alerts column
  #                          beside a wide event – door (toolbar | fold |
  #                          chat | alerts), started (open | folded: how the
  #                          column began this visit)
  #   artwork_drawing_saved  server: a drawing the host asked for went into the
  #                          strip – drawn (how many are saved now)
  #   artwork_drawing_dismissed  server: the host removed a saved drawing –
  #                          drawn (left)
  #   artwork_drawing_repicked  server: the host put an earlier saved drawing
  #                          back on the event
  #   artwork_full_refused   server: Make new artwork with five saved
  # GUEST GATES (owner, Sep 25 2026) – what a link guest must give at a door:
  #   guest_gate_refused     server: a door asked for more – action (guestbook |
  #                          review | question | private_question | date_vote |
  #                          secret_draw),
  #                          need (account | name | email)
  #   guest_gate_passed      client (guest-reportable): the prompt it opened was
  #                          answered and the act went through – action, need
  # HOST-SET QUESTIONS (owner, Sep 30 2026):
  #   asks_numbered          server: a host tapped "Number everyone in order" –
  #                          count (how many people got a number)
  # MAKE IT YOURS IN THE DESK'S COLUMN (owner, Sep 26 2026):
  #   make_it_yours_opened   client: the panel opened on a new event – frame
  #                          (column | bar: the desk's column on a wide window,
  #                          the folded bar on a device), fresh (a new sentence)
  #   make_it_yours_folded   client: the bar opened into the panel or folded
  #                          back so the host can look at the event – to
  #                          (open | bar)
  #   make_it_yours_closed   client: how (looks_good | close), changed (a look,
  #                          artwork, a fix or an idea waiting to save),
  #                          answered (items the host settled in the panel),
  #                          left (fixes and missing details handed to the desk)
  #   make_it_yours_fix      client: a page fix answered in the panel – prop,
  #                          answer (staged | kept | undone | address)
  #   page_fix_staged        server: a host's tap on a page fix went into the
  #                          draft (the save rule) – prop, door (make_it_yours |
  #                          desk | decision), undo
  # SAVED PLACES AND THE WHERE EDITOR (owner, Sep 26 2026):
  #   place_saved            server: a host saved a place – door (settings |
  #                          event: "Save to my places" in the Where editor),
  #                          address (whether it has a street)
  #   place_updated / place_deleted  server: from Profile settings
  #   place_starts_events_set  server: "Start events with this address" – on
  #   event_place_set        server: how an event's place was set – how
  #                          (sentence: the sentence named a saved place | start:
  #                          the host's "start events" place | saved: picked in
  #                          the editor | suggested: the chip's one suggestion |
  #                          recent | search | typed)
  #   place_suggested        server: a sentence could mean two saved places, and
  #                          the likelier was offered instead of written
  # ONE PANEL – Make it yours, edit mode and Settings (ONE-PANEL-PLAN, Sep 26 2026):
  #   settings_staged        server: a settings save held for Save – op
  #                          (set_event_details | set_when | set_group_picks |
  #                          rsvp_closed | set_build_facts | fact_change), door
  #                          (panel | desk), waiting (how many are held)
  #   settings_published     server: Save ran the held settings – calls, held
  #                          (how many it could not write and kept)
  #   panel_opened           client: the panel opened – door (pencil | first_open
  #                          | desk | long_press | settings | home_gap), fresh,
  #                          frame
  #   panel_row_opened       client: a page opened from its first screen – row
  #                          (theme: Colours, fonts and artwork | decorate),
  #                          part (Decorate's tile: stickers | words | pictures).
  #                          Before Sep 29 2026: details | look | add | fixes |
  #                          settings, each a row
  #   panel_side             client: the first screen's switch turned – side
  #                          (details | design), door (switch)
  #   panel_page_picked      client: Plans ▾ in its title row – page (before |
  #                          after)
  #   panel_asked            client: a request from its Ask box – page (which page
  #                          the panel was on), side, with_picture
  #   panel_history          client: the history button – op (undo | redo | history)
  #   panel_closed           client: the panel closed – how (save | discard |
  #                          keep | nothing), changed, first (the first open)
  # THE ASK BOX'S ROUTES (AI-DOOR audit, owner Sep 29 2026):
  #   ask_answered           server: one ask from the Ask box finished – rung
  #                          (facts | side | look | words | targeted | structural
  #                          | scoped | block | fanned | full | rehaul | tile |
  #                          none), status
  #                          (done | declined | failed), patch_by (intake | lane:
  #                          who wrote a tweak's patch), pinned, facts, artwork,
  #                          desk (a part handed to the desk), rebased, cohost
  #   ask_rebased            server: the host edited the page while a small lane
  #                          worked, so it ran again on the page as it is – rung,
  #                          ok (false: it could not, and the host was told)
  #   rewrite_lock_refused   server: a hand edit refused while a whole-page
  #                          rewrite ran – op (the channel event)
  #   ask_pin_set            client: a block pointed at for the next ask – door
  #                          (block_button | long_press)
  #   ask_pin_cleared        client: the pin's chip closed by hand
  #   ask_queued             client: an ask sent while another was running – the
  #                          server runs one event's asks in order
  #                          (`BuildRunner.older_ask_waiting?/1`) – waiting (how
  #                          many of this device's asks were unanswered)
  #   ask_withdrawn          server: the × on a waiting ask – ok (false: it had
  #                          already started)
  #   ask_desk_handoff       client: "Ask on the desk" tapped on a reply
  #   ask_undo_tapped        client: the reply's Undo – ok (false: the page had
  #                          moved on)
  #   ask_undo_typed         server: "undo that" typed into the Ask box, run as
  #                          the history's Undo with no model – ok (false:
  #                          nothing to undo, or a rewrite held the page)
  #   ask_parts              server: several small changes in one ask, each in
  #                          its own lane – lanes, landed (each lane, ":asked"
  #                          for a "which one?"), escalated (the lane that sent
  #                          the whole ask to the rewrite), look (one rode after)
  #   ask_look_beside        server: a look asked beside a small change ("rename
  #                          the menu and make it autumnal") landed after the
  #                          change – ok (false: the look lane could not)
  #   build_note_written     server: a build or edit came back with the
  #                          builder's note to the host – lines, fresh (a new
  #                          event's, kept for its first open)
  #   build_note_seen        server: the host put a new event's note away
  # TEMPLATE ROUTE (owner, Sep 26 2026 – the form is gone):
  #   event_renamed          server: the event's name changed – door (facts: the
  #                          Name chip in Make it yours)
  #   template_extras_carried server: a template copy took its own ideas and
  #                          messages – slug, ideas (bool), lines (count)
  # SETTINGS (SETTINGS-PLAN, owner, Sep 27 2026):
  #   settings_live          server: a settings save written at once while the
  #                          panel was open (nothing on the event page) – keys
  #   chip_in_set            server: chip-in turned on or off, or its gate – on,
  #                          required, amount (bool: an amount is set), door
  #   chip_in_shown          client: a guest saw the Chip in button – required,
  #                          providers (how many handles)
  #   chip_in_tapped         client: a guest tapped through to pay – provider,
  #                          required
  #   chip_in_handle_set     client: the owner added or changed a handle from
  #                          Settings – provider
  # HOME NEEDS (owner, Sep 27 2026 – Waiting on you one row per thing):
  #   home_need_opened       client: a Waiting on you row tapped into – family
  #                          (null on a platform row), shown (rows showing)
  #   home_need_put_down     server: a Waiting on you row's ✕ – family
  #   home_need_picked_up    server: its Undo – the row came back
  #   home_coming_opened     client: a Coming up row tapped – kind
  #   home_gap_opened        client: an event card's gap tapped – gap (details |
  #                          share), device (bool)
  # PEOPLE PANEL (member_panels.dart) – tracked in the app since Sep 27 2026 and
  # dropped until listed here:
  #   guest_list_opened      client: the guest list opened – door
  #   invite_page_opened     client: the Invite page opened – door
  #   cohost_adder_opened    client: "Add a co-host" opened – door (cohosts_tab |
  #                          guest_list)
  #   cohost_added           client: a co-host added – via (guest | email), door
  #   profile_section_opened client: a profile settings section opened – section
  # THE RUNDOWN, THE PEOPLE PANEL AND DISCARD (Sep 28 2026 – sent by the app
  # from the day they shipped, dropped here until now):
  #   rundown_opened         client: the whole Rundown opened – door, tab
  #   rundown_tab_opened     client: a Rundown list chosen – tab, frame
  #                          (column | full)
  #   people_section_opened  client: a half of the People panel opened
  #   people_link_copied     client: the event's link copied from People
  #   people_invite_sent     client: an invite sent from People
  #   panel_discarded        client: Discard beside Save – ok, door
  # HOUSE-PALETTE-PLAN (Sep 28 2026 – neutral house colours, dark mode):
  #   house_palette_viewed   client: once per launch, the house look shown –
  #                          mode (light | dark)
  #   dark_mode_set          client: the account's dark mode switched – on,
  #                          door (profile)
  # MEDIA-AUDIT (Sep 28 2026 – the event's pictures):
  #   video_reclaim_run      server: the nightly video cleanup – checked,
  #                          reclaimed, kept
  #   picture_search_throttled server: a picture provider said stop, and the
  #                          tab stood down for everybody – provider
  #   cover_stock_kept       server: a picked stock photo copied into our own
  #                          storage – kept (bool: false = still on Pexels)
  #   share_art_stale_served server: a slow preview answered with the last good
  #                          one – surface (card | poster)
  #   share_art_joined       server: a request waited on a render already
  #                          running instead of starting its own – surface
  #   share_art_warmed       server: an event's preview and poster drawn ahead –
  #                          card, poster (hit | ok | error)
  #   flyer_fetched          server: a printable flyer drawn or served – paper
  #   flyer_saved / flyer_shared client: Shareables' flyer – paper, host (bool)
  #   effect_picked          client: the Look page's Effect – effect
  # (picker_picked gained `slot` – cover | background – and poster_shared
  # `host`, for a guest passing a public event on.)
  # THE WAY INTO AN EVENT (Sep 28 2026 – its loading screen, the backdrop):
  #   event_opening_shown    client: the screen shown while an event opens,
  #                          when it goes – ms (how long it was up), picture
  #                          (photo | drawing | none), tone (light | dark |
  #                          none), details (bool: the home's card was said)
  # COVER-PLAN (Sep 28 2026 – the cover and the page background):
  #   cover_tone_read        server: a host's app read the cover's light or
  #                          dark – tone
  #   background_set         client: Look → Background – what (source |
  #                          strength | blur), value, door
  #   banner_fill_set        client: the opening banner's "Behind the words" –
  #                          fill (page | own), door
  #   banner_look_set        client/server: the opening banner's cover layout –
  #                          layout (top | left | right | card | over | none | "" =
  #                          Auto), door
  #   cover_size_set         client/server: the opening banner's cover size –
  #                          size (small | medium | large | full | "" = Auto),
  #                          door
  # JOURNEYS 17–22, THE MOST BEAUTIFUL PAGE BY HAND (Oct 2 2026):
  #   block_parent_picked    client: the hover pill's "↖ Coloured section" –
  #                          door (hover), type (the parent's block type)
  #   artwork_words_styled   server: the words on the artwork's size, place or
  #                          tilt – size, place, tilt (what was set)
  #   sticker_picked         client: a sticker tapped on Decorate – group
  #                          (occasion | season | everyday)
  #   look_picked            client: a look tile tapped – look (an id, or
  #                          from_photo), for_event (made for this occasion
  #                          or month), has_cover
  #   make_it_yours_resized  client: the device panel's handle – to (own |
  #                          half | most), side, how (tap | drag)
  #   panel_ask_opened       client: the folded Ask line opened from the foot's
  #                          star – door (foot)
  #   round_numbers_kept     server: a round closed with the host's typed
  #                          numbers kept on it – count
  # (picker_opened's door and picker_picked's slot gained block and
  # decorate_photo: the picture door for every picture on the page.)
  #   block_page_sent        server: a block moved or copied to the event's
  #                          other page – block, page (before | after), copy
  #                          (bool), door (host | mimi). Owner, Sep 30 2026.
  #   section_title_size_set client/server: how big a section's title is
  #                          drawn – size (sm | md | lg | xl | "" = the
  #                          default), door (edit_mode | mimi). Owner, Sep 30
  #                          2026.
  # DECORATE-PLAN (Sep 29 2026 – decorations pinned to the page's blocks):
  #   decoration_added       server: kind, door (host | mimi)
  #   decoration_changed     server: kind, what (moved | size | turn | words |
  #                          style | frame | repinned), door
  #   decoration_removed     server: kind, door
  #   cover_zoom_set         server: the host zoomed the cover in Frame – zoom
  #   cover_tint_set         client: Look → Artwork's tint – strength (0 = off)
  #   cover_motion_set       client: Look → Artwork's moving cover – on
  # TEAMS-PLAN §1 (Sep 29 2026 – "anyone at lincoln.edu"):
  #   door_domain_set        server: a host put the event on the domain door –
  #                          from (the rung before), edu (bool)
  #   door_code_sent         server/client: a code went to an address at the
  #                          domain – subject (guest | account), own (client:
  #                          the account's own sign-in address)
  #   door_code_verified     server: a guest's code came back right – subject
  #   door_code_failed       server: step (send | verify), reason
  #   door_account_confirmed client: a signed-in person confirmed an address
  #                          at the domain from the door – own
  #   door_admitted          client (guest): the door let a guest in – subject
  #   door_other_way         client: Ask to join / Sign in instead from the
  #                          door – which (guest | account)
  # TEAMS-PLAN §2 (Sep 29 2026 – a host that is a group):
  #   team_created           server: team_id
  #   team_renamed           server: team_id
  #   team_handle_set        server: team_id
  #   team_brand_saved       server: the team's logo or colours – team_id
  #   organizer_invited      server: team_id, has_account (bool)
  #   organizer_joined       server: team_id
  #   organizer_declined     server: team_id
  #   organizer_removed      server: team_id, was (active | invited)
  #   organizer_left         server: team_id
  #   team_handed_over       server: team_id
  #   team_deleted           server: team_id, events (how many went back)
  #   event_hosted_as        server/client: an event onto a team or back –
  #                          team_id, door (create | move | settings), to
  #                          (team | person)
  #   team_section_opened    client: a team's page opened – state, role (or
  #                          door made)
  #   team_page_opened       client: one of a team's pages – page
  # WALK-LOG Journeys 30–32 (Oct 2 2026):
  #   chip_in_hold_refused_full  server: a Going sent to the waitlist because
  #                              the last spots wait on others' chip-ins – held
  #   date_lock_voters_told      server: a date lock-in emailed its voters –
  #                              voters (how many were sent "picked")
  #   template_search_by_word    client: the gallery found occasions only word
  #                              by word – words, results
  # NOTE THE SIGIL: this is `~w()`, so a comment INSIDE it is not a comment —
  # every word of it would become an allowed event name. Annotate above.
  # WALK, Journeys 33–34 (Oct 3 2026):
  #   event_join_retry     an event opened from home or Memories could not be
  #                        reached and tried again (the button or the quiet
  #                        retry): attempt
  #   occasion_previewed   a home "Later" occasion row opened its template's
  #                        preview (it used to make the event on the tap): slug
  #   guest_join_retry     the link guest's twin of event_join_retry – tracked
  #                        through the guest screen's own helper, so the
  #                        vocabulary test could not see it, and it was dropped
  # WALK-LOG Journeys 37–40 (Oct 6 2026):
  #   rsvp_held_for_line    server: a Going refused because the spot that
  #                         opened is the waitlist's first
  #   question_answer_sent  server: a guest told their question was answered
  #   rows_staged           server: Edit list in Make it yours, waiting for
  #                         Save – op, type
  # WALKS-37-40-PLAN (Oct 7 2026):
  #   claims_resized        server: a party changed size and its seats
  #                         followed – party, storage
  #   order_confirmed       server: a buyer was told what they ordered –
  #                         lines
  #   surprise_set          server: a host set or took off who the event is
  #                         a surprise for – action, email
  #   surprise_refused      server: the surprise kept its person out – door
  #                         (join | named | invite)
  #   buyer_named           client: a buyer's order named them from the
  #                         order form instead of a join sheet – email
  # The manual-lifecycle walk (Oct 9 2026):
  #   event_zone_set        server/client: an event's own clock was set –
  #                         door (create | detected | list | typed | cleared)
  #   walk_in_over_capacity client: a walk-in checked in past the spots –
  #                         over (heads past the room)
  #   rsvp_unsent           client: a Going step's answer never landed and
  #                         the step kept it
  #   guestbook_draft_replayed  client: words written before signing in were
  #                         signed after it – ok
  #   fact_edit_retried     client: a Make it yours fact that failed to stage
  #                         was sent again from its message – key
  #   (guestbook_draft_replayed gained kind: guestbook | review, Oct 10)
  # The follow-up walks (Oct 10 2026):
  #   device_carried        server: a guest's claim on a new device carried
  #                         the old device's orders and records – moved
  #   (checkout_refused gained reason "sold_out": an 86'd dish left the cart)
  # The second follow-up walks (Oct 10 2026, F27 and F29):
  #   order_void_repeat     server: a cancel confirmed on an order already
  #                         cancelled (two open dialogs) – refused, no restock
  #   desk_orders_opened    client: "N orders not marked paid · See orders"
  #                         landed on the order list
  #   check_in_carried      server: an arrival followed its person to a new
  #                         key (an account, a device, an absorb) – rows =
  #                         arrivals moved or merged (F57, Journey 58)
  #   past_rounds_opened    server: a series' Past meetings opened (first
  #                         page) – after = the event is over (F60)
  #   item_rsvp_refused     server: a Going/Maybe on one session refused –
  #                         why = cancelled | off | past | gone (F77)
  @events ~w(
    people_search_refused people_search_email account_deletion_previewed
    account_deleted account_cleanup_finished notification_suppressed
    app_open auth_started magic_link_requested magic_link_rate_limited
    email_sent email_delivered email_deferred email_bounced email_complained
    magic_link_opened link_scanner_hit
    verification_succeeded verification_failed code_entered
    native_handoff_started native_handoff_completed
    session_started session_refreshed session_ended session_revoked
    onboarding_started onboarding_completed
    screen_viewed
    create_app_started build_prompt_submitted build_facts_set
    generation_started generation_succeeded generation_failed
    build_opened build_published build_deleted
    invite_opened invite_accepted
    share_sheet_opened share_sheet_failed
    link_hit guest_link_opened guest_joined guest_first_paint
    guest_name_prompted guest_name_set guest_name_skipped guest_first_action
    blast_composed blast_sent blast_open
    build_cloned past_event_submitted past_event_created
    rsvp_set
    fact_change_offered fact_change_applied fact_change_refused
    fact_changes_staged fact_changes_published shape_changed version_restored
    member_removed member_unbanned ban_refused
    chat_message_deleted chat_message_reported chat_report_resolved
    dm_deleted dm_reported photo_hidden photo_shown report_emailed
    address_resolved handle_minted handle_changed custom_address_set
    address_shared access_changed
    question_asked sticker_left guest_names_set
    chat_message_edited dm_edited sent_message_edited
    memory_media_added memory_video_refused media_liked memory_cover_set
    media_download_requested media_zip_requested media_zip_served media_saved
    upload_refused upload_delete_scheduled upload_file_deleted upload_removed_served image_metadata_stripped
    check_in_set check_in_visibility_set check_in_recorded check_in_refused check_in_undone check_in_code_viewed
    join_page_opened join_tapped join_refused zoom_connected zoom_disconnected call_created call_sync_failed
    zoom_participants_matched recording_received recording_copied recording_removed
    date_poll_names_hidden list_names_hidden pii_fields_redacted questions_alias_filtered
    member_joined link_review_offered link_review_resolved access_closed invite_list_redacted privileged_refused
    chase_capped checkout_settled checkout_refused addition_escalated
    idea_accepted idea_declined addition_landed addition_undone mimi_handle_all
    event_cancelled event_restored mimi_jobs_set join_request_answered
    host_card_offered host_card_applied host_card_refused
    generation_retried
    person_card_opened person_card_request_sent person_card_request_accepted
    person_card_message_tapped person_card_event_tapped
    mimi_intro_delivered mimi_explainer_opened
    look_saved look_applied look_renamed look_deleted look_default_set look_default_applied
    screen_checked screen_decided screen_set screen_rules_set screen_blurred screen_blur_set
    memory_visibility_changed profile_memory_set public_memory_opened
    friend_memory_notified friend_photos_notified memory_door_closed memory_door_took_part
    custom_address_released person_card_memory_tapped person_muted
    landing_cta_tapped push_prompt_shown push_prompt_answered
    render_failed
    public_page_opened embed_loaded public_event_tapped public_page_shared
    embed_code_copied embed_code_sent public_page_set public_page_customized public_page_switched
    push_opened invite_answered invites_resent invite_by_text invite_by_mail invite_stopped push_held
    host_message_in host_message_out signin_returned_to_create guest_keep_memory_tapped
    guest_bar_rsvp_tapped
    chip_in_hold_refused_full date_lock_voters_told template_search_by_word
    email_reply_received guest_confirmation_sent invite_import_batch signin_returned_to_event
    invite_held invite_reclaim_requested invite_released
    scheduled_message_set scheduled_message_sent rsvp_paid_set
    rsvp_days_picked date_poll_locked multiday_daily_line_sent notice_calendar_attached
    countdown_sent waitlist_closed_sent
    email_answer_opened email_answer_confirmed
    guest_email_bounced bounce_fixed bounce_notice_shown guest_added_by_name guest_contact_added
    picture_described media_described
    host_thread_started host_thread_refused host_thread_answered
    claims_freed guest_left_event
    rsvp_step_redirect rsvp_step_finished rsvp_party_growth_asked rsvp_party_growth_decided
    rsvp_turned_down standing_overflow standing_dormant guest_rejoin_requested
    day_moved day_move_told day_move_reconfirmed
    host_offer_offered host_offer_withdrawn host_offer_accepted host_offer_declined host_offer_expired host_offer_refused
    host_followed host_unfollowed host_follow_confirmed host_audience_stopped follower_news_sent past_guests_opened past_guests_invited
    item_reported item_report_decided paid_back_set paid_back_told rsvp_late_asked companion_added guest_preview_opened
    desk_opened desk_tab_opened concern_acted concern_dismissed job_position_set
    mimi_intent_held mimi_intent_sent mimi_intent_stopped mimi_intent_edited mimi_intent_sent_now
    mimi_intent_moved scheduled_message_edited scheduled_message_sent_now scheduled_message_deleted
    chat_schedule_opened chat_scheduled_opened
    place_vote_suggested place_vote_cast place_vote_removed place_vote_locked
    mimi_intent_skipped mimi_fixed ask_mimi_asked ask_mimi_card_tapped ask_mimi_do_all
    decision_opened decision_answered answer_saved answer_used automation_add_opened
    host_defaults_saved host_defaults_applied host_brief_sent
    run_opened run_played run_completed run_dot_tapped run_edit_from run_intro_dismissed
    round_called_off round_day_set round_lapsed date_announced day_by_set
    brand_logo_saved brand_logo_removed brand_colors_saved brand_new_events_set
    brand_colors_applied brand_colors_worn picture_colors_opened picture_colors_applied
    logo_prompt_tapped photo_colour_offered photo_colour_applied block_size_set cover_height_set
    ai_add_placed event_first_outside_open edit_exit_with_adds draft_reviewed adds_fanned_out
    create_signed_out_opened create_signed_out_built picker_opened picker_searched picker_picked
    look_menu_opened look_save_opened poster_saved poster_shared page_ready
    add_email_started add_email_confirmed email_unsubscribed guest_list_exported
    chat_mail_set reply_route_set guest_brand_tapped
    block_added part_preset_set part_slot_filled part_slot_emptied block_pages_set after_page_set
    vote_added memory_hidden_set memory_removed own_profile_opened cover_focus_set host_chat_opened host_chat_sent
    cohosts_empty_opened guest_lines_opened guest_line_opened guest_line_reply_tapped
    chat_post_refused chat_sign_in_tapped chat_sign_in_returned side_column_opened side_column_folded
    artwork_drawing_saved artwork_drawing_dismissed artwork_drawing_repicked artwork_full_refused
    guest_gate_refused guest_gate_passed asks_numbered
    ask_sent ask_answered asking_set voice_pass message_merged ask_joined
    font_picked
    automation_read automation_refused automation_set_up automation_fired automation_page_edit
    running_set running_cancelled automation_deleted
    message_time_moved message_time_reset
    make_it_yours_opened make_it_yours_folded make_it_yours_closed make_it_yours_fix page_fix_staged
    settings_staged settings_published panel_opened panel_row_opened panel_side panel_page_picked panel_asked panel_history panel_closed
    place_saved place_updated place_deleted place_starts_events_set event_place_set place_suggested
    event_renamed template_extras_carried
    ask_answered ask_rebased rewrite_lock_refused ask_pin_set ask_pin_cleared ask_queued ask_desk_handoff ask_undo_tapped ask_undo_typed ask_look_beside ask_parts ask_withdrawn build_note_written build_note_seen
    settings_live chip_in_set chip_in_shown chip_in_tapped chip_in_handle_set
    home_need_opened home_need_put_down home_need_picked_up home_coming_opened home_gap_opened
    guest_list_opened invite_page_opened cohost_adder_opened cohost_added profile_section_opened
    video_reclaim_run picture_search_throttled cover_stock_kept share_art_stale_served share_art_joined
    share_art_warmed flyer_fetched flyer_saved flyer_shared effect_picked
    rundown_opened rundown_tab_opened people_section_opened people_link_copied people_invite_sent
    panel_discarded house_palette_viewed dark_mode_set
    event_opening_shown cover_tone_read background_set banner_fill_set
    banner_look_set cover_size_set section_title_size_set block_page_sent
    block_parent_picked artwork_words_styled sticker_picked look_picked make_it_yours_resized panel_ask_opened round_numbers_kept
    decoration_added decoration_changed decoration_removed
    cover_zoom_set cover_tint_set cover_motion_set
    check_in_days_set day_capacity_set rsvp_day_full waitlist_day_joined waitlist_day_admitted
    memory_days_shown host_check_answered commitment_soon_sent stock_sold_out
    claims_list_added slot_time_set
    door_domain_set door_code_sent door_code_verified door_code_failed door_account_confirmed
    door_admitted door_other_way
    team_created team_renamed team_handle_set team_brand_saved organizer_invited organizer_joined
    organizer_declined organizer_removed organizer_left team_handed_over team_deleted event_hosted_as
    team_section_opened team_page_opened
    rsvp_without_email cohost_sign_in_sent event_renamed_from_headline copy_invites_released host_digest_kept host_digest_sent
    invite_refused_shown invite_handoff_opened check_in_offered food_fact_set
    event_join_retry occasion_previewed guest_join_retry
    rsvp_held_for_line question_answer_sent rows_staged
    claims_resized order_confirmed surprise_set surprise_refused buyer_named
    event_zone_set walk_in_over_capacity rsvp_unsent guestbook_draft_replayed fact_edit_retried
    device_carried order_void_repeat desk_orders_opened check_in_carried past_rounds_opened item_rsvp_refused
  )

  # GAP-PLAN D1 — the guest funnel (link → participating), in order. Every
  # guest of every event pays this path; the sacred metric is the p50 from
  # `guest_link_opened` to `guest_first_action` on a cold phone browser. The
  # client stamps each event with `ms_since_open` (milliseconds since the
  # guest screen mounted) so the query needs no cross-row joins. The events a
  # GUEST socket may report through the build channel are exactly these
  # (plus the share-sheet pair) — an anonymous socket must not be able to
  # forge auth-funnel rows.
  @guest_events ~w(
    guest_link_opened guest_first_paint guest_name_prompted guest_name_set
    guest_name_skipped guest_first_action share_sheet_opened share_sheet_failed
    blast_open media_saved check_in_code_viewed mimi_explainer_opened
    render_failed email_answer_opened email_answer_confirmed page_ready
    guest_brand_tapped chat_sign_in_tapped side_column_opened side_column_folded
    guest_gate_passed chip_in_shown chip_in_tapped
    door_admitted door_other_way guest_bar_rsvp_tapped guest_join_retry
  )

  def guest_events, do: @guest_events

  # The events a HOST socket may report from the app, on top of the guest
  # list: what the desk shows and what the host did with it. Everything Mimi
  # does herself is tracked on the server where it happens.
  @host_events ~w(desk_opened desk_tab_opened decision_opened automation_add_opened ask_mimi_card_tapped
                  run_played run_completed run_dot_tapped run_edit_from run_intro_dismissed
                  draft_reviewed invite_refused_shown invite_handoff_opened desk_orders_opened)

  def host_events, do: @host_events

  @id_keys ~w(user_id build_id)a
  @str_keys ~w(install_id client_session_id attempt_id conn_id platform app_version os_version device_model dist_channel reason)a
  @max_props 12

  def events, do: @events

  @doc """
  Record one funnel event. `attrs` may carry any of the correlation/descriptor
  keys plus `:props` (small whitelisted map). Unknown events are dropped (and
  logged once at warning) rather than polluting the table.
  """
  def track(event, attrs \\ %{}) when is_binary(event) do
    if event in @events do
      row =
        %{
          event: event,
          at: DateTime.utc_now(:second),
          props: safe_props(Map.get(attrs, :props) || Map.get(attrs, "props"))
        }
        |> put_ids(attrs)
        |> put_strs(attrs)

      Repo.insert_all("funnel_events", [row])
      :ok
    else
      require Logger
      Logger.warning("Funnel: dropped unknown event #{inspect(event)}")
      :ok
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp put_ids(row, attrs) do
    Enum.reduce(@id_keys, row, fn k, acc ->
      case fetch(attrs, k) do
        v when is_integer(v) -> Map.put(acc, k, v)
        _ -> acc
      end
    end)
  end

  defp put_strs(row, attrs) do
    Enum.reduce(@str_keys, row, fn k, acc ->
      case fetch(attrs, k) do
        v when is_binary(v) and v != "" -> Map.put(acc, k, String.slice(v, 0, 120))
        _ -> acc
      end
    end)
  end

  defp fetch(attrs, k), do: Map.get(attrs, k) || Map.get(attrs, Atom.to_string(k))

  # props: scalar values only, capped count, capped string length.
  defp safe_props(props) when is_map(props) do
    props
    |> Enum.filter(fn {k, v} ->
      (is_binary(k) or is_atom(k)) and (is_binary(v) or is_number(v) or is_boolean(v))
    end)
    |> Enum.take(@max_props)
    |> Map.new(fn {k, v} ->
      v = if is_binary(v), do: String.slice(v, 0, 200), else: v
      {to_string(k), v}
    end)
  end

  defp safe_props(_), do: %{}

  @doc "Prune raw events older than `days` (called from the data pruner)."
  def prune(days \\ 180) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -days * 86_400, :second)
    Repo.delete_all(from(e in "funnel_events", where: e.at < ^cutoff))
  rescue
    _ -> :ok
  end
end
