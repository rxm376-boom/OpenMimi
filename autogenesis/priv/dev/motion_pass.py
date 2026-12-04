#!/usr/bin/env python3
"""Assign `motion` across the WHOLE corpus. Run after any authoring tranche.

Why this is not in `author_motifs_N.py`: fall-versus-float is only judgeable by
seeing every entry at once. Spread across five authoring scripts it drifted
badly — tranche 2 declared motion on 3 of 8 and the three tranches after it
declared 4 between them, so 41 of 50 motifs did nothing while `theme.motion`
defaults to ON. The toggle was a control that, for most events, moved nothing.

THE RULE, and it is the one the sprite sheet actually supports: **an OBJECT
drifts; a TEXTURE or a LANDSCAPE does not.** Forty-two of fifty figures read as
one thing you could watch cross the page. The eight that do not are listed
below with the reason, and they opt out EXPLICITLY — `"motion": "none"` — so the
bank can require every entry to have made the choice.

And fall is reserved for things that actually fall. An object that does not fall
drifting downward reads as dropping, which on an invite is the wrong register;
the same object drifting up reads as buoyant. So everything else floats.
"""
import json, os, sys, collections

MOTIFS = sys.argv[1] if len(sys.argv) > 1 else "real/priv/motifs"

# Already tuned, and left alone.
KEEP = {"bloom-scatter", "dice-roll", "snow-fall", "star-drift", "lantern-string",
        "balloon-cluster", "wing-arc", "note-staff", "puzzle-piece"}

# A texture or a landscape. Not a thing that can cross a page.
NONE = {
    "confetti-fall": "the figure is a RING OF DASHES - a falling scatter of scatters is noise",
    "grid-plot":     "a grid of marks is a texture, not a thing",
    "lane-dash":     "a line with two dots on it is not an object",
    "terrazzo-chip": "an arch with chips in it is a shape, not a thing",
    "topo-ridge":    "a landscape. A mountain does not drift past you",
    "tide-rule":     "a sun over water is a scene, and the water would drift with it",
    "calm-arc":      "arcs over a dot: a sunrise, which is a scene",
    "stage-curtain": "a proscenium is a place you look through, not an object",
}

LIGHT = ["paw-step", "seed-row", "brush-daub", "glass-clink", "cup-steam",
         "grill-smoke", "candle-glow", "fish-leap", "surf-curl", "level-meter"]
MEDIUM = ["aperture-blades", "boarding-pass", "bolt-fix", "bottle-pour",
          "chess-file", "climb-hold", "cone-scoop", "court-net", "desk-lamp",
          "finish-check", "mic-stand", "pad-press", "page-turn", "parcel-tie",
          "pennant-row", "placard-raise", "reel-frame", "sail-tack",
          "vinyl-spin", "yarn-loop"]
# Heavy things move slowly and there are fewer of them, because four drifting
# locomotives is a joke and one is a motif.
HEAVY = ["pan-simmer", "spoke-wheel", "train-track"]

PLAN = {}
for i in LIGHT:
    PLAN[i] = {"effect": "float", "seconds": 30, "count": 4}
for i in MEDIUM:
    PLAN[i] = {"effect": "float", "seconds": 34, "count": 3}
for i in HEAVY:
    PLAN[i] = {"effect": "float", "seconds": 42, "count": 2}

changed, kept, opted = 0, 0, 0
ids = sorted(f[:-5] for f in os.listdir(MOTIFS) if f.endswith(".json"))
covered = set(PLAN) | set(NONE) | KEEP
missing = [i for i in ids if i not in covered]
extra = [i for i in covered if i not in ids]
if missing or extra:
    raise SystemExit(f"the plan does not cover the corpus — missing {missing}, unknown {extra}")

for id in ids:
    p = os.path.join(MOTIFS, id + ".json")
    with open(p, encoding="utf-8") as f:
        d = json.load(f)

    if id in NONE:
        motion, opted = "none", opted + 1
    elif id in PLAN:
        motion, changed = PLAN[id], changed + 1
    else:
        motion, kept = d.get("motion"), kept + 1
        if motion is None:
            raise SystemExit(f"{id} is in KEEP and has no motion to keep")

    # Rebuilt so `motion` sits where the authoring helper puts it, right after
    # the id, rather than wherever a dict update would land it.
    out = {"id": d["id"], "motion": motion}
    out.update({k: v for k, v in d.items() if k not in ("id", "motion")})

    with open(p, "w", encoding="utf-8", newline="") as f:
        json.dump(out, f, indent=2, ensure_ascii=False)
        f.write("\n")

print(f"{len(ids)} entries: {changed} assigned, {kept} kept as authored, {opted} opted out")
kinds = collections.Counter()
for id in ids:
    m = json.load(open(os.path.join(MOTIFS, id + ".json")))["motion"]
    kinds[m if isinstance(m, str) else m["effect"]] += 1
print("  " + ", ".join(f"{k}: {v}" for k, v in sorted(kinds.items())))
