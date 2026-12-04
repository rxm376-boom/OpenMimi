import json, collections, os
d = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "crud_scan.json"), encoding="utf-8"))
F = d["out"]["flags"]
P = d["per_tpl"]


def split(rows, key=lambda x: x[1] if isinstance(x, (list, tuple)) else x["mark"]):
    ev = [r for r in rows if not key(r)]
    hd = [r for r in rows if key(r)]
    return len(ev), len(hd)


def uniq_actions(rows):
    seen = {}
    for r in rows:
        seen.setdefault((r["slug"], r["action"]), r)
    return list(seen.values())


# b_create_only / b_no_delete derived here
bco = []
for s, t in P.items():
    for k, v in t["surfaces"].items():
        if v.get("cls") != "H": continue
        L = v["levels"]
        onpage = L["L2host"] + L["L1guest"] + L["L1member"]
        if "C" in onpage and "U" not in onpage and "D" not in onpage:
            bco.append((s, t["mark"], k, {a: b for a, b in L.items() if b}, v["seeded"]))

out = {}
out["a_contrib_no_guest_create"] = split(F.get("a", []))
out["a_by_sub"] = collections.Counter((x[3], "hidden" if x[1] else "event") for x in F["a"])
out["b_no_onpage_write"] = split(F.get("b", []))
out["b_only_guest_level_writes"] = split(F.get("b_guest_only", []))
out["b_no_add_row"] = split(F.get("b_no_create", []))
out["b_host_create_only_no_UD"] = split(bco)
c = uniq_actions(F["c"])
out["c_unguarded_UD_actions"] = split(c)
out["c_by_who"] = collections.Counter((x["who"], "hidden" if x["mark"] else "event") for x in c)
out["c_communal_counters_toggles"] = split(uniq_actions(F["c_communal"]))
out["c_ok_selfaddressed_or_CAS"] = split(uniq_actions(F["c_ok"]))
out["d1_host_ui_but_open_action(editmode EditInline)"] = split(F.get("d1_host_ui_open_action", []))
out["d2_open_ui_members_only(link guests refused)"] = split(F.get("d2_open_ui_members_only_action", []))
out["d3_owner_only_behind_is_host_or_nav_owner_door"] = split(F.get("d3_owner_action_host_ui", []))
out["d3_host_only_behind_is_owner"] = split(F.get("d3_host_action_owner_ui", []))
out["d4_owner_only_on_ungated_ui"] = split(F.get("d4_gated_action_ungated_ui", []))
for k, v in out.items():
    print(k, dict(v) if isinstance(v, collections.Counter) else v)
print("\nb_host_create_only:")
for r in bco: print("  ", r)
