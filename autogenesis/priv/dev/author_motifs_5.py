#!/usr/bin/env python3
"""Bank tranche 5. 32 -> 50.

Everything tranches 1-4 paid for, still standing: figure AND figure_wide on
every entry; `ink` for lines, never for filled shapes; the card shows y 24..76
of the 100-box and a bold hero shows x 67..233 of the 300-wide one; `motion`
only on a figure that reads as ONE OBJECT alone at sprite size; keywords checked
against the whole corpus AND for breadth before authoring, because a word that
collides with nothing can still be wrong ("class", "catch", "march").

NEW THIS TRANCHE — THE DRAWING IS WRITTEN ONCE. Every earlier script spelled the
figure out twice, once for `figure` and again inside `wide`, and kept them in
step by hand. They drifted: tranche 2 shipped eight entries whose wide layer did
not exist at all. Here an entry supplies ONE `draw(transform)` and the wide
composes itself — the bold copy plus two faded ghosts in swapped roles. The two
layers cannot disagree, and a fix to the drawing is one edit.
"""
import json, os, re, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "bank5"
os.makedirs(OUT, exist_ok=True)
BANK = []


def ghost(draw, tx, ty, sc, a, b, op):
    """The same drawing, quieter and in swapped roles — the hero's two echoes.

    The faintness is ONE `opacity` on the group, not a rewrite of every
    fill-opacity inside it. The first version rewrote them, and on any element
    carrying `fill="surface"` it appended a SECOND fill-opacity beside the one
    already there — a duplicate attribute, which is not valid XML. Nine of
    eighteen heroes came back as a broken-image icon and every check before the
    render had passed, because `svg_for/5` returns a string either way.
    """
    g = draw(f"translate({tx},{ty}) scale({sc})")
    g = g.replace('"accent2"', '"@B@"').replace('"accent"', f'"{a}"')
    return f'<g opacity="{op}">' + g.replace('"@B@"', f'"{b}"') + '</g>'


def M(id, archetypes, keywords, language, ground, draw, scale=1.0,
      lg=(92, 52, 0.56), rg=(212, 52, 0.48), motion=None, box=(120, 120), gw=0.9):
    figure = draw("translate(50,50)")
    wide = ("<g>"
            + ghost(draw, lg[0], lg[1], lg[2], "accent2", "accent", 0.45)
            + ghost(draw, rg[0], rg[1], rg[2], "accent", "accent2", 0.4)
            + draw(f"translate(150,50) scale({scale})")
            + "</g>")
    layers = [{"role": "ground", "kind": "tile",
               "box": {"w": box[0], "h": box[1]}, "weight": gw, "svg": ground},
              {"role": "figure", "kind": "scale", "box": {"w": 100, "h": 100},
               "weight": 1.0, "anchor": "center", "svg": figure},
              {"role": "figure_wide", "kind": "scale", "box": {"w": 300, "h": 100},
               "weight": 1.0, "anchor": "center", "svg": wide}]
    out = {"id": id}
    if motion:
        out["motion"] = motion
    out.update({"variant": "subject", "card": {"panel": "band"},
                "tags": {"archetypes": archetypes, "keywords": keywords,
                         "language": language},
                "layers": layers})
    BANK.append(out)
    return out


def tile(a, b, c, d1=(104, 22), d2=(12, 68)):
    """Three quiet marks and two dots — the ground grammar the corpus already has."""
    return ('<g>'
            f'<g transform="translate(24,26)">{a}</g>'
            f'<g transform="translate(84,62)">{b}</g>'
            f'<g transform="translate(46,94)">{c}</g>'
            f'<circle cx="{d1[0]}" cy="{d1[1]}" r="2.8" fill="accent" fill-opacity="0.22"/>'
            f'<circle cx="{d2[0]}" cy="{d2[1]}" r="2.6" fill="accent2" fill-opacity="0.2"/>'
            '</g>')


# ── candle-glow ─ faith and holiday observances ──────────────────────────────
M("candle-glow", ["gathering", "day_of", "series"],
  ["diwali", "eid", "iftar", "hanukkah", "vigil", "prayer", "ramadan", "observance"],
  "organic",
  tile('<path d="M0 -7 C 3 -3, 3 1, 0 5 C -3 1, -3 -3, 0 -7 Z" fill="accent" fill-opacity="0.26"/>',
       '<path d="M0 -6 C 2.6 -2.6, 2.6 0.8, 0 4.4 C -2.6 0.8, -2.6 -2.6, 0 -6 Z" fill="accent2" fill-opacity="0.26"/>',
       '<circle cx="0" cy="0" r="4.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.8"/>'),
  lambda t: (f'<g transform="{t}">'
             '<rect x="-7.5" y="-2" width="15" height="26" rx="3" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-9.5" y="-5" width="19" height="6" rx="3" fill="accent2" fill-opacity="0.95"/>'
             '<rect x="-1.2" y="-11" width="2.4" height="7" rx="1.2" fill="accent" fill-opacity="0.9"/>'
             '<path d="M0 -26 C 6 -19, 6 -13, 0 -10 C -6 -13, -6 -19, 0 -26 Z" fill="accent2" fill-opacity="0.95"/>'
             '<path d="M0 -21 C 2.6 -17.4, 2.6 -14, 0 -12.4 C -2.6 -14, -2.6 -17.4, 0 -21 Z" fill="surface"/>'
             '</g>'))

# ── placard-raise ─ civic, campaigning ───────────────────────────────────────
# NOT "march": it is a MONTH, and a brief that says "March 5th" splits to
# {march, 5th}. The word collides with nothing in the corpus and would still
# have fired on a twelfth of every date in the product.
M("placard-raise", ["gathering", "day_of", "series"],
  ["rally", "protest", "campaign", "town hall", "canvass", "petition", "picket",
   "activism"],
  "geometric",
  tile('<rect x="-8" y="-7" width="16" height="11" rx="1.8" fill="accent" fill-opacity="0.26"/><rect x="-1" y="4" width="2" height="8" fill="accent" fill-opacity="0.22"/>',
       '<rect x="-7" y="-6" width="14" height="10" rx="1.6" fill="accent2" fill-opacity="0.26"/><rect x="-1" y="4" width="2" height="7" fill="accent2" fill-opacity="0.22"/>',
       '<rect x="-6" y="-5" width="12" height="9" rx="1.4" fill="ink" fill-opacity="0.12"/>'),
  lambda t: (f'<g transform="{t}">'
             '<g transform="translate(13,-3) rotate(15)">'
             '<rect x="-2.4" y="-10" width="4.8" height="22" rx="2.2" fill="accent2" fill-opacity="0.9"/>'
             '<rect x="-15" y="-27" width="30" height="18" rx="3" fill="accent2" fill-opacity="0.9"/></g>'
             '<g transform="rotate(-7)">'
             '<rect x="-2.8" y="-4" width="5.6" height="30" rx="2.6" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-23" y="-27" width="46" height="25" rx="4" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-17" y="-21" width="34" height="4.6" rx="2.3" fill="surface"/>'
             '<rect x="-17" y="-13" width="23" height="4.6" rx="2.3" fill="surface"/></g>'
             '</g>'))

# ── sail-tack ─ sailing ──────────────────────────────────────────────────────
M("sail-tack", ["trip", "day_of", "series"],
  ["sailing", "sail", "regatta", "yacht", "marina", "harbour", "dinghy", "mooring"],
  "organic",
  tile('<path d="M-6 8 L0 -8 L6 8 Z" fill="accent" fill-opacity="0.24"/>',
       '<path d="M-5 7 L0 -7 L5 7 Z" fill="accent2" fill-opacity="0.26"/>',
       '<path d="M-8 0 C -4 -3, 4 3, 8 0" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.6" stroke-linecap="round"/>'),
  lambda t: (f'<g transform="{t}">'
             '<path d="M-3 -26 L-3 8 L-22 8 Z" fill="accent2" fill-opacity="0.9"/>'
             '<path d="M2 -22 L2 8 L20 8 Z" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-1.6" y="-27" width="3.2" height="36" rx="1.4" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-27 11 L27 11 L19 22 L-19 22 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-27 11 L27 11 L25 14 L-25 14 Z" fill="surface" fill-opacity="0.55"/>'
             '</g>'))

# ── chess-file ─ chess and cards clubs ───────────────────────────────────────
M("chess-file", ["series", "gathering", "decision"],
  ["chess", "pawn", "backgammon", "dominoes", "mahjong", "cribbage", "draughts",
   "checkmate"],
  "organic",
  tile('<circle cx="0" cy="-5" r="3.6" fill="accent" fill-opacity="0.26"/><path d="M-5 8 L5 8 L3 1 L-3 1 Z" fill="accent" fill-opacity="0.24"/>',
       '<circle cx="0" cy="-4" r="3.2" fill="accent2" fill-opacity="0.26"/><path d="M-4.4 7 L4.4 7 L2.6 1 L-2.6 1 Z" fill="accent2" fill-opacity="0.24"/>',
       '<rect x="-5" y="-5" width="10" height="10" rx="1.4" fill="ink" fill-opacity="0.11"/>'),
  lambda t: (f'<g transform="{t}">'
             '<g transform="translate(15,4) scale(0.7)">'
             '<circle cx="0" cy="-17" r="8.4" fill="accent2" fill-opacity="0.9"/>'
             '<path d="M-5 -10 L5 -10 L7 -4 L-7 -4 Z" fill="accent2" fill-opacity="0.9"/>'
             '<path d="M-6 -4 L6 -4 L9 14 L-9 14 Z" fill="accent2" fill-opacity="0.9"/>'
             '<rect x="-13" y="14" width="26" height="7" rx="3" fill="accent2" fill-opacity="0.9"/></g>'
             '<g transform="translate(-7,0)">'
             '<circle cx="0" cy="-17" r="8.4" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-5 -10 L5 -10 L7 -4 L-7 -4 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-6 -4 L6 -4 L9 15 L-9 15 Z" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-13" y="15" width="26" height="7" rx="3" fill="accent" fill-opacity="0.9"/></g>'
             '</g>'))

# ── note-staff ─ choir and orchestra ─────────────────────────────────────────
# A note RISES off the staff, so this one floats.
M("note-staff", ["series", "gathering", "day_of"],
  ["choir", "orchestra", "rehearsal", "choral", "recital", "ensemble", "strings",
   "singing"],
  "organic",
  tile('<ellipse cx="-3" cy="6" rx="4.4" ry="3.4" transform="rotate(-20 -3 6)" fill="accent" fill-opacity="0.26"/><rect x="0.6" y="-8" width="1.8" height="14" fill="accent" fill-opacity="0.24"/>',
       '<ellipse cx="-3" cy="5" rx="4" ry="3.2" transform="rotate(-20 -3 5)" fill="accent2" fill-opacity="0.26"/><rect x="0.4" y="-7" width="1.8" height="12" fill="accent2" fill-opacity="0.24"/>',
       '<line x1="-9" y1="-3" x2="9" y2="-3" stroke="ink" stroke-opacity="0.13" stroke-width="1.5"/><line x1="-9" y1="3" x2="9" y2="3" stroke="ink" stroke-opacity="0.13" stroke-width="1.5"/>'),
  motion={"effect": "float", "seconds": 30, "count": 4},
  draw=lambda t: (f'<g transform="{t}">'
                  '<ellipse cx="-9" cy="14" rx="11" ry="8.4" transform="rotate(-22 -9 14)" fill="accent" fill-opacity="0.9"/>'
                  '<rect x="0" y="-24" width="4.4" height="39" fill="accent" fill-opacity="0.9"/>'
                  '<path d="M4.4 -24 C 16 -18, 20 -10, 15 0 C 16 -9, 11 -14, 4.4 -16 Z" fill="accent2" fill-opacity="0.95"/>'
                  '<path d="M4.4 -13 C 14 -8, 17 -2, 13 6 C 14 -1, 10 -5, 4.4 -6 Z" fill="accent2" fill-opacity="0.7"/>'
                  '</g>'))

# ── stage-curtain ─ theatre ──────────────────────────────────────────────────
M("stage-curtain", ["day_of", "gathering", "trip"],
  ["theatre", "theater", "matinee", "panto", "playhouse", "drama", "musical",
   "stage"],
  "organic",
  tile('<path d="M-7 -8 C -5 -1, -6 4, -8 8 L-2 8 C -1 3, -1 -2, -2 -8 Z" fill="accent" fill-opacity="0.26"/>',
       '<path d="M7 -7 C 5 -1, 6 3, 8 7 L2 7 C 1 3, 1 -2, 2 -7 Z" fill="accent2" fill-opacity="0.26"/>',
       '<rect x="-8" y="-4" width="16" height="4" rx="1.6" fill="ink" fill-opacity="0.12"/>'),
  lambda t: (f'<g transform="{t}">'
             '<path d="M-32 -20 L-13 -20 C -10 -4, -14 8, -20 24 L-32 24 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M32 -20 L13 -20 C 10 -4, 14 8, 20 24 L32 24 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-24 -20 C -22 -4, -24 10, -27 24" fill="none" stroke="surface" stroke-opacity="0.42" stroke-width="2.4"/>'
             '<path d="M24 -20 C 22 -4, 24 10, 27 24" fill="none" stroke="surface" stroke-opacity="0.42" stroke-width="2.4"/>'
             '<path d="M-34 -26 L34 -26 L34 -18 C 20 -12, -20 -12, -34 -18 Z" fill="accent2" fill-opacity="0.95"/>'
             '<path d="M0 -6 L3.4 1 L11 2 L5.4 7.4 L7 15 L0 11.4 L-7 15 L-5.4 7.4 L-11 2 L-3.4 1 Z" fill="accent2" fill-opacity="0.8"/>'
             '</g>'))

# ── yarn-loop ─ knitting and sewing ──────────────────────────────────────────
M("yarn-loop", ["series", "log", "gathering"],
  ["knitting", "crochet", "sewing", "stitch", "quilt", "yarn", "mending",
   "haberdashery"],
  "organic",
  tile('<circle cx="0" cy="0" r="7" fill="accent" fill-opacity="0.24"/><path d="M-7 -2 C -2 2, 2 -2, 7 2" fill="none" stroke="surface-alt" stroke-width="1.6"/>',
       '<circle cx="0" cy="0" r="6" fill="accent2" fill-opacity="0.26"/>',
       '<path d="M-8 2 C -4 -4, 4 8, 8 2" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.6" stroke-linecap="round"/>'),
  lambda t: (f'<g transform="{t}">'
             '<g transform="rotate(-24)">'
             '<rect x="-2" y="-26" width="4" height="42" rx="2" fill="accent2" fill-opacity="0.9"/>'
             '<circle cx="0" cy="-27" r="3.4" fill="accent2" fill-opacity="0.95"/></g>'
             '<g transform="rotate(24)">'
             '<rect x="-2" y="-26" width="4" height="42" rx="2" fill="accent2" fill-opacity="0.75"/>'
             '<circle cx="0" cy="-27" r="3.4" fill="accent2" fill-opacity="0.8"/></g>'
             '<circle cx="0" cy="6" r="18" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-17 1 C -8 8, 6 -3, 17 3" fill="none" stroke="surface" stroke-opacity="0.5" stroke-width="2.6" stroke-linecap="round"/>'
             '<path d="M-15 11 C -6 17, 7 6, 16 12" fill="none" stroke="surface" stroke-opacity="0.5" stroke-width="2.6" stroke-linecap="round"/>'
             '<path d="M-10 -8 C -4 0, -2 12, -7 21" fill="none" stroke="surface" stroke-opacity="0.34" stroke-width="2.2" stroke-linecap="round"/>'
             '</g>'))


# ── desk-lamp ─ coworking and focus sessions ─────────────────────────────────
M("desk-lamp", ["log", "series", "day_of"],
  ["coworking", "focus session", "work session", "sprint day", "hackathon",
   "admin", "deadline", "desk"],
  "geometric",
  tile('<path d="M-6 -6 L6 -6 L3 2 L-3 2 Z" fill="accent" fill-opacity="0.26"/><rect x="-7" y="7" width="14" height="3" rx="1.4" fill="accent" fill-opacity="0.2"/>',
       '<path d="M-5 -5 L5 -5 L2.6 2 L-2.6 2 Z" fill="accent2" fill-opacity="0.26"/><rect x="-6" y="6" width="12" height="2.6" rx="1.2" fill="accent2" fill-opacity="0.2"/>',
       '<rect x="-7" y="-2" width="14" height="4" rx="1.8" fill="ink" fill-opacity="0.12"/>'),
  lambda t: (f'<g transform="{t}">'
             '<rect x="-16" y="18" width="34" height="6" rx="3" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-2.4" y="-4" width="5" height="24" rx="2.4" fill="accent" fill-opacity="0.9" transform="rotate(11 0 8)"/>'
             '<rect x="-2.4" y="-19" width="5" height="18" rx="2.4" fill="accent" fill-opacity="0.9" transform="rotate(-30 0 -10)"/>'
             '<path d="M-18 -16 L0 -23 L8 -8 L-11 -4 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-16.5 -8.4 L-11.6 -10.2 L-8 -8 L-11 -4 Z" fill="accent2" fill-opacity="0.95"/>'
             '</g>'))

# ── mic-stand ─ talks, panels, open mic ──────────────────────────────────────
# NOT "talk", which is half of ordinary conversation, and NOT "stand up", which
# splits to two of the commonest words there are.
M("mic-stand", ["gathering", "day_of", "series"],
  ["open mic", "comedy", "lecture", "seminar", "panel", "keynote", "speaker",
   "symposium"],
  "geometric",
  tile('<rect x="-3.4" y="-8" width="6.8" height="11" rx="3.4" fill="accent" fill-opacity="0.26"/><rect x="-1" y="3" width="2" height="6" fill="accent" fill-opacity="0.22"/>',
       '<rect x="-3" y="-7" width="6" height="10" rx="3" fill="accent2" fill-opacity="0.26"/><rect x="-1" y="3" width="2" height="5" fill="accent2" fill-opacity="0.22"/>',
       '<circle cx="0" cy="0" r="4.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.8"/>'),
  lambda t: (f'<g transform="{t}">'
             '<rect x="-9" y="-26" width="18" height="30" rx="9" fill="accent" fill-opacity="0.9"/>'
             '<g stroke="surface" stroke-opacity="0.55" stroke-width="2" stroke-linecap="round">'
             '<line x1="-5" y1="-20" x2="5" y2="-20"/><line x1="-5" y1="-15" x2="5" y2="-15"/>'
             '<line x1="-5" y1="-10" x2="5" y2="-10"/></g>'
             '<rect x="-2.8" y="2" width="5.6" height="14" rx="2" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-15 24 L15 24 L9 16 L-9 16 Z" fill="accent2" fill-opacity="0.95"/>'
             '</g>'))

# ── pan-simmer ─ cooking and meal prep ───────────────────────────────────────
M("pan-simmer", ["series", "gathering", "log"],
  ["cooking", "cookery", "recipe", "meal prep", "batch cook", "cook", "bake off",
   "chef"],
  "organic",
  tile('<path d="M-7 -3 L7 -3 L5 6 L-5 6 Z" fill="accent" fill-opacity="0.26"/><rect x="-8" y="-6" width="16" height="3" rx="1.4" fill="accent" fill-opacity="0.22"/>',
       '<path d="M-6 -3 L6 -3 L4.4 5 L-4.4 5 Z" fill="accent2" fill-opacity="0.26"/><rect x="-7" y="-6" width="14" height="3" rx="1.4" fill="accent2" fill-opacity="0.22"/>',
       '<ellipse cx="0" cy="0" rx="7" ry="3.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.6"/>'),
  lambda t: (f'<g transform="{t}">'
             '<rect x="-26" y="-6" width="10" height="5.4" rx="2.6" fill="accent" fill-opacity="0.75"/>'
             '<rect x="16" y="-6" width="10" height="5.4" rx="2.6" fill="accent" fill-opacity="0.75"/>'
             '<path d="M-20 -8 L20 -8 L15 22 L-15 22 Z" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-24" y="-15" width="48" height="7" rx="3.4" fill="accent2" fill-opacity="0.95"/>'
             '<rect x="-3.4" y="-22" width="6.8" height="8" rx="3" fill="accent2" fill-opacity="0.95"/>'
             '<path d="M-16 4 L16 4 L14 12 L-14 12 Z" fill="surface" fill-opacity="0.3"/>'
             '</g>'))

# ── surf-curl ─ surfing, paddling, open water ────────────────────────────────
M("surf-curl", ["trip", "day_of", "series"],
  ["surf", "surfing", "paddle", "paddleboard", "kayak", "canoe", "snorkel",
   "wetsuit"],
  "organic",
  tile('<path d="M-8 4 C -3 -6, 4 -6, 8 0" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2" stroke-linecap="round"/>',
       '<path d="M-7 3 C -3 -5, 3 -5, 7 0" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="2" stroke-linecap="round"/>',
       '<path d="M-8 0 C -4 -3, 4 3, 8 0" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.6" stroke-linecap="round"/>'),
  lambda t: (f'<g transform="{t}">'
             '<path d="M-32 18 C -22 -12, 2 -26, 26 -16 C 14 -16, 0 -8, -6 6 C -10 14, -14 18, -22 20 Z" fill="accent" fill-opacity="0.9"/>'
             '<path d="M-14 12 C -8 -4, 4 -12, 18 -13 C 8 -8, 0 0, -4 12 Z" fill="accent2" fill-opacity="0.9"/>'
             '<circle cx="20" cy="-9" r="3.2" fill="accent2" fill-opacity="0.7"/>'
             '<circle cx="27" cy="-3" r="2.2" fill="accent" fill-opacity="0.55"/>'
             '<path d="M-32 22 C -18 17, 4 27, 26 21" fill="none" stroke="accent2" stroke-opacity="0.9" stroke-width="2.4" stroke-linecap="round"/>'
             '</g>'))

# ── court-net ─ racket sports ────────────────────────────────────────────────
M("court-net", ["series", "day_of", "gathering"],
  ["tennis", "padel", "badminton", "squash", "pickleball", "court", "doubles",
   "racket"],
  "geometric",
  tile('<ellipse cx="0" cy="-3" rx="5" ry="6" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2"/><rect x="-1" y="3" width="2" height="7" fill="accent" fill-opacity="0.22"/>',
       '<circle cx="0" cy="0" r="4.4" fill="accent2" fill-opacity="0.26"/>',
       '<ellipse cx="0" cy="-2" rx="4.4" ry="5.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.8"/>'),
  lambda t: (f'<g transform="{t}">'
             '<ellipse cx="-3" cy="-9" rx="15" ry="17" fill="none" stroke="accent" stroke-opacity="0.9" stroke-width="4.6"/>'
             '<g stroke="accent2" stroke-opacity="0.7" stroke-width="1.5">'
             '<line x1="-11" y1="-16" x2="-11" y2="-2"/><line x1="-6" y1="-22" x2="-6" y2="3"/>'
             '<line x1="-1" y1="-24" x2="-1" y2="4"/><line x1="4" y1="-22" x2="4" y2="3"/>'
             '<line x1="9" y1="-16" x2="9" y2="-2"/>'
             '<line x1="-16" y1="-16" x2="10" y2="-16"/><line x1="-17" y1="-10" x2="11" y2="-10"/>'
             '<line x1="-16" y1="-4" x2="10" y2="-4"/></g>'
             '<rect x="-6" y="6" width="6" height="19" rx="3" fill="accent" fill-opacity="0.9" transform="rotate(9 -3 14)"/>'
             '<circle cx="19" cy="16" r="6.4" fill="accent2" fill-opacity="0.95"/>'
             '</g>'))


# ── climb-hold ─ climbing and bouldering ─────────────────────────────────────
# TWO DRAWS WASTED HERE and both failed the same way: a WALL is a rectangle, and
# a rectangle with marks on it reads as whatever rectangle the viewer knows —
# first a die, then a card. The gear is the subject that has its own outline.
M("climb-hold", ["series", "day_of", "trip"],
  ["climbing", "bouldering", "belay", "crag", "top rope", "abseil", "climbing wall",
   "harness"],
  "organic",
  tile('<rect x="-4" y="-8" width="8" height="16" rx="4" fill="none" stroke="accent" stroke-opacity="0.28" stroke-width="2"/>',
       '<rect x="-3.6" y="-7" width="7.2" height="14" rx="3.6" fill="none" stroke="accent2" stroke-opacity="0.28" stroke-width="1.9"/>',
       '<rect x="-3.4" y="-6" width="6.8" height="12" rx="3.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.8"/>'),
  lambda t: (f'<g transform="{t}">'
             '<g transform="translate(11,3) rotate(16)">'
             '<rect x="-10" y="-19" width="20" height="38" rx="10" fill="none" stroke="accent2" stroke-opacity="0.9" stroke-width="4.6"/>'
             '<rect x="7.4" y="-9" width="4.4" height="19" rx="2.2" fill="accent2" fill-opacity="0.9"/></g>'
             '<g transform="translate(-8,-2) rotate(-11)">'
             '<rect x="-13" y="-24" width="26" height="48" rx="13" fill="none" stroke="accent" stroke-opacity="0.9" stroke-width="6"/>'
             '<rect x="9.4" y="-12" width="5.6" height="24" rx="2.8" fill="accent" fill-opacity="0.9"/>'
             '<circle cx="0" cy="-19" r="3.4" fill="accent2" fill-opacity="0.95"/></g>'
             '</g>'))

# ── train-track ─ rail travel ────────────────────────────────────────────────
M("train-track", ["trip", "drive", "day_of"],
  ["train", "rail", "station", "sleeper", "interrail", "tram", "eurostar",
   "railway"],
  "geometric",
  tile('<rect x="-6" y="-8" width="12" height="14" rx="2.6" fill="accent" fill-opacity="0.26"/><rect x="-4" y="-5" width="8" height="5" rx="1.2" fill="surface-alt"/>',
       '<rect x="-5.4" y="-7" width="10.8" height="12" rx="2.4" fill="accent2" fill-opacity="0.26"/>',
       '<line x1="-10" y1="-2" x2="10" y2="-2" stroke="ink" stroke-opacity="0.13" stroke-width="1.6"/><line x1="-10" y1="3" x2="10" y2="3" stroke="ink" stroke-opacity="0.13" stroke-width="1.6"/>'),
  lambda t: (f'<g transform="{t}">'
             '<rect x="-19" y="-25" width="38" height="42" rx="7" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-13" y="-19" width="26" height="15" rx="3.4" fill="surface"/>'
             '<rect x="-13" y="1" width="26" height="6" rx="3" fill="accent2" fill-opacity="0.95"/>'
             '<circle cx="-11" cy="12" r="4" fill="accent2" fill-opacity="0.95"/>'
             '<circle cx="11" cy="12" r="4" fill="accent2" fill-opacity="0.95"/>'
             '<rect x="-24" y="19" width="48" height="4" rx="2" fill="accent" fill-opacity="0.62"/>'
             '<rect x="-15" y="23" width="5" height="4" rx="1.6" fill="accent" fill-opacity="0.45"/>'
             '<rect x="10" y="23" width="5" height="4" rx="1.6" fill="accent" fill-opacity="0.45"/>'
             '</g>'))

# ── cone-scoop ─ desserts and bake sales ─────────────────────────────────────
M("cone-scoop", ["gathering", "day_of", "trip"],
  ["ice cream", "gelato", "dessert", "sundae", "bake sale", "pudding", "sweets",
   "sorbet"],
  "organic",
  tile('<circle cx="0" cy="-4" r="4.4" fill="accent" fill-opacity="0.26"/><path d="M-4 -1 L4 -1 L0 8 Z" fill="accent" fill-opacity="0.22"/>',
       '<circle cx="0" cy="-3" r="4" fill="accent2" fill-opacity="0.26"/><path d="M-3.6 0 L3.6 0 L0 7 Z" fill="accent2" fill-opacity="0.22"/>',
       '<path d="M-4 -1 L4 -1 L0 7 Z" fill="ink" fill-opacity="0.11"/>'),
  lambda t: (f'<g transform="{t}">'
             '<path d="M-12 2 L12 2 L0 26 Z" fill="accent2" fill-opacity="0.9"/>'
             '<g stroke="surface" stroke-opacity="0.45" stroke-width="1.6">'
             '<line x1="-8" y1="6" x2="4" y2="20"/><line x1="-1" y1="4" x2="8" y2="12"/>'
             '<line x1="8" y1="6" x2="-4" y2="20"/><line x1="1" y1="4" x2="-8" y2="12"/></g>'
             '<circle cx="-6" cy="-4" r="11" fill="accent" fill-opacity="0.9"/>'
             '<circle cx="7" cy="-3" r="10" fill="accent" fill-opacity="0.9"/>'
             '<circle cx="0" cy="-16" r="10.4" fill="accent2" fill-opacity="0.95"/>'
             '<circle cx="-3" cy="-20" r="3" fill="surface" fill-opacity="0.5"/>'
             '</g>'))

# ── bottle-pour ─ tastings ───────────────────────────────────────────────────
M("bottle-pour", ["gathering", "day_of", "series"],
  ["wine", "tasting", "brewery", "vineyard", "beer", "cocktail", "distillery",
   "sommelier"],
  "geometric",
  tile('<rect x="-4" y="-2" width="8" height="11" rx="2" fill="accent" fill-opacity="0.26"/><rect x="-1.6" y="-9" width="3.2" height="7" fill="accent" fill-opacity="0.22"/>',
       '<rect x="-3.6" y="-2" width="7.2" height="10" rx="2" fill="accent2" fill-opacity="0.26"/><rect x="-1.4" y="-8" width="2.8" height="6" fill="accent2" fill-opacity="0.22"/>',
       '<path d="M-5 -5 L5 -5 L1 2 L1 7 L-1 7 L-1 2 Z" fill="ink" fill-opacity="0.12"/>'),
  lambda t: (f'<g transform="{t}">'
             '<g transform="translate(-9,0)">'
             '<rect x="-3.6" y="-26" width="7.2" height="13" rx="2" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-4.4" y="-27" width="8.8" height="4.4" rx="1.6" fill="accent2" fill-opacity="0.95"/>'
             '<path d="M-3.6 -14 C -3.6 -9, -11 -8, -11 0 L11 0 C 11 -8, 3.6 -9, 3.6 -14 Z" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-11" y="-1" width="22" height="25" rx="3.4" fill="accent" fill-opacity="0.9"/>'
             '<rect x="-11" y="6" width="22" height="11" fill="accent2" fill-opacity="0.95"/></g>'
             '<g transform="translate(17,4)">'
             '<path d="M-9 -18 L9 -18 C 9 -8, 5 -3, 1 -2 L1 14 L7 14 L7 18 L-7 18 L-7 14 L-1 14 L-1 -2 C -5 -3, -9 -8, -9 -18 Z" fill="accent2" fill-opacity="0.8"/>'
             '<path d="M-8 -12 L8 -12 C 7 -7, 4 -4, 0 -4 C -4 -4, -7 -7, -8 -12 Z" fill="accent" fill-opacity="0.9"/></g>'
             '</g>'))

# ── puzzle-piece ─ puzzles and escape rooms ──────────────────────────────────
# A piece DROPS into place, so this one falls.
M("puzzle-piece", ["gathering", "decision", "day_of"],
  ["puzzle", "jigsaw", "escape room", "riddle", "crossword", "cryptic", "mystery",
   "brainteaser"],
  "geometric",
  tile('<path d="M-6 -6 L1 -6 C 1 -8.6, 5 -8.6, 5 -6 L6 -6 L6 6 L-6 6 Z" fill="accent" fill-opacity="0.26"/>',
       '<path d="M-5 -5 L1 -5 C 1 -7.4, 4.4 -7.4, 4.4 -5 L5 -5 L5 5 L-5 5 Z" fill="accent2" fill-opacity="0.26"/>',
       '<path d="M-5 -5 L5 -5 L5 5 L-5 5 Z" fill="ink" fill-opacity="0.11"/>'),
  motion={"effect": "fall", "seconds": 18, "count": 4},
  draw=lambda t: (f'<g transform="{t}">'
                  '<path d="M-24 -24 L-5 -24 C -5 -32, 9 -32, 9 -24 L24 -24 L24 -7 '
                  'C 32 -7, 32 7, 24 7 L24 24 L7 24 C 7 32, -7 32, -7 24 L-24 24 '
                  'L-24 7 C -16 7, -16 -7, -24 -7 Z" fill="accent" fill-opacity="0.9"/>'
                  '<path d="M-16 -16 L-2 -16 L-2 -2 L-16 -2 Z" fill="accent2" fill-opacity="0.8"/>'
                  '<circle cx="9" cy="11" r="5" fill="surface" fill-opacity="0.6"/>'
                  '</g>'))

# ── vinyl-spin ─ records and listening ───────────────────────────────────────
M("vinyl-spin", ["gathering", "series", "day_of"],
  ["vinyl", "records", "hi-fi", "turntable", "dj", "record shop",
   "crate digging", "lp"],
  "geometric",
  tile('<circle cx="0" cy="0" r="7" fill="accent" fill-opacity="0.24"/><circle cx="0" cy="0" r="2.4" fill="surface-alt"/>',
       '<circle cx="0" cy="0" r="6" fill="accent2" fill-opacity="0.26"/><circle cx="0" cy="0" r="2" fill="surface-alt"/>',
       '<circle cx="0" cy="0" r="5.4" fill="none" stroke="ink" stroke-opacity="0.14" stroke-width="1.8"/>'),
  lambda t: (f'<g transform="{t}">'
             '<circle cx="0" cy="0" r="25" fill="accent" fill-opacity="0.9"/>'
             '<g fill="none" stroke="surface" stroke-opacity="0.3" stroke-width="1.4">'
             '<circle cx="0" cy="0" r="21"/><circle cx="0" cy="0" r="17.5"/>'
             '<circle cx="0" cy="0" r="14"/></g>'
             '<path d="M-17.7 -17.7 A 25 25 0 0 1 0 -25 L0 -18 A 18 18 0 0 0 -12.7 -12.7 Z" fill="surface" fill-opacity="0.26"/>'
             '<circle cx="0" cy="0" r="9" fill="accent2" fill-opacity="0.95"/>'
             '<circle cx="0" cy="0" r="2.6" fill="surface"/>'
             '</g>'))

for m in BANK:
    with open(os.path.join(OUT, m["id"] + ".json"), "w", encoding="utf-8", newline="") as f:
        json.dump(m, f, indent=2, ensure_ascii=False)
        f.write("\n")

print(f"wrote {len(BANK)} entries to {OUT}/")
for m in BANK:
    mo = m.get("motion")
    print(f"  {m['id']:16s} {m['tags']['language']:10s} "
          f"{'motion=' + mo['effect'] if mo else '':14s} {','.join(m['tags']['archetypes'])}")
