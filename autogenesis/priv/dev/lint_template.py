#!/usr/bin/env python3
"""
Pre-flight lint for a template — the checks that do NOT need the app to
compile.

`scripts/validate_templates.exs` runs the full ValidatorSuite and is the real
gate, but it needs `mix run` and every dep, so it is not always reachable.
This is the cheap half: it walks the JSON and catches the mistakes that each
cost a round trip while writing OCCASION-PLAN's twelve new occasions.

THE BAR IT IS TUNED TO: silent on every template currently in the corpus. A
linter that flags twenty good files is a linter nobody runs, so a rule only
lives here if the whole corpus passes it. Rules that sounded right and were
dropped for failing that bar are named in the comments, because the next
person will think of them too.

    python3 priv/dev/lint_template.py [slug ...]      (no args = all)
"""
import json
import os
import re, glob, re, sys

# DRIFT PAIR with templates.ex's @hidden_slugs (@record_hidden; the hidden
# non-event templates were deleted Sep 25 2026). This script has no Elixir, so
# the list is spelled twice; when one gains a slug the other has to. The
# `shell-*` PREFIX is handled separately (see `offerable` below) so the shells
# do not make this list grow.
HIDDEN = set("""looking-back""".split())

# Seed macros expand in the top-level "state"/"local" maps when the app first
# opens, and nowhere else. NOTE the narrowness: bare "$today" and "$now" are
# resolved at RUNTIME by the action executor and are used all over the corpus
# — only the OFFSET forms ("$today+3d", "$today-1d@19:00") are seed-time.
# $event_date is seed-only in EVERY form, bare included: the anchor is a fact
# about the BUILD and an action runs against state, so there is no clause for
# it anywhere but the seed maps.
SEED_OFFSET = re.compile(r'\$today\s*[+-]|\$event_date')

# Components that send their action a MAP. Reading bare $action_payload there
# stores the whole map where a value was meant.
PAYLOAD_MAPS = {"Bracket": ("advance_action", ["match_id", "winner", "round"])}

# Reserved platform intents a control may name as its action_id: they resolve
# in the renderer, not in the page's "actions" map. Mirrors
# CapabilityRegistry.authorable_intents/0 — keep the two in step.
RESERVED_INTENTS = {"__poll_lock__", "__epoch_history__"}

ACTION_REF_PROPS = ("action_id claim_action release_action submit_action advance_action "
                    "write_action mark_action unmark_action toggle_action remove_action "
                    "delete_action check_action row_action reorder_action swipe_action").split()


def _rsvp_reads(node, allowed, probs, where):
    if isinstance(node, dict):
        for k, v in node.items():
            if isinstance(v, str):
                if '$rsvp.' in v and k not in allowed:
                    probs.append('%s: "%s" reads %s - the RSVP roster is '
                                 'readable only in "members_source"' % (where, k, v))
            else:
                _rsvp_reads(v, allowed, probs, where)
    elif isinstance(node, list):
        for v in node:
            _rsvp_reads(v, allowed, probs, where)


ADDERS = {"array_push", "array_add", "array_upsert", "array_toggle_item", "update_state"}


def _collect_type(node, want, out):
    if isinstance(node, dict):
        if node.get("type") == want:
            out.append(node)
        for v in node.values():
            _collect_type(v, want, out)
    elif isinstance(node, list):
        for v in node:
            _collect_type(v, want, out)


def _adds_to(node, key):
    if isinstance(node, dict):
        if node.get("type") in ADDERS and node.get("target") in (key, "$state." + key):
            return True
        return any(_adds_to(v, key) for v in node.values())
    if isinstance(node, list):
        return any(_adds_to(v, key) for v in node)
    return False


def lint(slug):
    # A slug names a corpus template; a PATH lints a file anywhere, which is
    # what an author (or an agent authoring one against the doctrine) needs
    # before the file is anywhere near priv/templates.
    path = slug if slug.endswith('.json') else 'priv/templates/%s.json' % slug
    d = json.load(open(path, encoding='utf-8'))
    a = d.get('ast', {})
    probs = []
    actions = set(a.get('actions', {}))
    state = set(a.get('state', {}))
    local = set(a.get('local', {}))
    derived = set(a.get('derived_keys', {}))
    full = json.dumps(a)
    tree = json.dumps(a.get('screens') or a.get('ui') or {})

    # ── every declared state key is bound, read or written ───────────────────
    # An Rsvp's headcount_target / needs_target IS the write for its key, which
    # is why those look unread and are fine.
    written = set(re.findall(
        r'"(?:headcount_target|needs_target|transport_target|mode_target|asks_target|sessions_target)"'
        r'\s*:\s*"([a-z_]+)"', full))
    # A BARE name is a state reference: Currently/PhotoGallery/Guestbook bind
    # "currently", not "$state.currently", and a collection_query targets the
    # bare key. Missing this flagged six good templates.
    bare = set(re.findall(r'"(?:bind|data_source|source|collection|target|items_source)"\s*:\s*"([a-z_][a-z0-9_]*)"', full))
    for act in a.get('actions', {}).values():
        if not isinstance(act, dict):
            continue
        for step in [act] + [s for s in act.get('steps', []) if isinstance(s, dict)]:
            t = step.get('target')
            if isinstance(t, str):
                written.add(t.replace('$state.', '').split('.')[0])
            for k in ('collection', 'target'):
                v = step.get(k)
                if isinstance(v, str):
                    written.add(v)
    for k in state:
        if ('$state.%s' % k) in full or k in written or k in bare:
            continue
        probs.append("state '%s' never bound/read/written" % k)

    # ── the event's own day is BOUND, never seeded ───────────────────────────
    # A key seeded with the bare $event_date anchor IS the event's day by
    # construction, so rendering it is rendering a COPY: seeds expand once at
    # first open and nothing rewrites them, so the page keeps the old day after
    # the organizer moves the event while the rail, the .ics, the share card and
    # the change notice all move. Read $context.event.date instead — it resolves
    # per render and carries the guest gate. An OFFSET ($event_date+2d) is a
    # page-owned moment and is exactly what the macro is for, so it passes; a
    # key the PLATFORM writes (date_target / slot_target) is a mirror, not a
    # copy, and passes too.
    #
    # ONLY THE BARE ANCHOR, and this rule UNDER-COVERS on purpose. A clock time
    # ("$event_date@19:30") is a copy when it is the party's start and a
    # page-owned moment when it is when the van arrives - move-day has five of
    # those and match-day's meet_at is another, all correct. Nothing structural
    # separates them, and a rule that flags good files is one nobody runs, so
    # the @-form is left to the doctrine's bind-don't-seed line and to review.
    own_day = re.compile(r'^\$event_date$')
    mirrors = set(re.findall(r'"(?:date_target|slot_target)"\s*:\s*"([a-z_]+)"', full))
    for sk, sv in (a.get('state') or {}).items():
        if sk in mirrors or not isinstance(sv, str) or not own_day.match(sv):
            continue
        if ('"$state.%s"' % sk) in tree or ('$state.%s |' % sk) in tree:
            probs.append("state '%s' seeds a COPY of the event's own day (%s) and the "
                         "page renders it - bind $context.event.date instead" % (sk, sv))

    # ── every action is fired by something ───────────────────────────────────
    # Searched across the WHOLE ast, not just the screens: triggers, schedules
    # and other actions fire actions too. Its own key is one occurrence, so a
    # reference means more than one.
    for name in actions:
        if name in a.get('on_mount', []):
            continue
        if full.count('"%s"' % name) > 1:
            continue
        probs.append("action '%s' never fired" % name)

    # ── references resolve ───────────────────────────────────────────────────
    # "<topic>_error" is a platform-provided key on a fetch_data target, so a
    # page may read one it never declared.
    fetch_targets = set(re.findall(r'"type"\s*:\s*"fetch_data".{0,200}?"target"\s*:\s*"([a-z_]+)"', full))
    for ref in set(re.findall(r'\$state\.([a-z_]+)', tree)):
        if ref in state or ref in derived:
            continue
        if ref.endswith('_'):
            # a dynamic key ("$state.log_$item.id"); the regex caught the stem
            continue
        if ref.endswith('_error') and ref[:-6] in (state | derived | fetch_targets):
            continue
        probs.append("$state.%s undeclared" % ref)
    for ref in set(re.findall(r'\$state\.([a-z_]+)', a.get('pulse', '') or '')):
        if ref not in state and ref not in derived:
            probs.append("pulse $state.%s undeclared" % ref)
    for prop in ACTION_REF_PROPS:
        for v in set(re.findall(r'"%s"\s*:\s*"([a-z_]+)"' % prop, tree)):
            if v not in actions and v not in RESERVED_INTENTS:
                probs.append("%s -> %s is not an action" % (prop, v))

    # ── seed macros ──────────────────────────────────────────────────────────
    for k, v in a.items():
        if k in ('state', 'local'):
            continue
        if SEED_OFFSET.search(json.dumps(v)):
            probs.append("seed date OFFSET macro used outside state/local, in '%s'" % k)

    # ── payload contracts ────────────────────────────────────────────────────
    for comp, (prop, keys) in PAYLOAD_MAPS.items():
        for aid in set(re.findall(r'"%s"\s*:\s*"([a-z_]+)"' % prop, tree)):
            act = a.get('actions', {}).get(aid, {})
            if json.dumps(act.get('value_source')) == '"$action_payload"':
                probs.append("%s's %s '%s' reads bare $action_payload (it sends {%s})"
                             % (comp, prop, aid, ', '.join(keys)))

    # ── pointers ─────────────────────────────────────────────────────────────
    sources = state | set(a.get('schemas', {})) | derived
    cl = a.get('claims')
    if cl:
        if cl.get('source') not in sources:
            probs.append("claims source is not a state array, a collection or a derived key")
        if not (cl.get('holder') or cl.get('via')):
            # Claims.spec/1 returns nil without exactly one of these, so the
            # pointer silently is not one.
            probs.append("claims declares neither holder nor via")
    ag = a.get('agenda')
    if ag and ag.get('source') not in sources:
        probs.append("agenda source is not a state array, a collection or a derived key")
    # COMPONENT-CONTRACT-PLAN §3b: "poll" is a LIST of votes – each over its
    # own options list. Mirrors PollValidator for the fast loop.
    po = a.get('poll')
    if po is not None:
        if not isinstance(po, list):
            probs.append("poll is a list of votes, not a single map")
        else:
            seen = set()
            for v in po:
                if not isinstance(v, dict):
                    probs.append("a poll entry is not a map")
                    continue
                for k in ('source', 'votes'):
                    if v.get(k) not in sources:
                        probs.append("poll %s '%s' is not a state array, a collection or a derived key" % (k, v.get(k)))
                if not v.get('vote_key'):
                    probs.append("poll entry '%s' has no vote_key" % v.get('source'))
                if v.get('source') in seen:
                    probs.append("two votes read the same options list '%s'" % v.get('source'))
                seen.add(v.get('source'))
            # ("settles" and its page-drawn lock-in are retired: the PlaceVote
            # rule below flags either, Sep 25 2026.)
    me = a.get('memories')
    if me:
        if me.get('source') not in sources:
            probs.append("memories source is not a state array, a collection or a derived key")
        # created_at / created_by are stamped by the platform on every
        # collection insert, so a pointer may name one that no schema declares.
        fields = (a.get('schemas', {}).get(me.get('source')) or {}).get('fields')
        if isinstance(fields, dict):
            for k in ('media', 'caption', 'at', 'kind'):
                f = me.get(k) or ('image_url' if k == 'media' else None)
                if f and f not in ('created_at', 'created_by') and f not in fields:
                    probs.append("memories %s names '%s', which the '%s' schema does not have"
                                 % (k, f, me.get('source')))
        # THE MEMORIES SOURCE IS EVERYBODY'S. Three platform surfaces read it
        # and none can answer a per-viewer rule: the tile is composed once per
        # event, the album across events, the counts are one number. Mirrors
        # MemoriesValidator.
        scopes = a.get('scopes')
        if isinstance(scopes, dict) and me.get('source') in scopes:
            probs.append("memories source '%s' also carries a 'scopes' rule — the memories source is everybody's"
                         % me.get('source'))
        # ROLLOVER CLEARS WHAT THE EPOCHS BLOCK DECLARES, and on a photo
        # surface that is the archive deleting itself once a round.
        ep = a.get('epochs')
        ep = {'state': ep} if isinstance(ep, list) else (ep or {})
        if me.get('source') in (list(ep.get('state') or []) + list(ep.get('collections') or [])):
            probs.append("memories source '%s' is declared per-round in 'epochs' — rollover would clear the photos"
                         % me.get('source'))

    # RESERVED PLATFORM COLLECTIONS (FACTS-HANDOFF §1). The platform keeps its
    # own rows in these two and DROPS the key on its way out of a state write,
    # so a page's list under either name is invisible to the page that declared
    # it. Mirrors MemoriesValidator's reserved_errors/1.
    for _res in ('__memories__', '__rsvp_waitlist__'):
        if _res in (list((a.get('state') or {}).keys())
                    + list((a.get('collections') or {}).keys())
                    + list((a.get('schemas') or {}).keys())):
            probs.append("'%s' is a reserved platform collection – a list of yours under that "
                         "name would be invisible to the page that declared it" % _res)

    # THE EVENT'S ONE LINE (FACTS-HANDOFF §2). Read by the invite and the link
    # preview OUTSIDE the page, so a declaration naming a key that is not
    # seeded is invisible from inside the event — the share text quietly falls
    # back to "An event on Mimi". Mirrors PitchValidator.
    pi = a.get('pitch')
    if pi is not None:
        if not isinstance(pi, str):
            probs.append("pitch must be the bare name of the state key holding the event's one line")
        else:
            key = pi.strip()
            if key.startswith('$state.'):
                key = key[len('$state.'):]
            seeded = (a.get('state') or {}).get(key)
            if not key or '.' in key:
                probs.append("pitch '%s' is not a bare top-level state key" % pi)
            elif key not in (a.get('state') or {}):
                probs.append("pitch names '%s', which is not a seeded state key" % key)
            elif not isinstance(seeded, str) or not seeded.strip():
                probs.append("pitch '%s' is seeded as %r — the event's one line is a string" % (key, seeded))
            elif len(' '.join(seeded.split())) > 200:
                probs.append("pitch '%s' is longer than 200 characters — the platform drops it rather than truncating" % key)

    # A $state LIST THAT ACTIONS WRITE MUST ALSO BE READ. StateBindingValidator:
    # "a list that actions WRITE but nothing ever reads — no screen binds it, no
    # derived_key sources it. Every row written to it is invisible, so the work
    # of maintaining it is thrown away." My own rule above accepts
    # bound-OR-read-OR-written, so it passed game-night's pick_votes, which was
    # written by the vote action and read only by the `poll` POINTER — and a
    # pointer is a PLATFORM read, which this check deliberately does not count,
    # exactly as the real validator does not.
    written = set()
    for act in (a.get('actions') or {}).values():
        for step in ([act] + list(act.get('steps') or [])) if isinstance(act, dict) else []:
            if isinstance(step, dict) and isinstance(step.get('target'), str):
                written.add(step['target'].replace('$state.', '').split('.')[0])
    derived_sources = set()
    for spec in (a.get('derived_keys') or {}).values():
        if isinstance(spec, dict):
            for k in ('source', 'lookup_source'):
                if isinstance(spec.get(k), str):
                    derived_sources.add(spec[k])
    for k, v in (a.get('state') or {}).items():
        if not isinstance(v, list) or k not in written:
            continue
        # A BARE NAME IS A READ TOO. QABox/Reviews/Guestbook take
        # "collection":"questions" rather than a $state binding, and List/Table
        # take "collection" or a bare "data_source" — six good templates were
        # flagged before this clause, which is the shape this linter was tuned
        # against once already (see the dropped rules below).
        bare = re.search(r'"(?:collection|data_source|source|bind)"\s*:\s*"%s"' % re.escape(k), tree)
        if ('"$state.%s' % k) in tree or bare or k in derived_sources:
            continue
        probs.append("state '%s' is a list actions WRITE but nothing reads — a pointer "
                     "is a platform read and does not count" % k)

    # ── the corpus invariants ────────────────────────────────────────────────
    # EVERY EVENT HAS A MEMORIES PAGE (owner, Sep 25 2026): the screen named
    # "after", holding a role "memories" Section. Mirrors template_corpus_test
    # for the fast loop – a template is validated raw, so MemoriesPageRepair
    # adding one at clone time does not count.
    def _has_memories_section(node):
        if not isinstance(node, dict):
            return False
        if node.get('type') == 'Section' and node.get('role') == 'memories':
            return True
        return any(_has_memories_section(c) for c in (node.get('children') or []))

    after_page = (a.get('screens') or {}).get('after')
    if not isinstance(after_page, dict):
        probs.append('no Memories page – every event has a screen named "after"')
    elif not _has_memories_section(after_page):
        probs.append('the Memories page ("after") has no role "memories" Section')

    # A NAVIGATE TO A SCREEN THAT IS NOT THERE. The mirror of the rule below,
    # and the one that a screen FOLD breaks: deleting a screen and rewriting the
    # nav leaves every `navigate` in `actions` pointing at a name that no longer
    # resolves. ast_integrity says so too ("navigates to screen X, which is not
    # defined"), but only under `mix run`; five templates shipped this way for a
    # round because the fast loop could not see it. Walks steps and branches,
    # since the offender is usually a sequence's last step.
    screens_now = set((a.get('screens') or {}).keys())
    if screens_now:
        def _nav_targets(node, path):
            out = []
            if isinstance(node, dict):
                if node.get('type') in ('navigate', 'then_navigate'):
                    t = node.get('screen') or node.get('then_navigate')
                    if isinstance(t, str) and t:
                        out.append((path, t))
                for k in ('then_navigate', 'home'):
                    t = node.get(k)
                    if isinstance(t, str) and t:
                        out.append((path, t))
                for k, v in node.items():
                    out += _nav_targets(v, path)
            elif isinstance(node, list):
                for v in node:
                    out += _nav_targets(v, path)
            return out

        for name, act in (a.get('actions') or {}).items():
            for _p, target in _nav_targets(act, name):
                if target not in screens_now:
                    probs.append("action '%s' navigates to screen '%s', which is not "
                                 "defined (a fold that deleted a screen has to retarget "
                                 "the actions too)" % (name, target))

    # A SCREEN REACHED ONLY BY "navigate_to" IS UNREACHABLE IN A TEMPLATE.
    # The shorthand is legal in a GENERATED build because AstRepair.maybe_synth_nav
    # turns it into a real navigate action before the suite runs. But
    # scripts/validate_templates.exs runs ValidatorSuite.flat RAW, with no repair
    # pass — so in the corpus the edge does not exist yet and ast_integrity calls
    # the screen unreachable. trail-race shipped exactly this and was the only
    # template in 74 doing it: the other 18 sheet screens use a navigate action
    # or then_navigate. Cheap to check here, a full mix run to find otherwise.
    screens = a.get('screens') or {}
    if len(screens) > 1:
        # THE ROOT IS "initial_screen", NOT THE FIRST KEY IN THE MAP. The real
        # reachability walk (ast_repair.ex, reachable_screens) roots at
        # initial_screen; `next(iter(screens))` agreed with it only because every
        # template in the corpus happened to declare its entry first. game-day
        # (screens: manage, party / initial_screen: party) is the counter-example
        # and this rule reported its ENTRY screen as unreachable.
        entry = a.get('initial_screen') or next(iter(screens))
        real_edges = set()
        for act in (a.get('actions') or {}).values():
            if isinstance(act, dict):
                for k in ('screen', 'then_navigate'):
                    v = act.get(k)
                    if isinstance(v, str):
                        real_edges.add(v)
        nav_blob = json.dumps(a.get('nav') or {})
        shorthand = set(re.findall(r'"navigate_to"\s*:\s*"([^"]+)"', tree))
        for name in screens:
            if name == entry or name in real_edges or ('"%s"' % name) in nav_blob:
                continue
            if name in shorthand:
                probs.append("screen '%s' is reached ONLY by navigate_to — legal in a "
                             "build (repair synthesizes the action) but UNREACHABLE in a "
                             "template, which is validated raw" % name)

    # ONE-PASS N4: every `shell-*` slug is hidden BY PREFIX, so the six
    # archetype shells do not each have to be spelled into the drift pair
    # above. A shell is cloned by the create path and never offered.
    slug = d.get('slug') or ''
    offerable = slug not in HIDDEN and not slug.startswith('shell-')
    for key in ('slug', 'title', 'icon', 'category', 'description', 'tags'):
        if key not in d:
            probs.append("missing top-level '%s'" % key)
    # A LOCATION TOPIC ON AN EVENT READS THE EVENT'S PIN, never the viewer's
    # device. `{"name": "My Location"}` and an empty params map both resolve to
    # the DEVICE, so a guest two cities away saw their own forecast under a
    # heading that said the venue — day-of's section was literally titled
    # "Weather at the venue". The doctrine said to do it: the passage was
    # written when a build was a personal app. Offerable only, because a
    # personal dashboard (hidden, pre-pivot) is the case device coords exist
    # for and local-pulse is still correct.
    if offerable:
        for name, act in (a.get('actions') or {}).items():
            if not isinstance(act, dict):
                continue
            if act.get('topic') in ('weather', 'air_quality', 'pollen'):
                if (act.get('params') or {}).get('lat') != '$context.event.lat':
                    probs.append("'%s' fetches %s without the event's own pin — bind "
                                 "$context.event.lat/lon, or a guest reads the weather "
                                 "where THEY are standing" % (name, act.get('topic')))

    if offerable:
        if not d.get('motif'):
            probs.append("offerable template with no motif")
        # Only meaningful WITH artwork. Without the guard a motif-less template
        # always printed TWO lines instead of one, which broke this linter's own
        # stated bar (silent on the corpus) for every template authored before
        # its motif is added — two agents hit it independently.
        if d.get('motif') and d.get('motif_variant') not in ('ground', 'subject', 'photo', 'none'):
            probs.append("motif_variant is not one the platform draws")

    # THE PLATFORM ROSTER IS READ IN EXACTLY ONE PLACE. "$rsvp" is the gated
    # RSVP payload the renderer mounts for the Rsvp block. It resolves in a
    # BINDING and nowhere else: an action value slot has no clause for it and
    # would write the literal text into a record, and a derived key would
    # compute one viewer's gated list once and share it. Mirrors
    # StateBindingValidator.collect_rsvp_reads/1.
    _rsvp_reads(a.get('screens') or a.get('ui'), {'members_source'}, probs, 'a binding')
    for section in ('actions', 'triggers', 'derived_keys'):
        _rsvp_reads(a.get(section), set(), probs, section)

    # A DATE POLL THE HOST CANNOT ADD A DATE TO CANNOT BE SETTLED.
    # Mirrors Autogenesis.DatePollValidator so an author finds it here rather
    # than in a full validate run: the component hangs the vote and the
    # owner's lock-in but has NO built-in add, and `options` binds a plain
    # $state array, so a page that never authored the control welds the host
    # to the days it guessed. reunion.json shipped in exactly that state.
    polls = []
    _collect_type(a, "DatePoll", polls)
    for dp in polls:
        opts = dp.get("options")
        if isinstance(opts, list):
            probs.append("DatePoll: \"options\" is an inline list - nobody can "
                         "ever add a date to a literal")
            continue
        if not (isinstance(opts, str) and opts.startswith("$state.")):
            continue
        path = opts[len("$state."):]
        key = path.split(".")[0]
        # CRUD-PLAN 4D: a bare key has the platform host editor.
        editable = "." not in path and key not in (a.get("derived_keys") or {})
        if not editable and not _adds_to(a.get("actions", {}), key):
            probs.append("DatePoll: nothing adds a date to '%s' - the host is "
                         "stuck with the seeded candidates" % key)
        if not a.get("state", {}).get(key) and not isinstance(dp.get("empty"), dict):
            probs.append("DatePoll: '%s' seeds empty and the node declares no "
                         "\"empty\", so the poll renders as nothing" % key)

    # THE PLACE VOTE IS A PRIMITIVE (owner, Sep 25 2026). A template is an
    # exemplar the builder copies, so it teaches the current shape only: ONE
    # PlaceVote whose collection the page declares ([]) and loads, and none
    # of the retired pointer vote ("settles": "place", "__poll_lock__"), which
    # the platform no longer reads for "haven't voted". Mirrors
    # Autogenesis.PlaceVoteValidator plus the doctrine's PlaceVote example.
    place_votes = []
    _collect_type(a, "PlaceVote", place_votes)
    pv_collections = []
    for pv in place_votes:
        c = pv.get("collection") or "place_votes"
        if c not in pv_collections:
            pv_collections.append(c)
    if len(pv_collections) > 1:
        probs.append("PlaceVote: %d place votes (%s) - the event has one place, so ONE PlaceVote"
                     % (len(pv_collections), ", ".join(pv_collections)))
    for c in pv_collections:
        if a.get("state", {}).get(c) != []:
            probs.append("PlaceVote: its collection '%s' is not declared as [] in state" % c)
        loads = [v for v in (a.get("actions") or {}).values()
                 if isinstance(v, dict) and json.dumps(v).find('"collection": "%s"' % c) >= 0
                 and json.dumps(v).find('"collection_query"') >= 0]
        if not loads:
            probs.append("PlaceVote: nothing loads '%s' (a collection_query on mount)" % c)
    if any(isinstance(v, dict) and v.get("settles") for v in (a.get("poll") or [])
           if isinstance(a.get("poll"), list)):
        probs.append("poll: \"settles\" is retired - a vote on where it happens is a PlaceVote")
    if "__poll_lock__" in json.dumps([a.get("screens"), a.get("ui"), a.get("audiences")]):
        probs.append("__poll_lock__ is retired - a PlaceVote carries the host's lock-in")

    # ── every $name. read inside the tree is a root or an iterator in scope ──
    # `reunion`'s "Lock it in" sent `$pl.id` from a List that declared no
    # iterator, so the payload resolved to nothing and the lock silently did
    # nothing — and every check here passed it (Sep 13 2026). A name that is
    # neither a platform root nor an `iterator` declared on an ENCLOSING node
    # reads nothing. Silent on all 73 at introduction; `$rsvp` and `$profile`
    # are platform namespaces, not iterators.
    roots = {'state', 'local', 'context', 'action_payload', 'item', 'member', 'rsvp', 'profile'}
    ref = re.compile(r'\$([a-zA-Z_][a-zA-Z0-9_]*)\.')

    def _scoped(node, scope, where):
        if isinstance(node, dict):
            it = node.get('iterator')
            inner = scope | {it} if isinstance(it, str) else scope
            for k, v in node.items():
                _scoped(v, inner, where)
        elif isinstance(node, list):
            for v in node:
                _scoped(v, scope, where)
        elif isinstance(node, str):
            for name in ref.findall(node):
                if name not in roots and name not in scope:
                    probs.append("'$%s.' reads an iterator no enclosing List declares" % name)

    for root in ('screens', 'ui', 'audiences'):
        if root in a:
            _scoped(a[root], frozenset(), root)

    # DELIBERATELY NOT CHECKED, each tried and dropped for flagging templates
    # that pass the real suite:
    #   * "every collection has a schema" — book-club/votes, food-truck/reviews
    #     and gear-locker/gear have none and are correct.
    #   * "a written collection must be rendered" — the suite's own rule is
    #     narrower than the obvious reading (big-days, carpool-crew, group-vote).
    #   * "every $local a page reads must be declared in the top-level local
    #     map" — the doctrine asks for it and three templates don't (a
    #     PlaceInput's draft, __screen_params__), and $local defaults to null
    #     anyway. Real advice, wrong place: it would flag working files.
    return probs


# os.path.basename, not split('/'): on Windows glob returns
# 'priv/templates\bake-sale.json', and the old split kept the directory, so a
# no-argument run crashed before linting anything.
slugs = sys.argv[1:] or sorted(os.path.basename(f)[:-5] for f in glob.glob('priv/templates/*.json'))
bad = 0
for s in slugs:
    p = lint(s)
    if p:
        bad += 1
    print("%-24s %s" % (s, sorted(set(p)) or "clean"))
print("\n%d/%d clean" % (len(slugs) - bad, len(slugs)))
# Exit NONZERO when anything failed. It printed its findings and returned 0, so
# every caller that tried to gate on it got a false green — which is how three
# separate agents "linted clean" a file this tool had just complained about.
sys.exit(1 if bad else 0)
