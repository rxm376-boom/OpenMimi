#!/usr/bin/env python3
"""Bank tranche 4. 24 -> 32.

Rules, all paid for by earlier renders: figure AND figure_wide on every entry;
`ink` for lines, never for filled shapes; the card shows y 24..76 of the 100-box
and a bold hero shows x 67..233 of the 300-wide one; `motion` only on a figure
that reads as ONE OBJECT alone at sprite size; and keywords checked against the
whole corpus BEFORE authoring, because a keyword claimed twice is a coin flip
between two motifs.

One more this tranche adds: WATCH FOR A WORD THAT IS TOO BROAD, not just one
that is already taken. `class` on brush-daub collided with nothing and still
hijacked "Class trip" — a keyword earns its place by being the word somebody
would use for THIS occasion and not for three others.
"""
import json, os, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "bank4"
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

# ── seed-row ─ gardening, allotment ──────────────────────────────────────────
BANK.append(M(
    "seed-row", "subject", "band",
    ["series", "log", "gathering"],
    ["gardening", "allotment", "planting", "seedlings", "harvest", "greenhouse",
     "compost", "veg patch"],
    "organic",
    ground=(
        '<g>'
        '<g transform="translate(24,30)">'
        '<path d="M0 10 L0 -2" stroke="accent" stroke-opacity="0.3" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M0 0 C -7 -3, -9 -9, -3 -9 C 0 -9, 0 -4, 0 0" fill="accent" fill-opacity="0.26"/>'
        '<path d="M0 2 C 7 -1, 9 -7, 3 -7 C 0 -7, 0 -2, 0 2" fill="accent2" fill-opacity="0.26"/></g>'
        '<g transform="translate(82,66)">'
        '<path d="M0 9 L0 -2" stroke="accent2" stroke-opacity="0.28" stroke-width="1.7" stroke-linecap="round"/>'
        '<path d="M0 0 C -6 -3, -8 -8, -3 -8 C 0 -8, 0 -3, 0 0" fill="accent2" fill-opacity="0.24"/></g>'
        '<g transform="translate(50,98)">'
        '<path d="M0 8 L0 -2" stroke="ink" stroke-opacity="0.16" stroke-width="1.6" stroke-linecap="round"/>'
        '<path d="M0 1 C 6 -2, 8 -7, 3 -7 C 0 -7, 0 -2, 0 1" fill="ink" fill-opacity="0.12"/></g>'
        '<line x1="0" y1="46" x2="120" y2="46" stroke="ink" stroke-opacity="0.1" stroke-width="1.4" stroke-dasharray="5 7"/>'
        '<line x1="0" y1="82" x2="120" y2="82" stroke="ink" stroke-opacity="0.08" stroke-width="1.4" stroke-dasharray="5 7"/>'
        '</g>'
    ),
    # A seedling: two leaves off one stem, rooted on the soil line.
    figure=(
        '<g>'
        '<path d="M50 74 L50 44" stroke="accent" stroke-opacity="0.9" stroke-width="4.4" stroke-linecap="round"/>'
        '<path d="M50 50 C 33 44, 26 30, 40 28 C 50 27, 50 42, 50 50 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M50 54 C 67 47, 74 33, 60 32 C 50 31, 50 46, 50 54 Z" fill="accent2" fill-opacity="0.9"/>'
        '<path d="M28 74 L72 74" stroke="ink" stroke-opacity="0.28" stroke-width="3.4" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) scale(0.84)">'
        '<path d="M0 28 L0 -6" stroke="accent" stroke-opacity="0.9" stroke-width="4.6" stroke-linecap="round"/>'
        '<path d="M0 0 C -17 -6, -24 -20, -10 -22 C 0 -23, 0 -8, 0 0 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M0 4 C 17 -3, 24 -17, 10 -18 C 0 -19, 0 -4, 0 4 Z" fill="accent2" fill-opacity="0.9"/></g>'
        '<g transform="translate(100,58) scale(0.5)">'
        '<path d="M0 28 L0 -6" stroke="accent" stroke-opacity="0.5" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M0 0 C -17 -6, -24 -20, -10 -22 C 0 -23, 0 -8, 0 0 Z" fill="accent" fill-opacity="0.45"/></g>'
        '<g transform="translate(204,60) scale(0.44)">'
        '<path d="M0 28 L0 -6" stroke="accent2" stroke-opacity="0.5" stroke-width="5" stroke-linecap="round"/>'
        '<path d="M0 4 C 17 -3, 24 -17, 10 -18 C 0 -19, 0 -4, 0 4 Z" fill="accent2" fill-opacity="0.45"/></g>'
        '<line x1="72" y1="76" x2="228" y2="76" stroke="ink" stroke-opacity="0.24" stroke-width="3" stroke-linecap="round"/>'
        '</g>'
    ),
))

# ── bolt-fix ─ DIY, repairs ──────────────────────────────────────────────────
BANK.append(M(
    "bolt-fix", "subject", "band",
    ["log", "series", "day_of"],
    # "decorating" hits decorating FOR A PARTY, and a bare "fix" is half the
    # language of scheduling ("fix a date"). Both dropped for words nobody uses
    # about anything else.
    ["diy", "repair", "tools", "renovation", "hardware", "shed", "flatpack", "handyman"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(24,26) rotate(-30)">'
        '<rect x="-2" y="-9" width="4" height="18" rx="1.6" fill="accent" fill-opacity="0.26"/>'
        '<circle cx="0" cy="-11" r="3.4" fill="none" stroke="accent" stroke-opacity="0.26" stroke-width="2.4"/></g>'
        '<g transform="translate(84,62) rotate(24)">'
        '<rect x="-2" y="-8" width="4" height="16" rx="1.6" fill="accent2" fill-opacity="0.28"/>'
        '<circle cx="0" cy="-10" r="3.2" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="2.2"/></g>'
        '<g transform="translate(46,92)">'
        '<circle cx="0" cy="0" r="5.4" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="2.4"/>'
        '<circle cx="0" cy="0" r="1.8" fill="ink" fill-opacity="0.14"/></g>'
        '<circle cx="102" cy="20" r="4.6" fill="none" stroke="accent" stroke-opacity="0.2" stroke-width="2.2"/>'
        '<circle cx="12" cy="66" r="4" fill="none" stroke="accent2" stroke-opacity="0.2" stroke-width="2"/>'
        '</g>'
    ),
    # A spanner over a bolt head: one tool, and the jaw survives at sprite size.
    figure=(
        '<g transform="translate(50,50) rotate(-35)">'
        '<rect x="-4.5" y="-18" width="9" height="36" rx="3" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-20" r="11" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="0" cy="-20" r="5.4" fill="surface"/>'
        '<path d="M-8.13 28.13 A 11.5 11.5 0 1 1 8.13 28.13 L 3.89 23.89 A 5.5 5.5 0 1 0 -3.89 23.89 Z" fill="accent" fill-opacity="0.9"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) rotate(-35) scale(0.88)">'
        '<rect x="-4.5" y="-18" width="9" height="36" rx="3" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-20" r="11" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="0" cy="-20" r="5.4" fill="surface"/>'
        '<path d="M-8.13 28.13 A 11.5 11.5 0 1 1 8.13 28.13 L 3.89 23.89 A 5.5 5.5 0 1 0 -3.89 23.89 Z" fill="accent" fill-opacity="0.9"/>'
        '</g>'
        '<g transform="translate(92,54) scale(0.54)">'
        '<rect x="-4.5" y="-18" width="9" height="36" rx="3" fill="accent" fill-opacity="0.45"/>'
        '<circle cx="0" cy="-20" r="11" fill="accent" fill-opacity="0.45"/>'
        '<circle cx="0" cy="-20" r="5.4" fill="accent" fill-opacity="0.45"/>'
        '<path d="M-8.13 28.13 A 11.5 11.5 0 1 1 8.13 28.13 L 3.89 23.89 A 5.5 5.5 0 1 0 -3.89 23.89 Z" fill="accent" fill-opacity="0.45"/>'
        '</g>'
        '<g transform="translate(212,52) scale(0.46)">'
        '<rect x="-4.5" y="-18" width="9" height="36" rx="3" fill="accent" fill-opacity="0.4"/>'
        '<circle cx="0" cy="-20" r="11" fill="accent2" fill-opacity="0.4"/>'
        '<circle cx="0" cy="-20" r="5.4" fill="accent2" fill-opacity="0.4"/>'
        '<path d="M-8.13 28.13 A 11.5 11.5 0 1 1 8.13 28.13 L 3.89 23.89 A 5.5 5.5 0 1 0 -3.89 23.89 Z" fill="accent" fill-opacity="0.4"/>'
        '</g>'
        '</g>'
    ),
))

# ── pad-press ─ video games ──────────────────────────────────────────────────
BANK.append(M(
    "pad-press", "subject", "band",
    ["gathering", "series"],
    # Both numbers of "video game", because matching is word-set membership with
    # no stemming: "video games" does not fire on "Video game night", which is
    # exactly the title this motif exists for — and `dice-roll` owns "game
    # night", so losing that hit loses the event. "stream" and "co-op" are gone:
    # a livestream is `reel-frame`'s and a food co-op is `parcel-tie`'s.
    ["video game", "video games", "gaming", "console", "controller", "joystick",
     "lan", "arcade"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(24,26)">'
        '<rect x="-8" y="-2.4" width="16" height="4.8" rx="2.4" fill="accent" fill-opacity="0.26"/>'
        '<rect x="-2.4" y="-8" width="4.8" height="16" rx="2.4" fill="accent" fill-opacity="0.26"/></g>'
        '<circle cx="82" cy="34" r="4" fill="accent2" fill-opacity="0.28"/>'
        '<circle cx="94" cy="46" r="4" fill="accent2" fill-opacity="0.22"/>'
        '<g transform="translate(44,80)">'
        '<rect x="-7" y="-2.2" width="14" height="4.4" rx="2.2" fill="ink" fill-opacity="0.14"/>'
        '<rect x="-2.2" y="-7" width="4.4" height="14" rx="2.2" fill="ink" fill-opacity="0.14"/></g>'
        '<circle cx="14" cy="70" r="3.4" fill="accent" fill-opacity="0.2"/>'
        '<circle cx="104" cy="92" r="3" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<path d="M26 40 C 20 40, 16 46, 16 54 C 16 64, 20 70, 26 70 C 31 70, 34 66, 38 64 L62 64 C 66 66, 69 70, 74 70 C 80 70, 84 64, 84 54 C 84 46, 80 40, 74 40 Z" fill="accent" fill-opacity="0.9"/>'
        '<rect x="27" y="51" width="15" height="4.4" rx="2.2" fill="surface"/>'
        '<rect x="32.3" y="45.7" width="4.4" height="15" rx="2.2" fill="surface"/>'
        '<circle cx="66" cy="50" r="4" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="74" cy="58" r="4" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,52) scale(0.9)">'
        '<path d="M-24 -12 C -30 -12, -34 -6, -34 2 C -34 12, -30 18, -24 18 C -19 18, -16 14, -12 12 L12 12 C 16 14, 19 18, 24 18 C 30 18, 34 12, 34 2 C 34 -6, 30 -12, 24 -12 Z" fill="accent" fill-opacity="0.9"/>'
        '<rect x="-23" y="-1" width="15" height="4.4" rx="2.2" fill="surface"/>'
        '<rect x="-17.7" y="-6.3" width="4.4" height="15" rx="2.2" fill="surface"/>'
        '<circle cx="16" cy="-2" r="4" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="24" cy="6" r="4" fill="accent2" fill-opacity="0.95"/></g>'
        '<g transform="translate(94,50)">'
        '<rect x="-11" y="-3.4" width="22" height="6.8" rx="3.4" fill="accent2" fill-opacity="0.4"/>'
        '<rect x="-3.4" y="-11" width="6.8" height="22" rx="3.4" fill="accent2" fill-opacity="0.4"/></g>'
        '<circle cx="202" cy="46" r="6" fill="accent" fill-opacity="0.38"/>'
        '<circle cx="216" cy="58" r="6" fill="accent" fill-opacity="0.32"/>'
        '</g>'
    ),
))

# ── spoke-wheel ─ cycling ────────────────────────────────────────────────────
BANK.append(M(
    "spoke-wheel", "subject", "band",
    ["series", "day_of", "trip"],
    # A bare "ride" and a bare "commute" are both `lane-dash`'s — somebody
    # getting a lift. "spin" is a fitness class, which is `finish-check`. What
    # is left is only ever said about a bicycle.
    ["bike", "bikes", "cycling", "cyclist", "peloton", "bikepacking", "velodrome"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(26,28)">'
        '<circle cx="0" cy="0" r="10" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2"/>'
        '<circle cx="0" cy="0" r="2.4" fill="accent" fill-opacity="0.3"/></g>'
        '<g transform="translate(84,64)">'
        '<circle cx="0" cy="0" r="8.6" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="2"/>'
        '<circle cx="0" cy="0" r="2.2" fill="accent2" fill-opacity="0.3"/></g>'
        '<g transform="translate(48,96)">'
        '<circle cx="0" cy="0" r="7.4" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.8"/></g>'
        '<line x1="0" y1="52" x2="120" y2="48" stroke="ink" stroke-opacity="0.09" stroke-width="1.4"/>'
        '</g>'
    ),
    figure=(
        '<g transform="translate(50,50)">'
        '<circle cx="0" cy="0" r="24" fill="none" stroke="accent" stroke-opacity="0.9" stroke-width="4.6"/>'
        '<g stroke="accent" stroke-opacity="0.62" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="4.20" y1="0.00" x2="19.66" y2="7.94"/>'
        '<line x1="3.64" y1="2.10" x2="13.05" y2="16.71"/>'
        '<line x1="2.10" y1="3.64" x2="2.95" y2="20.99"/>'
        '<line x1="0.00" y1="4.20" x2="-7.94" y2="19.66"/>'
        '<line x1="-2.10" y1="3.64" x2="-16.71" y2="13.05"/>'
        '<line x1="-3.64" y1="2.10" x2="-20.99" y2="2.95"/>'
        '<line x1="-4.20" y1="0.00" x2="-19.66" y2="-7.94"/>'
        '<line x1="-3.64" y1="-2.10" x2="-13.05" y2="-16.71"/>'
        '<line x1="-2.10" y1="-3.64" x2="-2.95" y2="-20.99"/>'
        '<line x1="-0.00" y1="-4.20" x2="7.94" y2="-19.66"/>'
        '<line x1="2.10" y1="-3.64" x2="16.71" y2="-13.05"/>'
        '<line x1="3.64" y1="-2.10" x2="20.99" y2="-2.95"/>'
        '</g>'
        '<circle cx="0" cy="0" r="4.6" fill="accent2" fill-opacity="0.95"/>'
        '<rect x="-1.6" y="-30" width="3.2" height="8" rx="1.4" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) scale(0.92)">'
        '<circle cx="0" cy="0" r="24" fill="none" stroke="accent" stroke-opacity="0.9" stroke-width="4.6"/>'
        '<g stroke="accent" stroke-opacity="0.62" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="4.20" y1="0.00" x2="19.66" y2="7.94"/>'
        '<line x1="3.64" y1="2.10" x2="13.05" y2="16.71"/>'
        '<line x1="2.10" y1="3.64" x2="2.95" y2="20.99"/>'
        '<line x1="0.00" y1="4.20" x2="-7.94" y2="19.66"/>'
        '<line x1="-2.10" y1="3.64" x2="-16.71" y2="13.05"/>'
        '<line x1="-3.64" y1="2.10" x2="-20.99" y2="2.95"/>'
        '<line x1="-4.20" y1="0.00" x2="-19.66" y2="-7.94"/>'
        '<line x1="-3.64" y1="-2.10" x2="-13.05" y2="-16.71"/>'
        '<line x1="-2.10" y1="-3.64" x2="-2.95" y2="-20.99"/>'
        '<line x1="-0.00" y1="-4.20" x2="7.94" y2="-19.66"/>'
        '<line x1="2.10" y1="-3.64" x2="16.71" y2="-13.05"/>'
        '<line x1="3.64" y1="-2.10" x2="20.99" y2="-2.95"/>'
        '</g>'
        '<circle cx="0" cy="0" r="4.6" fill="accent2" fill-opacity="0.95"/>'
        '<rect x="-1.6" y="-30" width="3.2" height="8" rx="1.4" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
        '<g transform="translate(92,54) scale(0.56)">'
        '<circle cx="0" cy="0" r="24" fill="none" stroke="accent" stroke-opacity="0.5" stroke-width="4.6"/>'
        '<g stroke="accent" stroke-opacity="0.5" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="4.20" y1="0.00" x2="19.66" y2="7.94"/>'
        '<line x1="3.64" y1="2.10" x2="13.05" y2="16.71"/>'
        '<line x1="2.10" y1="3.64" x2="2.95" y2="20.99"/>'
        '<line x1="0.00" y1="4.20" x2="-7.94" y2="19.66"/>'
        '<line x1="-2.10" y1="3.64" x2="-16.71" y2="13.05"/>'
        '<line x1="-3.64" y1="2.10" x2="-20.99" y2="2.95"/>'
        '<line x1="-4.20" y1="0.00" x2="-19.66" y2="-7.94"/>'
        '<line x1="-3.64" y1="-2.10" x2="-13.05" y2="-16.71"/>'
        '<line x1="-2.10" y1="-3.64" x2="-2.95" y2="-20.99"/>'
        '<line x1="-0.00" y1="-4.20" x2="7.94" y2="-19.66"/>'
        '<line x1="2.10" y1="-3.64" x2="16.71" y2="-13.05"/>'
        '<line x1="3.64" y1="-2.10" x2="20.99" y2="-2.95"/>'
        '</g>'
        '<circle cx="0" cy="0" r="4.6" fill="accent" fill-opacity="0.5"/>'
        '<rect x="-1.6" y="-30" width="3.2" height="8" rx="1.4" fill="accent" fill-opacity="0.5"/>'
        '</g>'
        '<g transform="translate(212,54) scale(0.48)">'
        '<circle cx="0" cy="0" r="24" fill="none" stroke="accent" stroke-opacity="0.44" stroke-width="4.6"/>'
        '<g stroke="accent" stroke-opacity="0.44" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="4.20" y1="0.00" x2="19.66" y2="7.94"/>'
        '<line x1="3.64" y1="2.10" x2="13.05" y2="16.71"/>'
        '<line x1="2.10" y1="3.64" x2="2.95" y2="20.99"/>'
        '<line x1="0.00" y1="4.20" x2="-7.94" y2="19.66"/>'
        '<line x1="-2.10" y1="3.64" x2="-16.71" y2="13.05"/>'
        '<line x1="-3.64" y1="2.10" x2="-20.99" y2="2.95"/>'
        '<line x1="-4.20" y1="0.00" x2="-19.66" y2="-7.94"/>'
        '<line x1="-3.64" y1="-2.10" x2="-13.05" y2="-16.71"/>'
        '<line x1="-2.10" y1="-3.64" x2="-2.95" y2="-20.99"/>'
        '<line x1="-0.00" y1="-4.20" x2="7.94" y2="-19.66"/>'
        '<line x1="2.10" y1="-3.64" x2="16.71" y2="-13.05"/>'
        '<line x1="3.64" y1="-2.10" x2="20.99" y2="-2.95"/>'
        '</g>'
        '<circle cx="0" cy="0" r="4.6" fill="accent2" fill-opacity="0.44"/>'
        '<rect x="-1.6" y="-30" width="3.2" height="8" rx="1.4" fill="accent2" fill-opacity="0.44"/>'
        '</g>'
        '</g>'
    ),
))

# ── fish-leap ─ fishing ──────────────────────────────────────────────────────
BANK.append(M(
    "fish-leap", "subject", "band",
    ["trip", "series", "day_of"],
    # "catch" would have fired on every coffee CATCH-UP, which is the same
    # near-miss `class` was. "tackle" is a verb and a rugby move, "river" is a
    # riverside anything, and "early start" belongs to a hike as much as a
    # dawn cast.
    ["fishing", "angling", "bait", "rod", "pier", "trout"],
    "organic",
    ground=(
        '<g>'
        '<path d="M0 26 C 16 20, 28 32, 44 26" fill="none" stroke="accent" stroke-opacity="0.22" stroke-width="1.7" stroke-linecap="round"/>'
        '<path d="M62 62 C 78 56, 90 68, 106 62" fill="none" stroke="accent2" stroke-opacity="0.24" stroke-width="1.7" stroke-linecap="round"/>'
        '<path d="M14 92 C 30 86, 42 98, 58 92" fill="none" stroke="ink" stroke-opacity="0.13" stroke-width="1.7" stroke-linecap="round"/>'
        '<g transform="translate(86,24) scale(0.34)">'
        '<path d="M-18 0 C -10 -10, 10 -10, 18 0 C 10 10, -10 10, -18 0 Z" fill="accent" fill-opacity="0.26"/>'
        '<path d="M18 0 L28 -7 L28 7 Z" fill="accent" fill-opacity="0.26"/></g>'
        '<g transform="translate(30,62) scale(0.28)">'
        '<path d="M-18 0 C -10 -10, 10 -10, 18 0 C 10 10, -10 10, -18 0 Z" fill="accent2" fill-opacity="0.24"/>'
        '<path d="M18 0 L28 -7 L28 7 Z" fill="accent2" fill-opacity="0.24"/></g>'
        '</g>'
    ),
    figure=(
        '<g transform="translate(50,50) rotate(-16)">'
        '<path d="M-24 0 C -13 -17, 13 -17, 25 0 C 13 17, -13 17, -24 0 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M-24 0 L-38 -12 L-38 12 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-6 -11 L1 -20 L9 -9 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-4 9 L-10 19 L6 13 Z" fill="accent2" fill-opacity="0.8"/>'
        '<circle cx="15" cy="-2" r="3.2" fill="surface"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(152,48) rotate(-16) scale(0.84)">'
        '<path d="M-24 0 C -13 -17, 13 -17, 25 0 C 13 17, -13 17, -24 0 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M-24 0 L-38 -12 L-38 12 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-6 -11 L1 -20 L9 -9 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-4 9 L-10 19 L6 13 Z" fill="accent2" fill-opacity="0.8"/>'
        '<circle cx="15" cy="-2" r="3.2" fill="surface"/>'
        '</g>'
        '<g transform="translate(92,62) scale(0.52)">'
        '<path d="M-24 0 C -13 -17, 13 -17, 25 0 C 13 17, -13 17, -24 0 Z" fill="accent" fill-opacity="0.42"/>'
        '<path d="M-24 0 L-38 -12 L-38 12 Z" fill="accent" fill-opacity="0.42"/>'
        '<path d="M-6 -11 L1 -20 L9 -9 Z" fill="accent" fill-opacity="0.42"/>'
        '<path d="M-4 9 L-10 19 L6 13 Z" fill="accent" fill-opacity="0.42"/>'
        '<circle cx="15" cy="-2" r="3.2" fill="accent" fill-opacity="0.42"/>'
        '</g>'
        '<g transform="translate(216,60) scale(0.44)">'
        '<path d="M-24 0 C -13 -17, 13 -17, 25 0 C 13 17, -13 17, -24 0 Z" fill="accent" fill-opacity="0.38"/>'
        '<path d="M-24 0 L-38 -12 L-38 12 Z" fill="accent2" fill-opacity="0.38"/>'
        '<path d="M-6 -11 L1 -20 L9 -9 Z" fill="accent2" fill-opacity="0.38"/>'
        '<path d="M-4 9 L-10 19 L6 13 Z" fill="accent2" fill-opacity="0.38"/>'
        '<circle cx="15" cy="-2" r="3.2" fill="accent2" fill-opacity="0.38"/>'
        '</g>'
        '<path d="M60 78 C 96 70, 128 86, 164 78" fill="none" stroke="accent" stroke-opacity="0.3" stroke-width="2.4" stroke-linecap="round"/>'
        '<path d="M170 84 C 200 77, 226 90, 256 83" fill="none" stroke="accent2" stroke-opacity="0.34" stroke-width="2.2" stroke-linecap="round"/>'
        '</g>'
    ),
))

# ── parcel-tie ─ donation drives, volunteering ───────────────────────────────
BANK.append(M(
    "parcel-tie", "subject", "band",
    ["gathering", "day_of", "log"],
    # "collection" is a record collection, "community" is a community anything,
    # "drop-off" is the school run three times out of four, and a "toy drive" is
    # a carpool to `lane-dash`, which owns "drive".
    # Both numbers again — matching has no stemming, and "donations" is the form
    # people actually write.
    ["donation", "donations", "donate", "food bank", "charity", "volunteering",
     "clean-up", "soup kitchen", "shelter"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(24,26)">'
        '<rect x="-9" y="-8" width="18" height="16" rx="2.4" fill="accent" fill-opacity="0.24"/>'
        '<line x1="0" y1="-8" x2="0" y2="8" stroke="surface-alt" stroke-width="2"/></g>'
        '<g transform="translate(84,62) rotate(10)">'
        '<rect x="-8" y="-7" width="16" height="14" rx="2.2" fill="accent2" fill-opacity="0.26"/>'
        '<line x1="0" y1="-7" x2="0" y2="7" stroke="surface-alt" stroke-width="1.8"/></g>'
        '<g transform="translate(46,94) rotate(-8)">'
        '<rect x="-7" y="-6" width="14" height="12" rx="2" fill="ink" fill-opacity="0.12"/></g>'
        '<circle cx="104" cy="22" r="2.8" fill="accent" fill-opacity="0.22"/>'
        '<circle cx="12" cy="68" r="2.6" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<rect x="22" y="38" width="56" height="36" rx="5" fill="accent" fill-opacity="0.9"/>'
        '<rect x="45" y="38" width="10" height="36" fill="accent2" fill-opacity="0.95"/>'
        '<line x1="22" y1="56" x2="78" y2="56" stroke="accent2" stroke-opacity="0.95" stroke-width="7"/>'
        '<path d="M50 38 C 42 30, 34 30, 36 36 C 37 40, 45 39, 50 38 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M50 38 C 58 30, 66 30, 64 36 C 63 40, 55 39, 50 38 Z" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,54) scale(0.88)">'
        '<rect x="-28" y="-18" width="56" height="36" rx="5" fill="accent" fill-opacity="0.9"/>'
        '<rect x="-5" y="-18" width="10" height="36" fill="accent2" fill-opacity="0.95"/>'
        '<line x1="-28" y1="0" x2="28" y2="0" stroke="accent2" stroke-opacity="0.95" stroke-width="7"/>'
        '<path d="M0 -18 C -8 -26, -16 -26, -14 -20 C -13 -16, -5 -17, 0 -18 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M0 -18 C 8 -26, 16 -26, 14 -20 C 13 -16, 5 -17, 0 -18 Z" fill="accent2" fill-opacity="0.95"/></g>'
        '<g transform="translate(94,60) scale(0.54)">'
        '<rect x="-28" y="-18" width="56" height="36" rx="5" fill="accent2" fill-opacity="0.42"/>'
        '<rect x="-5" y="-18" width="10" height="36" fill="accent" fill-opacity="0.4"/></g>'
        '<g transform="translate(210,58) scale(0.46)">'
        '<rect x="-28" y="-18" width="56" height="36" rx="5" fill="accent" fill-opacity="0.38"/>'
        '<rect x="-5" y="-18" width="10" height="36" fill="accent2" fill-opacity="0.36"/></g>'
        '</g>'
    ),
))

# ── aperture-blades ─ photography ────────────────────────────────────────────
BANK.append(M(
    "aperture-blades", "subject", "band",
    ["series", "gathering", "day_of"],
    # "photo walk" is a real photography term and still a coin flip, because
    # `paw-step` owns "walk" outright and a title is often the only text there
    # is. "lens" carries the same brief and belongs to nothing else.
    # "photo" earns its place the hard way: without it "Photo walk" was a 8-8
    # TIE with `paw-step`, which owns "walk", and the seed decided a brief whose
    # subject is not in doubt. It is the word somebody uses for this occasion.
    ["photography", "photo", "lens", "shoot", "camera", "exhibition", "darkroom",
     "portraits"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(26,28)">'
        '<circle cx="0" cy="0" r="9" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2"/>'
        '<circle cx="0" cy="0" r="3.4" fill="accent" fill-opacity="0.22"/></g>'
        '<g transform="translate(84,64)">'
        '<rect x="-9" y="-7" width="18" height="14" rx="2.6" fill="none" stroke="accent2" stroke-opacity="0.26" stroke-width="1.8"/>'
        '<circle cx="0" cy="0" r="3.4" fill="accent2" fill-opacity="0.22"/></g>'
        '<g transform="translate(48,96)">'
        '<circle cx="0" cy="0" r="7" fill="none" stroke="ink" stroke-opacity="0.15" stroke-width="1.8"/></g>'
        '<circle cx="106" cy="20" r="2.6" fill="accent" fill-opacity="0.2"/>'
        '</g>'
    ),
    # An iris: six blades around an opening. One mark, and it holds when small.
    figure=(
        '<g transform="translate(50,50)">'
        '<circle cx="0" cy="0" r="26" fill="accent" fill-opacity="0.9"/>'
        '<g stroke="surface" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="0" y1="11.5" x2="-25.78" y2="-3.38"/>'
        '<line x1="-9.96" y1="-5.75" x2="15.82" y2="-20.63"/>'
        '<line x1="9.96" y1="-5.75" x2="9.96" y2="24.02"/>'
        '</g>'
        '<g stroke="accent2" stroke-opacity="0.95" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="-9.96" y1="5.75" x2="-9.96" y2="-24.02"/>'
        '<line x1="0" y1="-11.5" x2="25.78" y2="3.38"/>'
        '<line x1="9.96" y1="5.75" x2="-15.82" y2="20.63"/>'
        '</g>'
        '<path d="M 0 11.5 L -9.96 5.75 L -9.96 -5.75 L 0 -11.5 L 9.96 -5.75 L 9.96 5.75 Z" fill="surface"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(150,50) scale(0.92)">'
        '<circle cx="0" cy="0" r="26" fill="accent" fill-opacity="0.9"/>'
        '<g stroke="surface" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="0" y1="11.5" x2="-25.78" y2="-3.38"/>'
        '<line x1="-9.96" y1="-5.75" x2="15.82" y2="-20.63"/>'
        '<line x1="9.96" y1="-5.75" x2="9.96" y2="24.02"/>'
        '</g>'
        '<g stroke="accent2" stroke-opacity="0.95" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="-9.96" y1="5.75" x2="-9.96" y2="-24.02"/>'
        '<line x1="0" y1="-11.5" x2="25.78" y2="3.38"/>'
        '<line x1="9.96" y1="5.75" x2="-15.82" y2="20.63"/>'
        '</g>'
        '<path d="M 0 11.5 L -9.96 5.75 L -9.96 -5.75 L 0 -11.5 L 9.96 -5.75 L 9.96 5.75 Z" fill="surface"/>'
        '</g>'
        '<g transform="translate(92,52) scale(0.56)">'
        '<circle cx="0" cy="0" r="26" fill="accent" fill-opacity="0.45"/>'
        '<g stroke="surface" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="0" y1="11.5" x2="-25.78" y2="-3.38"/>'
        '<line x1="-9.96" y1="-5.75" x2="15.82" y2="-20.63"/>'
        '<line x1="9.96" y1="-5.75" x2="9.96" y2="24.02"/>'
        '</g>'
        '<g stroke="accent" stroke-opacity="0.45" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="-9.96" y1="5.75" x2="-9.96" y2="-24.02"/>'
        '<line x1="0" y1="-11.5" x2="25.78" y2="3.38"/>'
        '<line x1="9.96" y1="5.75" x2="-15.82" y2="20.63"/>'
        '</g>'
        '<path d="M 0 11.5 L -9.96 5.75 L -9.96 -5.75 L 0 -11.5 L 9.96 -5.75 L 9.96 5.75 Z" fill="accent" fill-opacity="0.45"/>'
        '</g>'
        '<g transform="translate(212,54) scale(0.48)">'
        '<circle cx="0" cy="0" r="26" fill="accent" fill-opacity="0.4"/>'
        '<g stroke="surface" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="0" y1="11.5" x2="-25.78" y2="-3.38"/>'
        '<line x1="-9.96" y1="-5.75" x2="15.82" y2="-20.63"/>'
        '<line x1="9.96" y1="-5.75" x2="9.96" y2="24.02"/>'
        '</g>'
        '<g stroke="accent2" stroke-opacity="0.4" stroke-width="3.2" stroke-linecap="round">'
        '<line x1="-9.96" y1="5.75" x2="-9.96" y2="-24.02"/>'
        '<line x1="0" y1="-11.5" x2="25.78" y2="3.38"/>'
        '<line x1="9.96" y1="5.75" x2="-15.82" y2="20.63"/>'
        '</g>'
        '<path d="M 0 11.5 L -9.96 5.75 L -9.96 -5.75 L 0 -11.5 L 9.96 -5.75 L 9.96 5.75 Z" fill="accent2" fill-opacity="0.4"/>'
        '</g>'
        '</g>'
    ),
))

# ── wing-arc ─ birds, nature walks ───────────────────────────────────────────
# A bird RISES, so this one floats.
BANK.append(M(
    "wing-arc", "subject", "band",
    ["trip", "series", "day_of"],
    # "nature" is `topo-ridge`'s whole outdoors and "reserve" is booking a
    # table.
    ["birds", "birding", "birdwatching", "wildlife", "dawn chorus", "binoculars",
     "woodland", "migration"],
    "organic",
    motion={"effect": "float", "seconds": 28, "count": 4},
    ground=(
        '<g>'
        '<path d="M18 26 C 22 21, 26 21, 30 26 C 34 21, 38 21, 42 26" fill="none" stroke="accent" stroke-opacity="0.3" stroke-width="1.8" stroke-linecap="round"/>'
        '<path d="M72 62 C 75.4 58, 78.6 58, 82 62 C 85.4 58, 88.6 58, 92 62" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="1.7" stroke-linecap="round"/>'
        '<path d="M36 92 C 39 88.4, 42 88.4, 45 92 C 48 88.4, 51 88.4, 54 92" fill="none" stroke="ink" stroke-opacity="0.15" stroke-width="1.6" stroke-linecap="round"/>'
        '<circle cx="100" cy="30" r="2.6" fill="accent" fill-opacity="0.22"/>'
        '<circle cx="12" cy="70" r="2.4" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    # A bird in profile: body, wing, tail. Not a pair of gull arcs, which read as
    # a scribble once they are small.
    figure=(
        '<g transform="translate(50,50)">'
        '<path d="M0 4 C -9 -6, -21 -13, -33 -13 C -23 -3, -12 3, -1 8 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M0 4 C 9 -6, 21 -13, 33 -13 C 23 -3, 12 3, 1 8 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-4 13 L0 22 L4 13 Z" fill="accent" fill-opacity="0.72"/>'
        '<ellipse cx="0" cy="5" rx="5" ry="9.5" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-4" r="4.6" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-6.5" r="1.8" fill="surface"/>'
        '</g>'
    ),
    wide=(
        '<g>'
        '<g transform="translate(152,50) scale(1.0)">'
        '<path d="M0 4 C -9 -6, -21 -13, -33 -13 C -23 -3, -12 3, -1 8 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M0 4 C 9 -6, 21 -13, 33 -13 C 23 -3, 12 3, 1 8 Z" fill="accent2" fill-opacity="0.95"/>'
        '<path d="M-4 13 L0 22 L4 13 Z" fill="accent" fill-opacity="0.72"/>'
        '<ellipse cx="0" cy="5" rx="5" ry="9.5" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-4" r="4.6" fill="accent" fill-opacity="0.9"/>'
        '<circle cx="0" cy="-6.5" r="1.8" fill="surface"/>'
        '</g>'
        '<g transform="translate(92,38) scale(0.58)">'
        '<path d="M0 4 C -9 -6, -21 -13, -33 -13 C -23 -3, -12 3, -1 8 Z" fill="accent" fill-opacity="0.45"/>'
        '<path d="M0 4 C 9 -6, 21 -13, 33 -13 C 23 -3, 12 3, 1 8 Z" fill="accent" fill-opacity="0.45"/>'
        '<path d="M-4 13 L0 22 L4 13 Z" fill="accent" fill-opacity="0.45"/>'
        '<ellipse cx="0" cy="5" rx="5" ry="9.5" fill="accent" fill-opacity="0.45"/>'
        '<circle cx="0" cy="-4" r="4.6" fill="accent" fill-opacity="0.45"/>'
        '<circle cx="0" cy="-6.5" r="1.8" fill="accent" fill-opacity="0.45"/>'
        '</g>'
        '<g transform="translate(218,62) scale(0.5)">'
        '<path d="M0 4 C -9 -6, -21 -13, -33 -13 C -23 -3, -12 3, -1 8 Z" fill="accent" fill-opacity="0.4"/>'
        '<path d="M0 4 C 9 -6, 21 -13, 33 -13 C 23 -3, 12 3, 1 8 Z" fill="accent2" fill-opacity="0.4"/>'
        '<path d="M-4 13 L0 22 L4 13 Z" fill="accent" fill-opacity="0.4"/>'
        '<ellipse cx="0" cy="5" rx="5" ry="9.5" fill="accent" fill-opacity="0.4"/>'
        '<circle cx="0" cy="-4" r="4.6" fill="accent" fill-opacity="0.4"/>'
        '<circle cx="0" cy="-6.5" r="1.8" fill="accent2" fill-opacity="0.4"/>'
        '</g>'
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
