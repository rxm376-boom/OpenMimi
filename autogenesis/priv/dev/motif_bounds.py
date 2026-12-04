"""MEDIA-AUDIT V2 (Sep 28 2026) - write each bank drawing's drawn bounds.

A figure is drawn inside a roomy box, and the banner used to fit the box, so a
wide drawing sat small in its band. `Motif.hero_figures/2` composes from a
layer's `fit` (its drawn bounds) when it has one. This measures them with
resvg's own `--query-all` - the renderer that draws the share card - for the
`figure` and `figure_wide` layer of every file in priv/motifs, and writes them
in. `Autogenesis.Motif.Bounds` does the same for a drawing the model makes.

Run from the repo root after adding or redrawing a bank entry:

    python priv/dev/motif_bounds.py [path-to-resvg]

Only the `fit` keys change what a file means. A file is rewritten as
json.dumps(indent=2), which is how all but three were already laid out (those
three had one-line tag lists, which it spreads over lines).
"""
import glob
import json
import os
import subprocess
import sys
import tempfile

RESVG = sys.argv[1] if len(sys.argv) > 1 else "resvg"


def measure(svg, w, h):
    doc = (
        '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" viewBox="0 0 %s %s">'
        '<g id="mimi-fig">%s</g></svg>' % (w, h, w, h, svg)
    )
    fd, path = tempfile.mkstemp(suffix=".svg")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(doc)
    try:
        out = subprocess.run([RESVG, "--query-all", path], capture_output=True, text=True).stdout
    finally:
        os.remove(path)
    for line in out.splitlines():
        parts = line.strip().split(",")
        if len(parts) == 5 and parts[0] == "mimi-fig":
            x, y, fw, fh = (round(float(p), 2) for p in parts[1:])
            if fw > 1 and fh > 1:
                return {"x": x, "y": y, "w": fw, "h": fh}
    return None


changed = 0
for path in sorted(glob.glob(os.path.join("priv", "motifs", "*.json"))):
    raw = open(path, encoding="utf-8", newline="").read()
    crlf = "\r\n" in raw
    data = json.loads(raw)
    touched = False
    for layer in data.get("layers", []):
        if layer.get("role") in ("figure", "figure_wide"):
            fit = measure(layer["svg"], layer["box"]["w"], layer["box"]["h"])
            if fit and layer.get("fit") != fit:
                layer["fit"] = fit
                touched = True
    if touched:
        out = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
        if crlf:
            out = out.replace("\n", "\r\n")
        open(path, "w", encoding="utf-8", newline="").write(out)
        changed += 1
        print("fit", os.path.basename(path))
print("%d file(s) updated" % changed)
