import json, glob, os, re, sys, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

# CRUD-PLAN 4F: the template CRUD audit. Run from anywhere:
#   python priv/dev/crud_audit/crud_scan.py && python priv/dev/crud_audit/summarize.py
# It reads the TEMPLATE JSON and models the gate-changing repairs
# (VisitorGateRepair, hoisting). BLIND SPOTS, by construction: platform-owned
# writes that ride reserved channel events (Rsvp, DatePoll votes, Guestbook,
# QABox, StickerWall, SeatingChart seats, locks), the executor runtime guest
# row guard (ActionExecutor.own_guard/2), unevaluated conditions, and
# heuristic content labels for hidden templates (curated.py labels the rest).
ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))
TPL = os.path.join(ROOT, "priv", "templates")

HIDDEN = set("looking-back".split())
UNROUTABLE = {"looking-back"}

# ---- executor op classes -------------------------------------------------
CREATE = {"collection_insert", "array_push", "array_add", "react", "vote", "secret_assign"}
UPSERT = {"collection_upsert", "array_upsert"}
UPDATE = {"collection_update", "collection_set_field", "collection_toggle_field", "collection_increment_field",
          "collection_decrement_field", "collection_move", "array_update", "array_set_field",
          "array_increment_field", "array_decrement_field", "array_toggle_field", "array_set_all_field",
          "array_move_item", "array_reorder", "array_rotate", "array_shuffle", "array_sort", "array_map_to",
          "array_apply_field", "array_filter_to",
          "update_state", "object_update", "toggle_boolean", "increment_number", "decrement_number",
          "set_timestamp", "set_random", "append_string", "pick_winner", "random_pick"}
TOGGLE_ITEM = {"array_toggle_item"}
DELETE = {"collection_delete", "collection_clear", "array_remove", "array_clear", "clear_state"}
CALC = {"compute", "format_string", "date_add", "date_diff", "date_now", "cast_number", "array_count",
        "array_sum", "array_avg", "array_min", "array_max", "array_first", "array_last", "array_nth",
        "array_count_where", "array_delta", "array_sum_product", "collection_count"}
READ = {"collection_query", "collection_fetch", "fetch_data", "fetch_bundle", "llm_prompt", "ai_extract"}

# VisitorGateRepair (lib/autogenesis/visitor_gate_repair.ex), mirrored
SANCTIONED = set("collection_query collection_insert collection_update collection_upsert collection_delete collection_toggle_field collection_increment_field collection_decrement_field collection_set_field collection_count set_local_fields show_toast trigger_haptic celebrate navigate scroll_to scroll_to_top open_url copy_to_clipboard share_sheet secret_reveal notify".split())
NEVER = set("fetch_data fetch_bundle llm_prompt ai_extract export_data spend checkout void_order pay_member book_member contact_member request_from_member share_to_member notify_all notify_contact pick_winner subscribe_notification".split())


def guest_safe(a, actions, seen):
    if isinstance(a, str):
        if a in seen: return True
        if not isinstance(actions.get(a), dict): return False
        return guest_safe(actions[a], actions, seen | {a})
    if not isinstance(a, dict): return False
    if a.get("owner_only") is True: return False
    t = a.get("type")
    if t == "sequence" and isinstance(a.get("steps"), list):
        return all(guest_safe(s, actions, seen) for s in a["steps"])
    if t == "conditional":
        br = (a.get("on_true") if isinstance(a.get("on_true"), list) else ([a["on_true"]] if a.get("on_true") else [])) + \
             (a.get("on_false") if isinstance(a.get("on_false"), list) else ([a["on_false"]] if a.get("on_false") else []))
        return br != [] and all(guest_safe(b, actions, seen) for b in br)
    if t == "dispatch":
        cases = list(a["cases"].values()) if isinstance(a.get("cases"), dict) else []
        br = ([a["default"]] if a.get("default") else []) + cases
        def ok(b):
            if isinstance(b, list): return all(guest_safe(s, actions, seen) for s in b)
            return guest_safe(b, actions, seen)
        return br != [] and all(ok(b) for b in br)
    if t in SANCTIONED: return True
    if t in NEVER: return False
    # Mirrors VisitorGateRepair @guest_array_add / _communal / _row (CRUD-PLAN §4C).
    if t in ("array_push", "array_add", "react"): return True
    if t in ("array_toggle_field", "array_increment_field", "array_decrement_field"): return True
    if t in ("array_update", "array_remove", "array_upsert", "array_move_item", "array_set_field"):
        return a.get("own_only") is True or (isinstance(a.get("match"), dict) and len(a["match"]) > 0)
    if t is not None and isinstance(a.get("target"), str):
        return a["target"].startswith("$local.")
    return False


def nested_steps(a):
    d = [x for x in (a.get("steps") or []) if isinstance(x, dict)] if isinstance(a.get("steps"), list) else []
    out = list(d)
    for x in d: out += nested_steps(x)
    return out


def raw_gate(a, hoist=True):
    g = raw_gate0(a)
    if g == "ungated" and hoist:
        ns = nested_steps(a)
        if any(x.get("owner_only") is True for x in ns): return "owner(hoisted)"
        if any(x.get("host_only") is True for x in ns): return "host(hoisted)"
        if any(x.get("open_to") == "everyone" for x in ns): return "guest(hoisted)"
    return g


def raw_gate0(a):
    if a.get("owner_only") is True: return "owner"
    if a.get("host_only") is True: return "host"
    if a.get("open_to") == "everyone": return "guest"
    return "ungated"


def effective_gate(a, actions, ast):
    g = raw_gate(a).replace("(hoisted)", "")
    if g == "ungated" and not (isinstance(ast.get("roles"), list) and ast["roles"]):
        if guest_safe(a, actions, frozenset()):
            return "guest(repair)"
    return g


def children_steps(a):
    out = []
    if not isinstance(a, dict): return out
    for k in ("steps", "on_true", "on_false"):
        v = a.get(k)
        if isinstance(v, list): out += v
        elif v is not None: out.append(v)
    if isinstance(a.get("cases"), dict):
        for v in a["cases"].values():
            out += v if isinstance(v, list) else [v]
    if a.get("default") is not None:
        v = a["default"]; out += v if isinstance(v, list) else [v]
    return out


def flatten(a, actions, seen=frozenset(), via=()):
    """yield (step, via_chain) for leaf steps, resolving named refs."""
    if isinstance(a, str):
        if a in seen or a not in actions: return
        yield from flatten(actions[a], actions, seen | {a}, via + (a,))
        return
    if not isinstance(a, dict): return
    kids = children_steps(a)
    if a.get("type") in ("sequence", "conditional", "dispatch") or (kids and not a.get("type")):
        for k in kids:
            yield from flatten(k, actions, seen, via)
        # then_action etc
    else:
        yield a, via
    for k in ("then", "then_action", "on_success"):
        if isinstance(a.get(k), str) and a[k] in actions:
            yield from flatten(a[k], actions, seen, via)


def strip_state(v):
    if not isinstance(v, str): return None
    v = v.strip()
    if v.startswith("$state."): v = v[7:]
    elif v.startswith("$"): return None
    return v.split(".")[0].split("[")[0] or None


def op_kind(t):
    if t == "checkout": return "C"
    if t == "void_order": return "U"
    if t in CREATE: return "C"
    if t in UPSERT: return "CU"
    if t in TOGGLE_ITEM: return "CD"
    if t in UPDATE: return "U"
    if t in DELETE: return "D"
    return None


def caller_addressed(step):
    m = step.get("match")
    mv = step.get("match_value")
    s = json.dumps(m) if isinstance(m, dict) else json.dumps(mv)
    return "$context.caller_id" in (s or "")


def compound(step):
    return isinstance(step.get("match"), dict) and len(step["match"]) > 1


# ---- UI walk ----------------------------------------------------------------
ACTION_KEYS_RE = re.compile(r"(^action_id$|_action$|^submit$)")
HOST_RE = re.compile(r"\$context\.is_(owner|host)")


def node_gates(n):
    g = []
    for k in ("visible_when", "show", "visible_roles", "roles", "owner_only"):
        if k in n:
            g.append((k, n[k]))
    if "hidden_when" in n:
        g.append(("hidden_when", n["hidden_when"]))
    return g


def gate_is_host(gates):
    for k, v in gates:
        s = json.dumps(v)
        if k in ("visible_when", "show") and HOST_RE.search(s) and "||" in s:
            continue  # "$d.created_by == $context.caller_id || $context.is_host" = author OR host
        if k in ("visible_when", "show") and HOST_RE.search(s) and "!" not in s and " not " not in s:
            return "is_host" if "is_host" in s else "is_owner"
        if k in ("visible_roles", "roles") and "owner" in s:
            return "roles:owner"
        if k == "owner_only" and v is True:
            return "owner_only-node"
    return None


MODAL_GATE = {}
MODAL_OPENERS = {}
RENDERER_OWNER_PROPS = {  # component -> props the renderer only shows to is_owner
    "SlotBoard": {"free_action", "delete_action", "add_action", "booked_action"},
    "CommentThread": set(),
}


def walk_ui(node, path, gates, screen, out, surfaces, ast):
    if isinstance(node, list):
        for i, x in enumerate(node):
            walk_ui(x, path + [str(i)], gates, screen, out, surfaces, ast)
        return
    if not isinstance(node, dict): return
    my = gates + node_gates(node)
    t = node.get("type")
    if t == "Modal" and node.get("id") in MODAL_GATE and MODAL_GATE[node["id"]]:
        my = my + [("visible_when", "$context.is_host")]
    if isinstance(node.get("opens_modal"), str):
        MODAL_OPENERS.setdefault(node["opens_modal"], []).append(gate_is_host(my))
    for k, v in node.items():
        if ACTION_KEYS_RE.search(k) and isinstance(v, str):
            hg = gate_is_host(my)
            if t == "EditInline" or (t == "ReactionBar" and k == "toggle_action"):
                hg = "editmode:" + t
            if t == "SlotBoard" and k in RENDERER_OWNER_PROPS["SlotBoard"] and node.get("mode") != "book":
                hg = hg or "renderer:is_owner"
            out.append(dict(action=v, node=t, prop=k, screen=screen, host_gate=hg))
    if isinstance(node.get("screen"), str) and t not in (None,) :
        out.append(dict(action="__nav:" + node["screen"], node=t, prop="screen", screen=screen, host_gate=gate_is_host(my)))
    # row-level actions arrays [{action_id,...}]
    for k in ("actions", "items", "menu", "trailing"):
        v = node.get(k)
        if isinstance(v, list):
            for it in v:
                if isinstance(it, dict) and isinstance(it.get("action_id"), str) and "type" not in it:
                    hg = gate_is_host(my + node_gates(it))
                    out.append(dict(action=it["action_id"], node=(t or "?") + "." + k, prop="action_id", screen=screen, host_gate=hg))
    if t:
        ds = node.get("data_source") or node.get("source") or node.get("items_source")
        if isinstance(ds, str) and ds.startswith("$state."):
            surfaces.append(dict(node=t, ds=strip_state(ds), screen=screen, host_gate=gate_is_host(my), n=node))
        elif t in ("CollectionForm",) and node.get("collection"):
            surfaces.append(dict(node=t, ds=None, coll=node["collection"], screen=screen, host_gate=gate_is_host(my), n=node))
    for k, v in node.items():
        if isinstance(v, (dict, list)) and k not in ("actions",):
            walk_ui(v, path + [k], my, screen, out, surfaces, ast)


SURFACE_TYPES = {"List", "Checklist", "Agenda", "Poll", "SlotBoard", "Kanban", "Table", "CommentThread",
                 "PhotoGallery", "AvailabilityGrid", "SeatingChart", "Calendar", "Bracket", "StandingsTable",
                 "Leaderboard", "MediaRow", "Grid", "Accordion", "Timeline", "StatusFlow", "ChipGroup",
                 "Settlement", "Scoreboard", "Cart", "Matrix", "SpinWheel", "DefinitionList", "NextUp", "Map"}

PLATFORM_OWNED = {"Rsvp": "rsvp_answer/rsvp_set/rsvp_close (reserved events)",
                  "DatePoll": "date_poll_vote / date_poll_lock (host lock-in)",
                  "Guestbook": "guestbook_sign / owner delete via owner_collection_op",
                  "QABox": "qa_submit / owner answer+dismiss via owner_collection_op",
                  "Reviews": "review_submit / owner delete via owner_collection_op",
                  "Waitlist": "waitlist_join/leave / owner 'Done' via owner_collection_op",
                  "StickerWall": "guestbook_sign-family / sticker_remove",
                  "Currently": "currently_add (owner)",
                  "MediaCard": "currently_add (owner)",
                  "TicTacToe": "game_move", "ConnectFour": "game_move",
                  "OpenSign": "platform owner-gated open/closed write",
                  "SeatingChart": "claim_assign (host seats someone) when `claims` pointer is declared",
                  "AvailabilityGrid": "slot_lock (host lock-in); marks via mark_action/unmark_action",
                  "Poll": "poll_lock (host lock-in) when `poll` pointer declared; votes via action_id",
                  "NextUp": "reads agenda pointer; waitlist_join when used as queue",
                  "ContactCapture": "platform identity capture",
                  "FileInput": "request_upload_url", "PhotoGallery": "request_upload_url (uploads)",
                  "List(edit mode)": "rowsEditable add/delete/edit via owner_collection_op or update_owner_field — EditScope only",
                  "EditInline": "update_owner_field or action_id — EditScope (edit mode) ONLY"}

CONTRIB = re.compile(r"(pick|guess|predict|question|photo|pic|shot|signup|sign_up|signups|rsvp|bring|dish|vote|ballot|comment|entr(y|ies)|message|shout|highlight|memor|idea|suggest|song|request|bid|order|rating|review|log|answer|submission|wish|sticker|toast|story|stories|tip|rec(s|ommend)|confession|dare|truth|claim|offer|ride|seat|rider|driver|guest|attendee|player|roster|member|volunteer|helper|mark|avail|reaction|note|update|post|shopping|grocer|contribution|donation|pledge|expense|score|result|time|split|swap|receipt|tally|penalt|fine|star|chore_done|check|workout|run|session|attempt|line_item|lines|queue|booking|registrant|team|pair|match)", re.I)
HOSTDEC = re.compile(r"(schedule|block|stop|agenda|itinerar|option|slot|item|checklist|task|course|round|activity|activities|rule|shift|station|table|categor|prize|menu|leg|day|plan|kit|gear|route|lineup|setlist|track|challenge|milestone|step|goal|job|chore|reward|product|lot|listing|bucket|poll|stage|venue|place|spot|role|question_bank|quiz|clue|card|hole|lane|course|bracket|fixture|game|event|session_plan|timeline|faq|info|link|packing|need)", re.I)


def classify_content(key, fields):
    blob = key
    c = CONTRIB.search(key)
    h = HOSTDEC.search(key)
    if c and not h: return "contributed"
    if h and not c: return "host-decided"
    if c and h:
        # tie-break: field names that stamp a person
        f = " ".join(fields)
        if re.search(r"(caller|user_id|member|voter|name|posted_by|by\b|who)", f): return "contributed?"
        return "host-decided?"
    return "unknown"


def main():
    rows_part1 = []
    per_tpl = {}
    flags = collections.defaultdict(list)
    platform_seen = collections.defaultdict(set)
    for f in sorted(glob.glob(os.path.join(TPL, "*.json"))):
        d = json.load(open(f, encoding="utf-8"))
        slug = d["slug"]; ast = d["ast"]
        mark = ("HIDDEN" if slug in HIDDEN else "") + ("+UNROUTABLE" if slug in UNROUTABLE else "")
        actions = ast.get("actions") or {}
        state = ast.get("state") or {}
        local = ast.get("local") or {}
        schemas = ast.get("schemas") or {}
        derived = ast.get("derived_keys") or {}
        # key -> collection
        key2coll = {}
        for aname, a in actions.items():
            for st, _ in flatten(a, actions):
                if st.get("type") in ("collection_query", "collection_fetch") and st.get("collection"):
                    k = strip_state(st.get("target")) or st["collection"]
                    key2coll[k] = st["collection"]
        for c in schemas: key2coll.setdefault(c, c)
        coll2key = {}
        for k, c in key2coll.items(): coll2key.setdefault(c, k)

        def base_of(k, depth=0):
            if depth > 10 or k is None: return set()
            if k in derived and isinstance(derived[k], dict):
                dk = derived[k]
                out = set()
                for sk in ("source", "lookup_source"):
                    s = dk.get(sk)
                    if isinstance(s, str):
                        s2 = strip_state(s) or s
                        out |= base_of(s2, depth + 1)
                return out or {k}
            return {k}

        # UI triggers
        triggers = []; surfaces = []
        screens = ast.get("screens") or {}
        nav = ast.get("nav") or []
        nav_owner_screens = set()
        if isinstance(nav, list):
            for it in nav:
                if isinstance(it, dict) and "owner" in json.dumps(it.get("roles", "")):
                    nav_owner_screens.add(it.get("screen"))
        elif isinstance(nav, dict):
            for it in nav.get("items", []):
                if isinstance(it, dict) and "owner" in json.dumps(it.get("roles", "")):
                    nav_owner_screens.add(it.get("screen"))
        MODAL_GATE.clear(); MODAL_OPENERS.clear()
        if isinstance(screens, dict):
            for sname, s in screens.items():
                walk_ui(s, [sname], [], sname, [], [], ast)
            for mid, ops in MODAL_OPENERS.items():
                MODAL_GATE[mid] = bool(ops) and all(ops)
            for sname, s in screens.items():
                walk_ui(s, [sname], [], sname, triggers, surfaces, ast)
        # platform-owned components present
        blob = json.dumps(screens)
        for comp in PLATFORM_OWNED:
            if re.search(r'"type": "%s"' % re.escape(comp), blob):
                platform_seen[comp].add(slug)
        # screen host-gating: nav roles owner, or all navigate triggers host-gated
        nav_to = collections.defaultdict(list)
        for aname, a in actions.items():
            for st, _ in flatten(a, actions):
                if st.get("type") == "navigate" and st.get("screen"):
                    nav_to[st["screen"]].append(aname)
                if st.get("then_navigate"):
                    nav_to[st["then_navigate"]].append(aname)
        for tr in triggers:
            pass
        host_screens = set(nav_owner_screens)
        nav_items = nav if isinstance(nav, list) else (nav.get("items", []) if isinstance(nav, dict) else [])
        nav_screens_plain = {it.get("screen") for it in nav_items if isinstance(it, dict) and "owner" not in json.dumps(it.get("roles", ""))}
        # GREATEST fixpoint: assume every non-initial, non-plain-nav screen is host-only, then
        # un-gate any screen that has an opener trigger which is itself not host-gated.
        all_screens = set(screens) if isinstance(screens, dict) else set()
        cand = {x for x in all_screens if x != ast.get("initial_screen") and x not in nav_screens_plain} | set(nav_owner_screens)
        def trig_gated(t, cand):
            return bool(t["host_gate"]) or (t["screen"] in cand)
        changed = True
        while changed:
            changed = False
            for sname in sorted(cand):
                if sname in nav_owner_screens: continue
                openers = nav_to.get(sname, [])
                ts = [t for t in triggers if t["action"] in openers or t["action"] == "__nav:" + sname]
                if not ts or any(not trig_gated(t, cand - {sname}) for t in ts):
                    cand.discard(sname); changed = True
        host_screens = cand
        def door(sname, seen=()):
            if sname in nav_owner_screens: return {"roles:owner"}
            openers = nav_to.get(sname, [])
            out = set()
            for t in triggers:
                if (t["action"] in openers or t["action"] == "__nav:" + sname) and t["screen"] != sname:
                    if t["host_gate"]: out.add(t["host_gate"])
                    elif t["screen"] in host_screens and t["screen"] not in seen: out |= door(t["screen"], seen + (sname,))
            return out
        doors = {x: door(x) for x in host_screens}
        for t in triggers:
            if not t["host_gate"] and t["screen"] in host_screens:
                t["host_gate"] = "screen:" + t["screen"] + "[" + ",".join(sorted(doors[t["screen"]])) + "]"
        # propagate: action referenced by name inside another action inherits triggers
        trig_by_action = collections.defaultdict(list)
        for t in triggers: trig_by_action[t["action"]].append(t)
        system_refs = set()
        for k in ("on_mount",):
            v = ast.get(k)
            for x in (v if isinstance(v, list) else [v]):
                if isinstance(x, str): system_refs.add(x)
        sysblob = json.dumps({k: ast.get(k) for k in ("triggers", "scheduled_actions")})
        for aname in actions:
            if '"%s"' % aname in sysblob: system_refs.add(aname)

        tpl = dict(slug=slug, mark=mark, writes=[], surfaces={}, collection_forms=[])
        for aname, a in actions.items():
            if not isinstance(a, dict): continue
            rg = raw_gate(a); eg = effective_gate(a, actions, ast)
            trig = trig_by_action.get(aname, [])
            for st, via in flatten(a, actions):
                t = st.get("type"); k = op_kind(t)
                if not k: continue
                if t in ("checkout", "void_order"):
                    st = dict(st, target=st.get("record_to") or st.get("orders") or st.get("target"))
                if st.get("collection"):
                    coll = st["collection"]; key = coll2key.get(coll, coll); store = "collection"
                else:
                    tgt = st.get("target")
                    if isinstance(tgt, str) and tgt.startswith("$local."): continue
                    key = strip_state(tgt) if tgt else None
                    if key is None or key in local: continue
                    coll = key2coll.get(key); store = "collection" if coll else "state"
                    if isinstance(state.get(key), list) or isinstance(state.get(key), dict) and False:
                        pass
                is_array = store == "collection" or isinstance(state.get(key), list) or t.startswith("array_")
                w = dict(action=aname, via=list(via), type=t, kind=k, key=key, coll=coll, store=store,
                         is_array=is_array, raw_gate=rg, eff_gate=eg,
                         own_only=st.get("own_only") is True, own_field=st.get("own_field"),
                         top_own_only=a.get("own_only") is True,
                         caller_addr=caller_addressed(st), compound=compound(st),
                         triggers=[(x["node"], x["prop"], x["screen"], x["host_gate"]) for x in trig],
                         system=aname in system_refs, step=st)
                tpl["writes"].append(w)
        # surfaces
        surf_keys = collections.defaultdict(list)
        for s in surfaces:
            if s["node"] == "CollectionForm":
                tpl["collection_forms"].append(s)
                continue
            if s["node"] not in SURFACE_TYPES: continue
            for b in base_of(s["ds"]):
                if b in derived: continue
                if not (isinstance(state.get(b), list) or b in key2coll): continue
                surf_keys[b].append((s["node"], s["screen"], s["host_gate"]))
        for ptr in ("claims", "agenda", "poll", "memories", "epochs"):
            p = ast.get(ptr)
            if isinstance(p, dict):
                for sk in ("source", "votes"):
                    if isinstance(p.get(sk), str):
                        surf_keys[strip_state(p[sk]) or p[sk]].append(("ptr:" + ptr, None, None))
                via = p.get("via")
                if isinstance(via, dict) and isinstance(via.get("source"), str):
                    surf_keys[via["source"]].append(("ptr:claims.via", None, None))
        for key, nodes in surf_keys.items():
            coll = key2coll.get(key)
            fields = list((schemas.get(coll or key) or {}).get("fields", {}).keys()) if isinstance(schemas.get(coll or key), dict) else []
            if not fields and isinstance(state.get(key), list) and state[key] and isinstance(state[key][0], dict):
                fields = list(state[key][0].keys())
            seeded = len(state.get(key) or []) if isinstance(state.get(key), list) else 0
            ws = [w for w in tpl["writes"] if w["key"] == key or (coll and w["coll"] == coll)]
            lv = {"L1guest": set(), "L1member": set(), "L2host": set(), "L3edit": set(), "orphan": set()}
            for w in ws:
                ks = set(w["kind"])
                ui_host = w["triggers"] and all(tr[3] for tr in w["triggers"])
                if w["triggers"] and all((tr[3] or "").startswith("editmode") for tr in w["triggers"]):
                    lv["L3edit"] |= ks
                elif w["eff_gate"] in ("guest", "guest(repair)") and not ui_host:
                    lv["L1guest"] |= ks
                elif w["eff_gate"] in ("owner", "host", "roles:owner") or (ui_host):
                    lv["L2host"] |= ks
                elif not w["triggers"]:
                    lv["orphan"] |= ks
                else:
                    lv["L1member"] |= ks
            tpl["surfaces"][key] = dict(nodes=nodes, coll=coll, fields=fields, seeded=seeded,
                                        content=classify_content(key + (" " + coll if coll else ""), fields),
                                        levels={k: "".join(sorted(v, key="CUD".index)) for k, v in lv.items()},
                                        writes=ws)
        per_tpl[slug] = tpl

        # ---- flags ----
        from curated import CURATED
        G_GUEST = ("guest", "guest(repair)")
        G_HOST = ("owner", "host")
        for key, s in tpl["surfaces"].items():
            L = s["levels"]
            cls = CURATED.get((slug, key))
            if cls is None:
                cls = {"contributed": "C", "contributed?": "C", "host-decided": "H", "host-decided?": "H"}.get(s["content"], "?")
                s["content_src"] = "heuristic"
            else:
                s["content_src"] = "curated"
            s["cls"] = cls
            if cls == "X": continue
            if cls == "C" and "C" not in L["L1guest"]:
                sub = "member-only create (link guests refused)" if "C" in L["L1member"] else ("host-only create" if "C" in L["L2host"] else "no on-page create at all")
                flags["a"].append((slug, mark, key, sub, {k: v for k, v in L.items() if v}, sorted(set(n[0] for n in s["nodes"])), s["content_src"]))
            if cls == "H":
                anyw = "".join(v for k, v in L.items() if k != "L3edit")
                if not anyw:
                    flags["b"].append((slug, mark, key, "no on-page write by anyone (seeded %d rows)" % s["seeded"], sorted(set(n[0] for n in s["nodes"])), s["content_src"]))
                elif not L["L2host"] and not L["orphan"]:
                    flags["b_guest_only"].append((slug, mark, key, "only guest/member-level writes, no host-level control", {k: v for k, v in L.items() if v}, s["content_src"]))
                elif "C" not in (L["L2host"] + L["L1guest"] + L["L1member"]):
                    flags["b_no_create"].append((slug, mark, key, "on-page writes %s but no add-row (seeded %d)" % (L["L2host"] + "/" + L["L1guest"] + L["L1member"], s["seeded"]), {k: v for k, v in L.items() if v}, s["content_src"]))
            others_write = ("C" in L["L1guest"]) or ("C" in L["L1member"])
            for w in s["writes"]:
                ui_host = w["triggers"] and all(t[3] for t in w["triggers"])
                if w["kind"] not in ("U", "D", "CD") or w["eff_gate"] in G_HOST or ui_host or not w["is_array"]:
                    continue
                if w["own_only"] or not others_write:
                    continue
                tag = "self-addressed(match on caller)" if w["caller_addr"] else ("CAS claim (compound match)" if w["compound"] else None)
                communal = w["type"] in ("array_increment_field", "array_decrement_field", "collection_increment_field", "collection_decrement_field", "array_toggle_field", "collection_toggle_field")
                who = "guest" if w["eff_gate"] in G_GUEST else ("participant" if w["eff_gate"] == "participant" else "member-only")
                bucket = "c_ok" if tag else ("c_communal" if communal else "c")
                flags[bucket].append(dict(slug=slug, mark=mark, action=w["action"], type=w["type"], key=key, cls=cls, who=who, gate=w["eff_gate"], raw=w["raw_gate"], tag=tag,
                                          step=json.dumps(w["step"], ensure_ascii=False)[:260], triggers=w["triggers"]))
        seen_d = set()
        for w in tpl["writes"]:
            host_ui = bool(w["triggers"]) and all(t[3] for t in w["triggers"])
            guest_ui = any(not t[3] for t in w["triggers"])
            if w["raw_gate"].endswith("(hoisted)") and (slug, w["action"]) not in [tuple(x[:2]) for x in flags["step_level_gate_hoisted"]]:
                flags["step_level_gate_hoisted"].append((slug, w["action"], w["raw_gate"]))
            if not w["triggers"] and not w["system"] and (slug, w["action"]) not in [tuple(x[:2]) for x in flags["orphan_write_action"]]:
                flags["orphan_write_action"].append((slug, w["action"], w["type"], w["key"], w["eff_gate"]))
            if w["action"] in seen_d: continue
            rec = dict(slug=slug, mark=mark, action=w["action"], type=w["type"], key=w["key"], gate=w["eff_gate"], raw=w["raw_gate"], own_only=w["own_only"],
                       triggers=w["triggers"], step=json.dumps(w["step"], ensure_ascii=False)[:220], is_array=w["is_array"])
            if w["eff_gate"] in ("ungated", "guest(repair)", "guest", "participant") and host_ui:
                seen_d.add(w["action"])
                flags["d1_host_ui_open_action" + ("_ownonly" if w["own_only"] else "")].append(rec)
            elif w["eff_gate"] == "ungated" and guest_ui:
                seen_d.add(w["action"])
                flags["d2_open_ui_members_only_action"].append(rec)
            elif w["eff_gate"] == "host" and host_ui and all(("is_owner" in (t[3] or "")) and "is_host" not in (t[3] or "") for t in w["triggers"]):
                seen_d.add(w["action"]); flags["d3_host_action_owner_ui"].append(rec)
            elif w["eff_gate"] == "owner" and any("is_host" in (t[3] or "") or "roles:owner" in (t[3] or "") for t in w["triggers"]):
                seen_d.add(w["action"]); flags["d3_owner_action_host_ui"].append(rec)
            elif w["eff_gate"] in G_HOST and guest_ui:
                seen_d.add(w["action"]); flags["d4_gated_action_ungated_ui"].append(rec)
        for cf in tpl["collection_forms"]:
            if not cf["n"].get("submit_action"):
                flags["macro_wired_collectionform"].append((slug, cf["coll"], cf["host_gate"]))

    out = dict(flags={k: v for k, v in flags.items()}, platform_seen={k: sorted(v) for k, v in platform_seen.items()})
    # part1 table
    p1 = collections.Counter()
    for slug, tpl in per_tpl.items():
        for w in tpl["writes"]:
            p1[(w["eff_gate"], w["kind"], "own_only" if w["own_only"] else "-")] += 1
    json.dump(dict(out=out, per_tpl={s: dict(mark=t["mark"], surfaces={k: {kk: vv for kk, vv in v.items() if kk != "writes"} for k, v in t["surfaces"].items()},
                                             writes=[{kk: vv for kk, vv in w.items() if kk != "step"} for w in t["writes"]],
                                             collection_forms=[{"coll": c["coll"], "host_gate": c["host_gate"]} for c in t["collection_forms"]]) for s, t in per_tpl.items()},
                   part1=[[list(k), v] for k, v in sorted(p1.items())]),
              open(os.path.join(os.path.dirname(__file__), "crud_scan.json"), "w", encoding="utf-8"), indent=1, ensure_ascii=False, default=str)
    print("templates", len(per_tpl))
    print("PART1 counts (eff_gate, kind, own_only):")
    for k, v in sorted(p1.items()): print("  ", k, v)
    for k, v in flags.items(): print("FLAG", k, len(v))


if __name__ == "__main__":
    main()
