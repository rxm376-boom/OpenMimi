#!/usr/bin/env python3
"""Bank tranche 3. 16 -> 24.

Same rules as tranche 2's header, all of them paid for by a render:
figure AND figure_wide on every entry (the picker's geometry and the hero's);
`ink` for lines and never for filled shapes; the card shows y 24..76 of the
100-box and a bold hero shows x 67..233 of the 300-wide one; and a figure only
declares `motion` if it reads as ONE OBJECT alone at sprite size.

Two things this tranche adds to the method:

  * KEYWORDS ARE CHECKED AGAINST THE WHOLE CORPUS BEFORE AUTHORING, not after.
    A keyword claimed twice is a coin flip between two motifs, and tranche 2
    shipped one (`study`) that had to be taken back out.
  * THE LANGUAGE SPLIT IS WATCHED. `Bank.varied/3` walks by language, so the
    corpus wants both halves stocked. Tranche 2 left it 10 geometric to 6
    organic; this one is 2 to 6, which brings it level at 12 and 12.
"""
import json, os, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "bank3"
os.makedirs(OUT, exist_ok=True)


def M(id, variant, panel, archetypes, keywords, language, ground, box=(120, 120),
      figure=None, wide=None, gw=0.9, motion=None):
    layers = [{"role": "ground", "kind": "tile",
               "box": {"w": box[0], "h": box[1]}, "weight": gw, "svg": ground}]
    if figure:
        layers.append({"role": "figure", "kind": "scale", "box": {"w": 100, "h": 100},
                       "weight": 1.0, "anchor": "center", "svg": figure})
    if wide:
        layers.append({"role": "figure_wide", "kind": "scale", "box": {"w": 300, "h": 100},
                       "weight": 1.0, "anchor": "center", "svg": wide})
    out = {"id": id}
    if motion:
        out["motion"] = motion
    out.update({"variant": variant, "card": {"panel": panel},
                "tags": {"archetypes": archetypes, "keywords": keywords, "language": language},
                "layers": layers})
    return out


BANK = []

# ── grill-smoke ─ bbq, cookout ───────────────────────────────────────────────
BANK.append(M(
    "grill-smoke", "subject", "band",
    ["gathering", "day_of"],
    ["bbq", "cookout", "grill", "barbecue", "roast", "smoke", "ribs", "backyard"],
    "organic",
    ground=(
        '<g>'
        '<path d="M20 34 C 26 26, 14 20, 20 12" fill="none" stroke="ink" stroke-opacity="0.2" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M32 36 C 38 28, 26 22, 32 14" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M80 78 C 86 70, 74 64, 80 56" fill="none" stroke="accent2" stroke-opacity="0.26" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M92 76 C 98 68, 86 62, 92 54" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.8" stroke-linecap="round"/>'
        '<ellipse cx="58" cy="62" rx="9" ry="4" fill="accent" fill-opacity="0.22"/>'
        '<ellipse cx="14" cy="92" rx="8" ry="3.6" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    # A flame: one object, and the shape survives being small.
    figure=(
        '<g>'
        '<path d="M50 24 C 62 38, 70 44, 70 55 C 70 68, 61 76, 50 76 C 39 76, 30 68, 30 55 C 30 44, 38 38, 50 24 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M50 40 C 57 50, 60 54, 60 60 C 60 68, 55 72, 50 72 C 45 72, 40 68, 40 60 C 40 54, 43 50, 50 40 Z" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) scale(0.8)">'
        '<path d="M0 -26 C 12 -12, 20 -6, 20 5 C 20 18, 11 26, 0 26 C -11 26, -20 18, -20 5 C -20 -6, -12 -12, 0 -26 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M0 -10 C 7 0, 10 4, 10 10 C 10 18, 5 22, 0 22 C -5 22, -10 18, -10 10 C -10 4, -7 0, 0 -10 Z" fill="accent2" fill-opacity="0.95"/></g>'
        '<g transform="translate(100,56) scale(0.46)">'
        '<path d="M0 -26 C 12 -12, 20 -6, 20 5 C 20 18, 11 26, 0 26 C -11 26, -20 18, -20 5 C -20 -6, -12 -12, 0 -26 Z" fill="accent" fill-opacity="0.55"/></g>'
        '<g transform="translate(202,58) scale(0.4)">'
        '<path d="M0 -26 C 12 -12, 20 -6, 20 5 C 20 18, 11 26, 0 26 C -11 26, -20 18, -20 5 C -20 -6, -12 -12, 0 -26 Z" fill="accent2" fill-opacity="0.5"/></g>'
        '<path d="M74 34 C 80 26, 68 20, 74 12" fill="none" stroke="ink" stroke-opacity="0.2" stroke-width="2" stroke-linecap="round"/>'
        '<path d="M226 34 C 232 26, 220 20, 226 12" fill="none" stroke="ink" stroke-opacity="0.18" stroke-width="2" stroke-linecap="round"/>'
        '</g>'
    ),
))

# ── cup-steam ─ coffee, catch-up ─────────────────────────────────────────────
BANK.append(M(
    "cup-steam", "subject", "band",
    ["gathering", "series"],
    ["coffee", "cafe", "catch-up", "morning", "breakfast", "latte", "pastry"],
    "organic",
    ground=(
        '<g>'
        '<circle cx="26" cy="28" r="9" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2"/>'
        '<circle cx="26" cy="28" r="4" fill="accent" fill-opacity="0.18"/>'
        '<circle cx="84" cy="66" r="8" fill="none" stroke="accent2" stroke-opacity="0.26" stroke-width="2"/>'
        '<circle cx="52" cy="94" r="7" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.8"/>'
        '<path d="M96 20 C 101 14, 92 10, 97 4" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.6" stroke-linecap="round"/>'
        '<path d="M10 66 C 15 60, 6 56, 11 50" fill="none" stroke="accent2" stroke-opacity="0.2" stroke-width="1.6" stroke-linecap="round"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<path d="M43 38 C 48 32, 39 29, 44 24" fill="none" stroke="ink" stroke-opacity="0.32" stroke-width="2.6" stroke-linecap="round"/>'
        '<path d="M57 38 C 62 32, 53 29, 58 24" fill="none" stroke="ink" stroke-opacity="0.22" stroke-width="2.6" stroke-linecap="round"/>'
        '<path d="M29 44 L71 44 L66 68 C 65 73, 59 76, 50 76 C 41 76, 35 73, 34 68 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M34 49 L66 49 L63 66 C 62 69, 57 71, 50 71 C 43 71, 38 69, 37 66 Z" fill="surface"/>'
        '<ellipse cx="50" cy="50" rx="14" ry="3.6" fill="accent2" fill-opacity="0.9"/>'
        '<path d="M71 49 C 80 49, 80 62, 71 62" fill="none" stroke="accent" stroke-opacity="0.85" stroke-width="4" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,52) scale(0.78)">'
        '<path d="M-8 -26 C -3 -32, -12 -36, -7 -42" fill="none" stroke="ink" stroke-opacity="0.3" stroke-width="3" stroke-linecap="round"/>'
        '<path d="M7 -26 C 12 -32, 3 -36, 8 -42" fill="none" stroke="ink" stroke-opacity="0.22" stroke-width="3" stroke-linecap="round"/>'
        '<path d="M-22 -14 L22 -14 L17 16 C 16 22, 10 26, 0 26 C -10 26, -16 22, -17 16 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M-17 -8 L17 -8 L14 13 C 13 17, 8 20, 0 20 C -8 20, -13 17, -14 13 Z" fill="surface"/>'
        '<ellipse cx="0" cy="-7" rx="15" ry="4" fill="accent2" fill-opacity="0.9"/>'
        '<path d="M22 -8 C 32 -8, 32 8, 22 8" fill="none" stroke="accent" stroke-opacity="0.85" stroke-width="4.4" stroke-linecap="round"/></g>'
        '<circle cx="96" cy="56" r="13" fill="none" stroke="accent2" stroke-opacity="0.45" stroke-width="3"/>'
        '<circle cx="206" cy="52" r="11" fill="none" stroke="accent" stroke-opacity="0.4" stroke-width="3"/>'
        '</g>'
    ),
))

# ── brush-daub ─ craft, class, making ────────────────────────────────────────
BANK.append(M(
    "brush-daub", "subject", "band",
    ["gathering", "series", "log"],
    ["craft", "workshop", "pottery", "painting", "class", "making", "art", "museum"],
    "organic",
    ground=(
        '<g>'
        '<path d="M16 24 C 26 18, 38 22, 44 30" fill="none" stroke="accent" stroke-opacity="0.3" stroke-width="4" stroke-linecap="round"/>'
        '<path d="M70 58 C 80 52, 92 56, 98 64" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="4" stroke-linecap="round"/>'
        '<path d="M28 84 C 38 78, 50 82, 56 90" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="4" stroke-linecap="round"/>'
        '<circle cx="92" cy="20" r="4" fill="accent2" fill-opacity="0.26"/>'
        '<circle cx="12" cy="62" r="3.4" fill="accent" fill-opacity="0.22"/>'
        '</g>'
    ),
    figure=(
        '<g transform="rotate(-16 50 50)">'
        '<rect x="45" y="26" width="10" height="24" rx="4" fill="accent2" fill-opacity="0.9"/>'
        '<rect x="42" y="48" width="16" height="8" rx="3" fill="ink" fill-opacity="0.35"/>'
        '<path d="M42 56 C 42 66, 46 76, 50 76 C 54 76, 58 66, 58 56 Z" fill="accent" fill-opacity="0.9"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<path d="M74 62 C 96 44, 128 44, 146 56" fill="none" stroke="accent2" stroke-opacity="0.55" stroke-width="7" stroke-linecap="round"/>'
        '<path d="M156 58 C 178 44, 206 46, 226 58" fill="none" stroke="accent" stroke-opacity="0.4" stroke-width="7" stroke-linecap="round"/>'
        '<g transform="translate(150,46) rotate(-16) scale(0.8)">'
        '<rect x="-5" y="-30" width="10" height="26" rx="4" fill="accent2" fill-opacity="0.9"/>'
        '<rect x="-8" y="-6" width="16" height="8" rx="3" fill="ink" fill-opacity="0.35"/>'
        '<path d="M-8 2 C -8 14, -4 26, 0 26 C 4 26, 8 14, 8 2 Z" fill="accent" fill-opacity="0.9"/></g>'
        '</g>'
    ),
))

# ── calm-arc ─ yoga, wellness ────────────────────────────────────────────────
BANK.append(M(
    "calm-arc", "subject", "band",
    ["series", "day_of", "log"],
    ["yoga", "wellness", "meditation", "spa", "stretch", "breathe", "mindfulness", "reset"],
    "organic",
    ground=(
        '<g>'
        '<path d="M8 30 C 24 18, 44 18, 60 30" fill="none" stroke="accent" stroke-opacity="0.24" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M14 38 C 27 29, 41 29, 54 38" fill="none" stroke="accent" stroke-opacity="0.16" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M62 82 C 78 70, 98 70, 114 82" fill="none" stroke="accent2" stroke-opacity="0.24" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M68 90 C 81 81, 95 81, 108 90" fill="none" stroke="accent2" stroke-opacity="0.15" stroke-width="1.8" stroke-linecap="round"/>'
        '<circle cx="88" cy="30" r="3.2" fill="accent" fill-opacity="0.22"/>'
        '<circle cx="30" cy="72" r="2.8" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    # Nested arcs over a disc: a rising breath, and it holds as one mark.
    figure=(
        '<g>'
        '<circle cx="50" cy="62" r="12" fill="accent" fill-opacity="0.85"/>'
        '<path d="M22 56 C 30 38, 70 38, 78 56" fill="none" stroke="accent" stroke-opacity="0.7" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M28 44 C 36 28, 64 28, 72 44" fill="none" stroke="accent2" stroke-opacity="0.9" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M36 32 C 42 22, 58 22, 64 32" fill="none" stroke="accent2" stroke-opacity="0.5" stroke-width="4.4" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,54) scale(0.86)">'
        '<circle cx="0" cy="12" r="12" fill="accent" fill-opacity="0.85"/>'
        '<path d="M-28 6 C -20 -12, 20 -12, 28 6" fill="none" stroke="accent" stroke-opacity="0.7" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M-22 -6 C -14 -22, 14 -22, 22 -6" fill="none" stroke="accent2" stroke-opacity="0.9" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M-14 -18 C -8 -28, 8 -28, 14 -18" fill="none" stroke="accent2" stroke-opacity="0.5" stroke-width="4.4" stroke-linecap="round"/></g>'
        '<path d="M72 60 C 86 48, 104 48, 118 60" fill="none" stroke="accent" stroke-opacity="0.32" stroke-width="4" stroke-linecap="round"/>'
        '<path d="M182 60 C 196 48, 214 48, 228 60" fill="none" stroke="accent2" stroke-opacity="0.3" stroke-width="4" stroke-linecap="round"/>'
        '</g>'
    ),
))

# ── paw-step ─ dogs, pets ────────────────────────────────────────────────────
BANK.append(M(
    "paw-step", "subject", "band",
    ["series", "log", "day_of"],
    ["dog", "pets", "puppy", "walk", "cat", "animal", "vet", "kennel"],
    "organic",
    ground=(
        '<g>'
        '<g transform="translate(24,26) scale(0.34)">'
        '<ellipse cx="0" cy="10" rx="17" ry="14" fill="accent" fill-opacity="0.26"/>'
        '<circle cx="-16" cy="-10" r="6.5" fill="accent" fill-opacity="0.26"/><circle cx="-6" cy="-18" r="6.5" fill="accent" fill-opacity="0.26"/>'
        '<circle cx="6" cy="-18" r="6.5" fill="accent" fill-opacity="0.26"/><circle cx="16" cy="-10" r="6.5" fill="accent" fill-opacity="0.26"/></g>'
        '<g transform="translate(78,62) scale(0.3) rotate(18)">'
        '<ellipse cx="0" cy="10" rx="17" ry="14" fill="accent2" fill-opacity="0.28"/>'
        '<circle cx="-16" cy="-10" r="6.5" fill="accent2" fill-opacity="0.28"/><circle cx="-6" cy="-18" r="6.5" fill="accent2" fill-opacity="0.28"/>'
        '<circle cx="6" cy="-18" r="6.5" fill="accent2" fill-opacity="0.28"/><circle cx="16" cy="-10" r="6.5" fill="accent2" fill-opacity="0.28"/></g>'
        '<g transform="translate(44,94) scale(0.26) rotate(-12)">'
        '<ellipse cx="0" cy="10" rx="17" ry="14" fill="ink" fill-opacity="0.14"/>'
        '<circle cx="-16" cy="-10" r="6.5" fill="ink" fill-opacity="0.14"/><circle cx="-6" cy="-18" r="6.5" fill="ink" fill-opacity="0.14"/>'
        '<circle cx="6" cy="-18" r="6.5" fill="ink" fill-opacity="0.14"/><circle cx="16" cy="-10" r="6.5" fill="ink" fill-opacity="0.14"/></g>'
        '</g>'
    ),
    figure=(
        '<g transform="translate(50,52)">'
        '<ellipse cx="0" cy="12" rx="20" ry="16" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="-19" cy="-11" r="7.6" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="-7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="19" cy="-11" r="7.6" fill="accent" fill-opacity="0.9"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,52) scale(0.86)">'
        '<ellipse cx="0" cy="12" rx="20" ry="16" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="-19" cy="-11" r="7.6" fill="accent" fill-opacity="0.9"/><circle cx="-7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.95"/><circle cx="19" cy="-11" r="7.6" fill="accent" fill-opacity="0.9"/></g>'
        '<g transform="translate(94,62) scale(0.5) rotate(-16)">'
        '<ellipse cx="0" cy="12" rx="20" ry="16" fill="accent" fill-opacity="0.5"/>'
        '<circle cx="-19" cy="-11" r="7.6" fill="accent" fill-opacity="0.5"/><circle cx="-7" cy="-21" r="7.6" fill="accent" fill-opacity="0.5"/>'
        '<circle cx="7" cy="-21" r="7.6" fill="accent" fill-opacity="0.5"/><circle cx="19" cy="-11" r="7.6" fill="accent" fill-opacity="0.5"/></g>'
        '<g transform="translate(210,44) scale(0.42) rotate(14)">'
        '<ellipse cx="0" cy="12" rx="20" ry="16" fill="accent2" fill-opacity="0.45"/>'
        '<circle cx="-19" cy="-11" r="7.6" fill="accent2" fill-opacity="0.45"/><circle cx="-7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.45"/>'
        '<circle cx="7" cy="-21" r="7.6" fill="accent2" fill-opacity="0.45"/><circle cx="19" cy="-11" r="7.6" fill="accent2" fill-opacity="0.45"/></g>'
        '</g>'
    ),
))

# ── boarding-pass ─ flights, going abroad ────────────────────────────────────
BANK.append(M(
    "boarding-pass", "subject", "band",
    ["trip", "drive", "day_of"],
    ["flight", "airport", "abroad", "passport", "departure", "gate", "boarding", "layover"],
    "geometric",
    ground=(
        '<g>'
        '<rect x="14" y="20" width="30" height="16" rx="3" fill="accent" fill-opacity="0.2"/>'
        '<line x1="34" y1="20" x2="34" y2="36" stroke="surface-alt" stroke-width="1.6" stroke-dasharray="3 3"/>'
        '<rect x="70" y="58" width="26" height="14" rx="3" fill="accent2" fill-opacity="0.24"/>'
        '<line x1="88" y1="58" x2="88" y2="72" stroke="surface-alt" stroke-width="1.6" stroke-dasharray="3 3"/>'
        '<rect x="34" y="88" width="28" height="15" rx="3" fill="ink" fill-opacity="0.1"/>'
        '<circle cx="104" cy="30" r="2.6" fill="accent" fill-opacity="0.22"/>'
        '<circle cx="16" cy="72" r="2.4" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    figure=(
        '<g transform="rotate(-6 50 50)">'
        '<rect x="14" y="32" width="72" height="36" rx="6" fill="accent" fill-opacity="0.85"/>'
        '<rect x="19" y="37" width="38" height="26" rx="4" fill="surface"/>'
        '<line x1="63" y1="32" x2="63" y2="68" stroke="surface" stroke-width="2.4" stroke-dasharray="4 4"/>'
        '<circle cx="63" cy="32" r="3.4" fill="surface"/><circle cx="63" cy="68" r="3.4" fill="surface"/>'
        '<line x1="25" y1="45" x2="45" y2="45" stroke="ink" stroke-opacity="0.28" stroke-width="2" stroke-linecap="round"/>'
        '<line x1="25" y1="53" x2="38" y2="53" stroke="ink" stroke-opacity="0.2" stroke-width="2" stroke-linecap="round"/>'
        '<circle cx="74" cy="50" r="5" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) rotate(-6) scale(0.86)">'
        '<rect x="-36" y="-18" width="72" height="36" rx="6" fill="accent" fill-opacity="0.85"/>'
        '<rect x="-31" y="-13" width="38" height="26" rx="4" fill="surface"/>'
        '<line x1="13" y1="-18" x2="13" y2="18" stroke="surface" stroke-width="2.4" stroke-dasharray="4 4"/>'
        '<circle cx="13" cy="-18" r="3.4" fill="surface"/><circle cx="13" cy="18" r="3.4" fill="surface"/>'
        '<line x1="-25" y1="-5" x2="-5" y2="-5" stroke="ink" stroke-opacity="0.28" stroke-width="2" stroke-linecap="round"/>'
        '<circle cx="24" cy="0" r="5" fill="accent2" fill-opacity="0.95"/></g>'
        '<rect x="76" y="40" width="34" height="20" rx="4" fill="accent2" fill-opacity="0.35"/>'
        '<rect x="196" y="42" width="32" height="19" rx="4" fill="accent" fill-opacity="0.3"/>'
        '</g>'
    ),
))

# ── balloon-cluster ─ kids, family ───────────────────────────────────────────
# A balloon RISES, so this one floats.
BANK.append(M(
    "balloon-cluster", "subject", "band",
    ["gathering", "day_of"],
    ["kids", "children", "school", "family", "playdate", "sleepover", "class party"],
    "organic",
    motion={"effect": "float", "seconds": 26, "count": 5},
    ground=(
        '<g>'
        '<g transform="translate(26,24)"><ellipse cx="0" cy="0" rx="7" ry="8.6" fill="accent" fill-opacity="0.28"/>'
        '<path d="M0 9 C 3 15, -3 19, 0 25" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.3" stroke-linecap="round"/></g>'
        '<g transform="translate(82,58)"><ellipse cx="0" cy="0" rx="6" ry="7.4" fill="accent2" fill-opacity="0.3"/>'
        '<path d="M0 8 C 3 13, -3 17, 0 22" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.3" stroke-linecap="round"/></g>'
        '<g transform="translate(48,92)"><ellipse cx="0" cy="0" rx="5.4" ry="6.6" fill="accent" fill-opacity="0.2"/></g>'
        '<circle cx="104" cy="18" r="2.6" fill="accent2" fill-opacity="0.22"/>'
        '<circle cx="12" cy="66" r="2.4" fill="accent" fill-opacity="0.2"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<ellipse cx="50" cy="44" rx="20" ry="24" fill="accent" fill-opacity="0.9"/>'
        '<ellipse cx="43" cy="36" rx="5.4" ry="7" fill="surface" fill-opacity="0.5"/>'
        '<path d="M46 68 L54 68 L50 74 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M50 74 C 56 82, 44 86, 50 94" fill="none" stroke="accent2" stroke-opacity="0.9" stroke-width="2.6" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,42) scale(0.86)">'
        '<ellipse cx="0" cy="0" rx="20" ry="24" fill="accent" fill-opacity="0.9"/>'
        '<ellipse cx="-7" cy="-8" rx="5.4" ry="7" fill="surface" fill-opacity="0.5"/>'
        '<path d="M-4 24 L4 24 L0 30 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M0 30 C 6 40, -6 46, 0 56" fill="none" stroke="accent2" stroke-opacity="0.85" stroke-width="2.8" stroke-linecap="round"/></g>'
        '<g transform="translate(102,50) scale(0.62)">'
        '<ellipse cx="0" cy="0" rx="20" ry="24" fill="accent2" fill-opacity="0.72"/>'
        '<path d="M-4 24 L4 24 L0 30 Z" fill="accent2" fill-opacity="0.72"/>'
        '<path d="M0 30 C 6 40, -6 46, 0 54" fill="none" stroke="accent" stroke-opacity="0.6" stroke-width="3.2" stroke-linecap="round"/></g>'
        '<g transform="translate(200,46) scale(0.54)">'
        '<ellipse cx="0" cy="0" rx="20" ry="24" fill="accent" fill-opacity="0.6"/>'
        '<path d="M-4 24 L4 24 L0 30 Z" fill="accent" fill-opacity="0.6"/>'
        '<path d="M0 30 C 6 40, -6 46, 0 54" fill="none" stroke="accent2" stroke-opacity="0.55" stroke-width="3.4" stroke-linecap="round"/></g>'
        '</g>'
    ),
))

# ── glass-clink ─ toasts, farewells ──────────────────────────────────────────
BANK.append(M(
    "glass-clink", "subject", "band",
    ["gathering", "day_of"],
    ["cheers", "toast", "farewell", "leaving do", "retirement", "promotion",
     "engagement", "anniversary"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(24,22)">'
        '<path d="M-7 -8 L7 -8 L2 2 L2 10 L6 12 L-6 12 L-2 10 L-2 2 Z" fill="accent" fill-opacity="0.26"/></g>'
        '<g transform="translate(80,60) rotate(14)">'
        '<path d="M-6 -7 L6 -7 L2 2 L2 9 L5 11 L-5 11 L-2 9 L-2 2 Z" fill="accent2" fill-opacity="0.28"/></g>'
        '<g transform="translate(48,94) rotate(-10)">'
        '<path d="M-5.5 -6 L5.5 -6 L2 2 L2 8 L4.5 10 L-4.5 10 L-2 8 L-2 2 Z" fill="ink" fill-opacity="0.13"/></g>'
        '<circle cx="100" cy="26" r="2.6" fill="accent2" fill-opacity="0.24"/>'
        '<circle cx="14" cy="70" r="2.4" fill="accent" fill-opacity="0.2"/>'
        '</g>'
    ),
    # Two glasses meeting: the clink is the object, and it still reads small.
    figure=(
        '<g>'
        '<g transform="translate(37,52) rotate(-16) scale(0.86)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent" fill-opacity="0.88"/>'
        '<path d="M-11 -18 L11 -18 L3 0 L-3 0 Z" fill="accent2" fill-opacity="0.9"/></g>'
        '<g transform="translate(63,52) rotate(16) scale(0.86)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent" fill-opacity="0.88"/>'
        '<path d="M-11 -18 L11 -18 L3 0 L-3 0 Z" fill="accent2" fill-opacity="0.9"/></g>'
        '<circle cx="50" cy="27" r="3" fill="accent2" fill-opacity="0.85"/>'
        '<circle cx="42" cy="22" r="2" fill="accent2" fill-opacity="0.6"/>'
        '<circle cx="59" cy="23" r="2.2" fill="accent2" fill-opacity="0.6"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(136,54) rotate(-16) scale(0.84)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent" fill-opacity="0.88"/>'
        '<path d="M-11 -18 L11 -18 L3 0 L-3 0 Z" fill="accent2" fill-opacity="0.9"/></g>'
        '<g transform="translate(164,54) rotate(16) scale(0.84)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent" fill-opacity="0.88"/>'
        '<path d="M-11 -18 L11 -18 L3 0 L-3 0 Z" fill="accent2" fill-opacity="0.9"/></g>'
        '<circle cx="150" cy="26" r="3.4" fill="accent2" fill-opacity="0.85"/>'
        '<circle cx="140" cy="19" r="2.2" fill="accent2" fill-opacity="0.55"/>'
        '<circle cx="161" cy="20" r="2.4" fill="accent2" fill-opacity="0.55"/>'
        '<g transform="translate(92,58) scale(0.56)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent2" fill-opacity="0.45"/></g>'
        '<g transform="translate(212,56) scale(0.5)">'
        '<path d="M-13 -22 L13 -22 L4 2 L4 20 L11 24 L-11 24 L-4 20 L-4 2 Z" fill="accent" fill-opacity="0.4"/></g>'
        '</g>'
    ),
))

for m in BANK:
    with open(os.path.join(OUT, m["id"] + ".json"), "w", encoding="utf-8", newline="") as f:
        json.dump(m, f, indent=2, ensure_ascii=False)
        f.write("\n")

print(f"wrote {len(BANK)} entries to {OUT}/")
for m in BANK:
    mo = m.get("motion")
    print(f"  {m['id']:18s} {m['tags']['language']:10s} "
          f"{'motion=' + mo['effect'] if mo else '':14s} {','.join(m['tags']['archetypes'])}")
