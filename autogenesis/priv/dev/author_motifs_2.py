#!/usr/bin/env python3
"""Bank tranche 2. Same JSON shape as author_motifs.py, plus `motion`.

THE RULES THIS TRANCHE WAS AUTHORED AGAINST, each one paid for by a render:

  * every entry carries a FIGURE - the picker tile is a card render, and a
    ground-only entry is a texture nobody can choose between;
  * `ink` works for LINES and fails for FILLED shapes - an ink-filled chip at
    low opacity reads as dirt on the card;
  * a figure's visible band is not its box: the card shows y 24..76 of the
    100-box, so the subject lives there and anything outside is trim;
  * NEW, from MOTION-PLAN §11.4: a figure that declares `motion` has to read as
    ONE OBJECT at sprite size. confetti-fall's figure is a ring of dashes and a
    falling scatter of scatters is noise. Only single objects get motion;
  * AND A RULE NOBODY HAD WRITTEN DOWN, which this tranche broke eight times
    before the render caught it: every entry needs a FIGURE_WIDE. All eight of
    tranche 1 carry one, the parser does not require it, and the bank's guard
    only asked for "figure or figure_wide" - so without one the hero cover-fits
    the square figure into a 10:3 band and magnifies it about four times. On a
    `subject` entry the bold hero shows x 67..233 of the 300-wide box and
    y 5..95, so that is where a wide composition has to live.
"""
import json, os, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "bank2"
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

# ── page-turn ─ books, reading, study ────────────────────────────────────────
# Ground: pairs of hairlines, the shape of set text seen from far enough away
# that the words are gone. Lines, so `ink` is allowed to do the work.
BANK.append(M(
    "page-turn", "subject", "band",
    ["series", "gathering", "log"],
    ["book club", "reading", "books", "library", "study", "poetry", "story", "novel"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(18,20)">'
        '<line x1="0" y1="0" x2="34" y2="0" stroke="ink" stroke-opacity="0.22" stroke-width="1.6" stroke-linecap="round"/>'
        '<line x1="0" y1="7" x2="26" y2="7" stroke="ink" stroke-opacity="0.16" stroke-width="1.6" stroke-linecap="round"/>'
        '<line x1="0" y1="14" x2="31" y2="14" stroke="ink" stroke-opacity="0.12" stroke-width="1.6" stroke-linecap="round"/>'
        '</g>'
        '<g transform="translate(70,62)">'
        '<line x1="0" y1="0" x2="30" y2="0" stroke="accent" stroke-opacity="0.34" stroke-width="1.6" stroke-linecap="round"/>'
        '<line x1="0" y1="7" x2="22" y2="7" stroke="ink" stroke-opacity="0.16" stroke-width="1.6" stroke-linecap="round"/>'
        '<line x1="0" y1="14" x2="27" y2="14" stroke="ink" stroke-opacity="0.12" stroke-width="1.6" stroke-linecap="round"/>'
        '</g>'
        '<g transform="translate(26,92)">'
        '<line x1="0" y1="0" x2="24" y2="0" stroke="accent2" stroke-opacity="0.3" stroke-width="1.6" stroke-linecap="round"/>'
        '<line x1="0" y1="7" x2="32" y2="7" stroke="ink" stroke-opacity="0.14" stroke-width="1.6" stroke-linecap="round"/>'
        '</g>'
        '</g>'
    ),
    # An open book: two leaves meeting at a spine, sitting in y 26..74.
    figure=(
        '<g>'
        '<path d="M50 34 C 37 26, 22 26, 11 30 L11 73 C 22 69, 37 69, 50 77 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M50 34 C 63 26, 78 26, 89 30 L89 73 C 78 69, 63 69, 50 77 Z" fill="accent" fill-opacity="0.85"/>'
        '<path d="M50 37 C 39 31, 26 31, 16 34 L16 69 C 26 66, 39 66, 50 72 Z" fill="surface"/>'
        '<path d="M50 37 C 61 31, 74 31, 84 34 L84 69 C 74 66, 61 66, 50 72 Z" fill="surface"/>'
        '<path d="M50 34 L50 77" stroke="accent2" stroke-opacity="0.95" stroke-width="3.4" stroke-linecap="round"/>'
        '<path d="M24 44 L42 47" stroke="ink" stroke-opacity="0.2" stroke-width="1.6" stroke-linecap="round"/>'
        '<path d="M24 52 L38 54" stroke="ink" stroke-opacity="0.15" stroke-width="1.6" stroke-linecap="round"/>'
        '<path d="M76 44 L58 47" stroke="ink" stroke-opacity="0.2" stroke-width="1.6" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g><g transform="translate(150,50) scale(0.62)"><path d="M0 -18 C -12 -25, -26 -25, -36 -21 L-36 20 C -26 16, -12 16, 0 23 Z" fill="accent" fill-opacity="0.85"/><path d="M0 -18 C 12 -25, 26 -25, 36 -21 L36 20 C 26 16, 12 16, 0 23 Z" fill="accent" fill-opacity="0.85"/><path d="M0 -15 C -10 -21, -22 -21, -31 -18 L-31 16 C -22 13, -10 13, 0 19 Z" fill="surface"/><path d="M0 -15 C 10 -21, 22 -21, 31 -18 L31 16 C 22 13, 10 13, 0 19 Z" fill="surface"/><path d="M0 -18 L0 23" stroke="accent2" stroke-opacity="0.95" stroke-width="3" stroke-linecap="round"/></g><g transform="translate(88,58)"><rect x="-13" y="-16" width="26" height="32" rx="3" fill="accent2" fill-opacity="0.32"/><line x1="-13" y1="-8" x2="13" y2="-8" stroke="ink" stroke-opacity="0.18" stroke-width="1.4"/></g><g transform="translate(212,56) rotate(6)"><rect x="-12" y="-18" width="24" height="36" rx="3" fill="accent" fill-opacity="0.28"/><line x1="-12" y1="-9" x2="12" y2="-9" stroke="ink" stroke-opacity="0.16" stroke-width="1.4"/></g></g>'
    )
))

# ── dice-roll ─ game night ───────────────────────────────────────────────────
# A die is the one object in this tranche that tumbling was invented for.
BANK.append(M(
    "dice-roll", "subject", "band",
    ["gathering", "series"],
    ["game night", "games", "board games", "cards", "poker", "trivia", "quiz", "tournament"],
    "geometric",
    motion={"effect": "fall", "seconds": 18, "count": 4},
    ground=(
        '<g>'
        '<rect x="16" y="18" width="18" height="18" rx="5" fill="accent" fill-opacity="0.22"/>'
        '<circle cx="25" cy="27" r="2.2" fill="surface-alt"/>'
        '<rect x="74" y="34" width="15" height="15" rx="4" fill="accent2" fill-opacity="0.26" transform="rotate(18 81 41)"/>'
        '<rect x="34" y="72" width="16" height="16" rx="4.5" fill="accent2" fill-opacity="0.2" transform="rotate(-14 42 80)"/>'
        '<circle cx="88" cy="90" r="3" fill="accent" fill-opacity="0.28"/>'
        '<circle cx="58" cy="14" r="2.4" fill="accent" fill-opacity="0.2"/>'
        '<circle cx="8" cy="66" r="2.6" fill="accent2" fill-opacity="0.22"/>'
        '</g>'
    ),
    figure=(
        '<g transform="rotate(-12 50 50)">'
        '<rect x="26" y="26" width="48" height="48" rx="13" fill="accent" fill-opacity="0.72"/>'
        '<circle cx="39" cy="39" r="4.6" fill="surface"/>'
        '<circle cx="61" cy="39" r="4.6" fill="surface"/>'
        '<circle cx="50" cy="50" r="4.6" fill="surface"/>'
        '<circle cx="39" cy="61" r="4.6" fill="surface"/>'
        '<circle cx="61" cy="61" r="4.6" fill="surface"/>'
        '</g>'
    ),
    wide=(
        '<g><g transform="translate(150,50) rotate(-12) scale(0.74)"><rect x="-24" y="-24" width="48" height="48" rx="13" fill="accent" fill-opacity="0.72"/><circle cx="-11" cy="-11" r="4.6" fill="surface"/><circle cx="11" cy="-11" r="4.6" fill="surface"/><circle cx="0" cy="0" r="4.6" fill="surface"/><circle cx="-11" cy="11" r="4.6" fill="surface"/><circle cx="11" cy="11" r="4.6" fill="surface"/></g><g transform="translate(92,60) rotate(16) scale(0.5)"><rect x="-24" y="-24" width="48" height="48" rx="13" fill="accent2" fill-opacity="0.6"/><circle cx="-10" cy="-10" r="5" fill="surface"/><circle cx="10" cy="10" r="5" fill="surface"/></g><g transform="translate(210,44) rotate(-22) scale(0.44)"><rect x="-24" y="-24" width="48" height="48" rx="13" fill="accent" fill-opacity="0.5"/><circle cx="0" cy="0" r="5.4" fill="surface"/></g></g>'
    )
))

# ── pennant-row ─ match day, watch party ─────────────────────────────────────
BANK.append(M(
    "pennant-row", "subject", "band",
    ["day_of", "gathering", "series"],
    ["match", "game day", "football", "soccer", "basketball", "watch party",
     "tailgate", "final", "league", "sports"],
    "geometric",
    ground=(
        '<g>'
        '<path d="M0 22 C 30 34, 66 34, 120 20" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.4"/>'
        '<path d="M20 27 L30 26 L25 40 Z" fill="accent" fill-opacity="0.3"/>'
        '<path d="M46 31 L56 31 L51 45 Z" fill="accent2" fill-opacity="0.32"/>'
        '<path d="M74 30 L84 28 L79 43 Z" fill="accent" fill-opacity="0.24"/>'
        '<path d="M0 82 C 34 92, 70 90, 120 78" fill="none" stroke="ink" stroke-opacity="0.13" stroke-width="1.4"/>'
        '<path d="M32 88 L42 88 L37 101 Z" fill="accent2" fill-opacity="0.24"/>'
        '<path d="M62 89 L72 88 L67 102 Z" fill="accent" fill-opacity="0.2"/>'
        '</g>'
    ),
    # One pennant on a staff, the whole of it inside y 24..76.
    figure=(
        '<g>'
        '<line x1="30" y1="26" x2="30" y2="76" stroke="ink" stroke-opacity="0.42" stroke-width="3" stroke-linecap="round"/>'
        '<path d="M32 28 L82 41 L32 54 Z" fill="accent" fill-opacity="0.72"/>'
        '<path d="M32 34 L60 41 L32 48 Z" fill="accent2" fill-opacity="0.8"/>'
        '<circle cx="30" cy="26" r="3.6" fill="accent2" fill-opacity="0.85"/>'
        '</g>'
    ),
    wide=(
        '<g><path d="M70 24 C 118 40, 182 40, 230 22" fill="none" stroke="ink" stroke-opacity="0.34" stroke-width="2.2"/><path d="M86 31 L100 30 L93 52 Z" fill="accent" fill-opacity="0.7"/><path d="M114 35 L128 35 L121 57 Z" fill="accent2" fill-opacity="0.78"/><path d="M142 37 L156 37 L149 59 Z" fill="accent" fill-opacity="0.62"/><path d="M170 36 L184 36 L177 58 Z" fill="accent2" fill-opacity="0.7"/><path d="M198 32 L212 31 L205 53 Z" fill="accent" fill-opacity="0.55"/></g>'
    )
))

# ── level-meter ─ music, gig, karaoke ────────────────────────────────────────
# Bars rather than waves: tide-rule already owns the wave, and one name for one
# mechanic goes for drawings too.
BANK.append(M(
    "level-meter", "subject", "band",
    ["gathering", "day_of", "series"],
    ["music", "gig", "concert", "karaoke", "band", "playlist", "dance", "club night", "jam"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(14,16)">'
        '<rect x="0" y="10" width="4" height="14" rx="2" fill="accent" fill-opacity="0.28"/>'
        '<rect x="8" y="2" width="4" height="22" rx="2" fill="accent" fill-opacity="0.2"/>'
        '<rect x="16" y="13" width="4" height="11" rx="2" fill="accent2" fill-opacity="0.3"/>'
        '<rect x="24" y="6" width="4" height="18" rx="2" fill="accent" fill-opacity="0.16"/>'
        '</g>'
        '<g transform="translate(70,60)">'
        '<rect x="0" y="6" width="4" height="18" rx="2" fill="accent2" fill-opacity="0.26"/>'
        '<rect x="8" y="14" width="4" height="10" rx="2" fill="accent" fill-opacity="0.22"/>'
        '<rect x="16" y="0" width="4" height="24" rx="2" fill="accent2" fill-opacity="0.18"/>'
        '</g>'
        '<g transform="translate(30,88)">'
        '<rect x="0" y="4" width="4" height="16" rx="2" fill="accent" fill-opacity="0.18"/>'
        '<rect x="8" y="11" width="4" height="9" rx="2" fill="accent2" fill-opacity="0.22"/>'
        '</g>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<rect x="24" y="44" width="9" height="30" rx="4.5" fill="accent" fill-opacity="0.6"/>'
        '<rect x="37" y="30" width="9" height="44" rx="4.5" fill="accent" fill-opacity="0.8"/>'
        '<rect x="50" y="38" width="9" height="36" rx="4.5" fill="accent2" fill-opacity="0.85"/>'
        '<rect x="63" y="26" width="9" height="48" rx="4.5" fill="accent2" fill-opacity="0.6"/>'
        '<line x1="20" y1="76" x2="78" y2="76" stroke="ink" stroke-opacity="0.24" stroke-width="1.8" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g><rect x="76" y="52" width="10" height="26" rx="5" fill="accent" fill-opacity="0.42"/><rect x="94" y="40" width="10" height="38" rx="5" fill="accent" fill-opacity="0.6"/><rect x="112" y="30" width="10" height="48" rx="5" fill="accent2" fill-opacity="0.72"/><rect x="130" y="18" width="10" height="60" rx="5" fill="accent" fill-opacity="0.85"/><rect x="148" y="34" width="10" height="44" rx="5" fill="accent2" fill-opacity="0.85"/><rect x="166" y="24" width="10" height="54" rx="5" fill="accent" fill-opacity="0.7"/><rect x="184" y="44" width="10" height="34" rx="5" fill="accent2" fill-opacity="0.55"/><rect x="202" y="56" width="10" height="22" rx="5" fill="accent" fill-opacity="0.4"/><line x1="70" y1="80" x2="222" y2="80" stroke="ink" stroke-opacity="0.24" stroke-width="2" stroke-linecap="round"/></g>'
    )
))

# ── reel-frame ─ film night ──────────────────────────────────────────────────
BANK.append(M(
    "reel-frame", "subject", "band",
    ["gathering", "series"],
    ["movie", "film", "cinema", "screening", "watch", "premiere", "documentary", "series night"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(10,14)">'
        '<rect x="0" y="0" width="7" height="9" rx="2" fill="ink" fill-opacity="0.12"/>'
        '<rect x="0" y="16" width="7" height="9" rx="2" fill="ink" fill-opacity="0.12"/>'
        '<rect x="0" y="32" width="7" height="9" rx="2" fill="ink" fill-opacity="0.12"/>'
        '</g>'
        '<rect x="26" y="18" width="34" height="24" rx="3" fill="accent" fill-opacity="0.22"/>'
        '<g transform="translate(84,54)">'
        '<rect x="0" y="0" width="7" height="9" rx="2" fill="ink" fill-opacity="0.1"/>'
        '<rect x="0" y="16" width="7" height="9" rx="2" fill="ink" fill-opacity="0.1"/>'
        '</g>'
        '<rect x="34" y="70" width="30" height="21" rx="3" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    # A frame with the play mark inside it: two shapes, one object.
    figure=(
        '<g>'
        '<rect x="18" y="28" width="64" height="44" rx="8" fill="accent" fill-opacity="0.6"/>'
        '<rect x="24" y="34" width="52" height="32" rx="5" fill="surface" fill-opacity="0.55"/>'
        '<path d="M44 41 L61 50 L44 59 Z" fill="accent2" fill-opacity="0.95"/>'
        '<circle cx="22" cy="32" r="2.2" fill="surface"/>'
        '<circle cx="78" cy="68" r="2.2" fill="surface"/>'
        '</g>'
    ),
    wide=(
        '<g><g transform="translate(150,50)"><rect x="-38" y="-24" width="76" height="48" rx="8" fill="accent" fill-opacity="0.6"/><rect x="-32" y="-18" width="64" height="36" rx="5" fill="surface" fill-opacity="0.55"/><path d="M-8 -9 L12 0 L-8 9 Z" fill="accent2" fill-opacity="0.95"/></g><rect x="76" y="34" width="26" height="32" rx="5" fill="accent2" fill-opacity="0.3"/><rect x="198" y="34" width="26" height="32" rx="5" fill="accent" fill-opacity="0.26"/><g fill="ink" fill-opacity="0.14"><rect x="70" y="14" width="7" height="9" rx="2"/><rect x="94" y="14" width="7" height="9" rx="2"/><rect x="118" y="14" width="7" height="9" rx="2"/><rect x="142" y="14" width="7" height="9" rx="2"/><rect x="166" y="14" width="7" height="9" rx="2"/><rect x="190" y="14" width="7" height="9" rx="2"/><rect x="214" y="14" width="7" height="9" rx="2"/><rect x="70" y="78" width="7" height="9" rx="2"/><rect x="94" y="78" width="7" height="9" rx="2"/><rect x="118" y="78" width="7" height="9" rx="2"/><rect x="142" y="78" width="7" height="9" rx="2"/><rect x="166" y="78" width="7" height="9" rx="2"/><rect x="190" y="78" width="7" height="9" rx="2"/><rect x="214" y="78" width="7" height="9" rx="2"/></g></g>'
    )
))

# ── finish-check ─ running, racing, training ─────────────────────────────────
BANK.append(M(
    "finish-check", "subject", "band",
    ["series", "day_of", "log"],
    ["run", "race", "marathon", "training", "5k", "fitness", "workout", "cycle", "challenge"],
    "geometric",
    ground=(
        '<g>'
        '<g transform="translate(14,18)">'
        '<rect x="0" y="0" width="8" height="8" fill="ink" fill-opacity="0.14"/>'
        '<rect x="8" y="8" width="8" height="8" fill="ink" fill-opacity="0.14"/>'
        '</g>'
        '<g transform="translate(72,30)">'
        '<rect x="0" y="0" width="8" height="8" fill="accent" fill-opacity="0.22"/>'
        '<rect x="8" y="8" width="8" height="8" fill="accent" fill-opacity="0.22"/>'
        '</g>'
        '<g transform="translate(40,74)">'
        '<rect x="0" y="0" width="8" height="8" fill="accent2" fill-opacity="0.24"/>'
        '<rect x="8" y="8" width="8" height="8" fill="accent2" fill-opacity="0.24"/>'
        '</g>'
        '<path d="M0 58 C 26 50, 60 66, 120 56" fill="none" stroke="ink" stroke-opacity="0.13" stroke-width="1.5"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<line x1="28" y1="26" x2="28" y2="76" stroke="ink" stroke-opacity="0.42" stroke-width="3" stroke-linecap="round"/>'
        '<g transform="translate(30,30)">'
        '<rect x="0" y="0" width="42" height="26" rx="3" fill="surface" fill-opacity="0.9"/>'
        '<rect x="0" y="0" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '<rect x="21" y="0" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '<rect x="10.5" y="8.6" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '<rect x="31.5" y="8.6" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '<rect x="0" y="17.2" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '<rect x="21" y="17.2" width="10.5" height="8.6" fill="accent" fill-opacity="0.95"/>'
        '</g>'
        '</g>'
    ),
    wide=(
        '<g><line x1="88" y1="16" x2="88" y2="84" stroke="ink" stroke-opacity="0.42" stroke-width="3.4" stroke-linecap="round"/><g transform="translate(90,26)"><rect x="0" y="0" width="72" height="40" rx="3" fill="surface" fill-opacity="0.85"/><g fill="accent" fill-opacity="0.9"><rect x="0" y="0" width="18" height="10"/><rect x="36" y="0" width="18" height="10"/><rect x="18" y="10" width="18" height="10"/><rect x="54" y="10" width="18" height="10"/><rect x="0" y="20" width="18" height="10"/><rect x="36" y="20" width="18" height="10"/><rect x="18" y="30" width="18" height="10"/><rect x="54" y="30" width="18" height="10"/></g></g><g fill="accent2" fill-opacity="0.45"><rect x="176" y="44" width="9" height="9"/><rect x="194" y="53" width="9" height="9"/><rect x="212" y="44" width="9" height="9"/></g></g>'
    )
))

# ── lantern-string ─ markets, fairs, summer evenings ─────────────────────────
# A lantern RISES, which is why this one floats rather than falls.
BANK.append(M(
    "lantern-string", "subject", "band",
    ["gathering", "day_of", "trip"],
    ["festival", "market", "fair", "fundraiser", "popup", "street", "block party",
     "summer evening", "lights"],
    "organic",
    motion={"effect": "float", "seconds": 24, "count": 4},
    ground=(
        '<g>'
        '<path d="M0 16 C 30 34, 62 34, 120 14" fill="none" stroke="ink" stroke-opacity="0.16" stroke-width="1.3"/>'
        '<ellipse cx="24" cy="30" rx="5" ry="6.4" fill="accent" fill-opacity="0.3"/>'
        '<ellipse cx="52" cy="34" rx="4.4" ry="5.6" fill="accent2" fill-opacity="0.32"/>'
        '<ellipse cx="82" cy="30" rx="5" ry="6.4" fill="accent" fill-opacity="0.24"/>'
        '<path d="M0 76 C 34 94, 68 92, 120 72" fill="none" stroke="ink" stroke-opacity="0.13" stroke-width="1.3"/>'
        '<ellipse cx="36" cy="91" rx="4.6" ry="5.8" fill="accent2" fill-opacity="0.24"/>'
        '<ellipse cx="70" cy="92" rx="4.2" ry="5.4" fill="accent" fill-opacity="0.2"/>'
        '</g>'
    ),
    figure=(
        '<g>'
        '<line x1="50" y1="20" x2="50" y2="29" stroke="ink" stroke-opacity="0.4" stroke-width="2.2" stroke-linecap="round"/>'
        '<rect x="38" y="29" width="24" height="5" rx="2.5" fill="ink" fill-opacity="0.45"/>'
        '<path d="M40 33 C 30 40, 30 58, 40 65 L60 65 C 70 58, 70 40, 60 33 Z" fill="accent" fill-opacity="0.9"/>'
        '<path d="M43 37 C 36 42, 36 56, 43 61 L57 61 C 64 56, 64 42, 57 37 Z" fill="accent2" fill-opacity="0.95"/>'
        '<line x1="36" y1="46" x2="64" y2="46" stroke="surface" stroke-opacity="0.55" stroke-width="1.8"/>'
        '<rect x="40" y="64" width="20" height="5" rx="2.5" fill="ink" fill-opacity="0.45"/>'
        '<line x1="50" y1="69" x2="50" y2="79" stroke="accent2" stroke-opacity="0.85" stroke-width="2.6" stroke-linecap="round"/>'
        '</g>'
    ),
    wide=(
        '<g><path d="M68 18 C 118 40, 182 40, 232 16" fill="none" stroke="ink" stroke-opacity="0.32" stroke-width="2"/><g transform="translate(104,44) scale(0.6)"><path d="M-8 -12 C -17 -5, -17 12, -8 19 L8 19 C 17 12, 17 -5, 8 -12 Z" fill="accent" fill-opacity="0.62"/><path d="M-5 -8 C -11 -3, -11 9, -5 14 L5 14 C 11 9, 11 -3, 5 -8 Z" fill="accent2" fill-opacity="0.72"/></g><g transform="translate(150,52) scale(0.86)"><line x1="0" y1="-14" x2="0" y2="-9" stroke="ink" stroke-opacity="0.35" stroke-width="2.4" stroke-linecap="round"/><path d="M-9 -13 C -18 -6, -18 12, -9 19 L9 19 C 18 12, 18 -6, 9 -13 Z" fill="accent" fill-opacity="0.68"/><path d="M-6 -9 C -12 -4, -12 9, -6 14 L6 14 C 12 9, 12 -4, 6 -9 Z" fill="accent2" fill-opacity="0.8"/><line x1="-14" y1="9" x2="14" y2="9" stroke="surface" stroke-opacity="0.5" stroke-width="1.8"/></g><g transform="translate(196,44) scale(0.6)"><path d="M-8 -12 C -17 -5, -17 12, -8 19 L8 19 C 17 12, 17 -5, 8 -12 Z" fill="accent2" fill-opacity="0.58"/><path d="M-5 -8 C -11 -3, -11 9, -5 14 L5 14 C 11 9, 11 -3, 5 -8 Z" fill="accent" fill-opacity="0.68"/></g></g>'
    )
))

# ── snow-fall ─ winter, holidays, ski ────────────────────────────────────────
BANK.append(M(
    "snow-fall", "subject", "band",
    ["gathering", "trip", "day_of"],
    ["winter", "snow", "holiday", "christmas", "ski", "sledding", "cocoa", "december", "cosy"],
    "organic",
    motion={"effect": "fall", "seconds": 22, "count": 5},
    ground=(
        '<g>'
        '<g transform="translate(24,22)" stroke="accent" stroke-opacity="0.26" stroke-width="1.6" stroke-linecap="round">'
        '<line x1="0" y1="-7" x2="0" y2="7"/><line x1="-6" y1="-3.5" x2="6" y2="3.5"/><line x1="-6" y1="3.5" x2="6" y2="-3.5"/>'
        '</g>'
        '<g transform="translate(84,48)" stroke="accent2" stroke-opacity="0.28" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="0" y1="-5.5" x2="0" y2="5.5"/><line x1="-4.8" y1="-2.8" x2="4.8" y2="2.8"/><line x1="-4.8" y1="2.8" x2="4.8" y2="-2.8"/>'
        '</g>'
        '<g transform="translate(46,86)" stroke="accent" stroke-opacity="0.2" stroke-width="1.5" stroke-linecap="round">'
        '<line x1="0" y1="-6" x2="0" y2="6"/><line x1="-5.2" y1="-3" x2="5.2" y2="3"/><line x1="-5.2" y1="3" x2="5.2" y2="-3"/>'
        '</g>'
        '<circle cx="102" cy="14" r="2.4" fill="accent2" fill-opacity="0.24"/>'
        '<circle cx="10" cy="66" r="2.2" fill="accent" fill-opacity="0.2"/>'
        '<circle cx="66" cy="60" r="1.9" fill="accent2" fill-opacity="0.2"/>'
        '</g>'
    ),
    # One flake, drawn thick enough to hold at sprite size.
    figure=(
        '<g transform="translate(50,50)">'
        '<g stroke="accent" stroke-opacity="0.85" stroke-width="4.2" stroke-linecap="round">'
        '<line x1="0" y1="-24" x2="0" y2="24"/>'
        '<line x1="-20.8" y1="-12" x2="20.8" y2="12"/>'
        '<line x1="-20.8" y1="12" x2="20.8" y2="-12"/>'
        '</g>'
        '<g stroke="accent2" stroke-opacity="0.9" stroke-width="3" stroke-linecap="round">'
        '<line x1="0" y1="-24" x2="-6.5" y2="-16"/><line x1="0" y1="-24" x2="6.5" y2="-16"/>'
        '<line x1="0" y1="24" x2="-6.5" y2="16"/><line x1="0" y1="24" x2="6.5" y2="16"/>'
        '<line x1="-20.8" y1="-12" x2="-20" y2="-3"/><line x1="20.8" y1="12" x2="20" y2="3"/>'
        '<line x1="-20.8" y1="12" x2="-20" y2="3"/><line x1="20.8" y1="-12" x2="20" y2="-3"/>'
        '</g>'
        '<circle cx="0" cy="0" r="5" fill="accent2" fill-opacity="0.95"/>'
        '</g>'
    ),
    wide=(
        '<g><g transform="translate(150,50) scale(0.8)"><g stroke="accent" stroke-opacity="0.85" stroke-width="4.2" stroke-linecap="round"><line x1="0" y1="-24" x2="0" y2="24"/><line x1="-20.8" y1="-12" x2="20.8" y2="12"/><line x1="-20.8" y1="12" x2="20.8" y2="-12"/></g><g stroke="accent2" stroke-opacity="0.9" stroke-width="3" stroke-linecap="round"><line x1="0" y1="-24" x2="-6.5" y2="-16"/><line x1="0" y1="-24" x2="6.5" y2="-16"/><line x1="0" y1="24" x2="-6.5" y2="16"/><line x1="0" y1="24" x2="6.5" y2="16"/></g><circle cx="0" cy="0" r="5" fill="accent2" fill-opacity="0.95"/></g><g transform="translate(96,40) scale(0.42)" stroke="accent" stroke-opacity="0.55" stroke-width="4.6" stroke-linecap="round"><line x1="0" y1="-24" x2="0" y2="24"/><line x1="-20.8" y1="-12" x2="20.8" y2="12"/><line x1="-20.8" y1="12" x2="20.8" y2="-12"/></g><g transform="translate(206,62) scale(0.34)" stroke="accent2" stroke-opacity="0.5" stroke-width="5" stroke-linecap="round"><line x1="0" y1="-24" x2="0" y2="24"/><line x1="-20.8" y1="-12" x2="20.8" y2="12"/><line x1="-20.8" y1="12" x2="20.8" y2="-12"/></g></g>'
    )
))

for m in BANK:
    with open(os.path.join(OUT, m["id"] + ".json"), "w", encoding="utf-8", newline="") as f:
        json.dump(m, f, indent=2, ensure_ascii=False)
        f.write("\n")

print(f"wrote {len(BANK)} entries to {OUT}/")
for m in BANK:
    mo = m.get("motion")
    print(f"  {m['id']:16s} {m['tags']['language']:10s} "
          f"{'motion=' + mo['effect'] if mo else '':14s} {','.join(m['tags']['archetypes'])}")
