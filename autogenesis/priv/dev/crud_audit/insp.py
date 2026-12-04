import json, sys, os
T = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'templates'))
GK = ("visible_when", "hidden_when", "show", "visible_roles", "roles", "own_only", "opens_modal", "id")


def walk(n, chain, hits, name):
    if isinstance(n, list):
        for x in n: walk(x, chain, hits, name)
        return
    if not isinstance(n, dict): return
    me = {k: n[k] for k in GK if k in n}
    me["type"] = n.get("type")
    c = chain + [me]
    for k, v in n.items():
        if v == name and k != "id":
            hits.append((k, c))
    for k, v in n.items():
        if isinstance(v, (dict, list)): walk(v, c, hits, name)


slug = sys.argv[1]
ast = json.load(open(os.path.join(T, slug + ".json"), encoding="utf-8"))["ast"]
for name in sys.argv[2:]:
    print("=== ", slug, name)
    if name in (ast.get("actions") or {}):
        print("ACTION:", json.dumps(ast["actions"][name], ensure_ascii=False)[:600])
    hits = []
    walk(ast.get("screens"), [], hits, name)
    walk(ast.get("nav"), [{"type": "NAV"}], hits, name)
    for k, c in hits:
        print("  via", k, " <- ", " > ".join(json.dumps({kk: vv for kk, vv in x.items() if vv is not None}, ensure_ascii=False) for x in c if len(x) > 1 or x.get("type") in ("Modal", "NAV")))
    if name in (ast.get("state") or {}):
        print("STATE:", json.dumps(ast["state"][name], ensure_ascii=False)[:500])
