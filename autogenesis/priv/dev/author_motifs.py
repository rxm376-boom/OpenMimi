#!/usr/bin/env python3
"""First bank tranche. Emits priv/motifs-style JSON, one file per motif."""
import json, os, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "bank"
os.makedirs(OUT, exist_ok=True)

def M(id, variant, panel, archetypes, keywords, language, ground, box=(120,120),
      figure=None, wide=None, gw=0.9, base=None):
    layers = [{"role":"ground","kind":"tile",
               "box":{"w":box[0],"h":box[1]},"weight":gw,"svg":ground}]
    if figure:
        layers.append({"role":"figure","kind":"scale","box":{"w":100,"h":100},
                       "weight":1.0,"anchor":"center","svg":figure})
    if wide:
        layers.append({"role":"figure_wide","kind":"scale","box":{"w":300,"h":100},
                       "weight":1.0,"anchor":"center","svg":wide})
    card = {"panel": panel}
    if base:
        card["base"] = base
    return {"id":id,"variant":variant,"card":card,
            "tags":{"archetypes":archetypes,"keywords":keywords,"language":language},
            "layers":layers}

BANK = []

# ── 1. confetti-fall ─────────────────────────────────────────────────────────
BANK.append(M(
    "confetti-fall", "subject", "band",
    ["gathering","day_of"],
    ["birthday","party","celebration","confetti","housewarming","graduation"],
    "geometric",
    ground=(
      '<g>'
      '<rect x="14" y="10" width="7" height="3" rx="1.2" fill="accent" fill-opacity="0.85" transform="rotate(-18 17.5 11.5)"/>'
      '<rect x="72" y="26" width="6" height="2.6" rx="1.1" fill="accent2" fill-opacity="0.8" transform="rotate(24 75 27.3)"/>'
      '<rect x="40" y="52" width="7.5" height="3" rx="1.2" fill="ink" fill-opacity="0.3" transform="rotate(52 43.7 53.5)"/>'
      '<rect x="95" y="66" width="6" height="2.6" rx="1.1" fill="accent" fill-opacity="0.7" transform="rotate(-40 98 67.3)"/>'
      '<rect x="20" y="88" width="7" height="3" rx="1.2" fill="accent2" fill-opacity="0.75" transform="rotate(10 23.5 89.5)"/>'
      '<rect x="60" y="102" width="6.5" height="2.8" rx="1.2" fill="accent" fill-opacity="0.6" transform="rotate(-62 63.2 103.4)"/>'
      '<circle cx="88" cy="8" r="1.7" fill="accent2" fill-opacity="0.7"/>'
      '<circle cx="8" cy="64" r="1.5" fill="accent" fill-opacity="0.6"/>'
      '<circle cx="52" cy="30" r="1.3" fill="ink" fill-opacity="0.25"/>'
      '</g>'),
    figure=(
      '<g>'
      '<rect x="18" y="30" width="15" height="6" rx="2.4" fill="accent" fill-opacity="0.9" transform="rotate(-24 25.5 33)"/>'
      '<rect x="66" y="34" width="13" height="5.4" rx="2.2" fill="accent2" fill-opacity="0.9" transform="rotate(32 72.5 36.7)"/>'
      '<rect x="41" y="24" width="16" height="6.4" rx="2.6" fill="accent2" fill-opacity="0.75" transform="rotate(6 49 27.2)"/>'
      '<rect x="28" y="56" width="14" height="5.6" rx="2.3" fill="accent2" fill-opacity="0.6" transform="rotate(48 35 58.8)"/>'
      '<rect x="58" y="62" width="15" height="6" rx="2.4" fill="accent" fill-opacity="0.8" transform="rotate(-52 65.5 65)"/>'
      '<rect x="44" y="72" width="12" height="5" rx="2" fill="accent2" fill-opacity="0.65" transform="rotate(18 50 74.5)"/>'
      '<circle cx="14" cy="48" r="3.4" fill="accent" fill-opacity="0.55"/>'
      '<circle cx="86" cy="52" r="3" fill="accent2" fill-opacity="0.55"/>'
      '<circle cx="50" cy="45" r="2.4" fill="accent" fill-opacity="0.4"/>'
      '</g>'),
    wide=(
      '<g>'
      '<rect x="112" y="28" width="16" height="6.4" rx="2.6" fill="accent" fill-opacity="0.9" transform="rotate(-24 120 31.2)"/>'
      '<rect x="168" y="33" width="14" height="5.8" rx="2.4" fill="accent2" fill-opacity="0.9" transform="rotate(32 175 35.9)"/>'
      '<rect x="140" y="20" width="17" height="6.8" rx="2.8" fill="accent2" fill-opacity="0.7" transform="rotate(6 148.5 23.4)"/>'
      '<rect x="122" y="58" width="15" height="6" rx="2.4" fill="accent2" fill-opacity="0.6" transform="rotate(48 129.5 61)"/>'
      '<rect x="160" y="64" width="16" height="6.4" rx="2.6" fill="accent" fill-opacity="0.8" transform="rotate(-52 168 67.2)"/>'
      '<rect x="146" y="74" width="13" height="5.2" rx="2.1" fill="accent2" fill-opacity="0.6" transform="rotate(18 152.5 76.6)"/>'
      '<rect x="88" y="46" width="12" height="5" rx="2" fill="accent" fill-opacity="0.5" transform="rotate(-10 94 48.5)"/>'
      '<rect x="202" y="50" width="12" height="5" rx="2" fill="accent2" fill-opacity="0.5" transform="rotate(28 208 52.5)"/>'
      '<circle cx="76" cy="34" r="3.2" fill="accent" fill-opacity="0.45"/>'
      '<circle cx="224" cy="66" r="3" fill="accent2" fill-opacity="0.45"/>'
      '<circle cx="150" cy="48" r="2.4" fill="accent" fill-opacity="0.4"/>'
      '</g>'),
))

# ── 2. terrazzo ──────────────────────────────────────────────────────────────
BANK.append(M(
    "terrazzo-chip", "subject", "band",
    ["gathering","series"],
    ["dinner","brunch","potluck","supper","club","salon","housewarming"],
    "organic", box=(140,140),
    ground=(
      '<g>'
      '<path d="M18 22 l9 -4 5 7 -7 6 z" fill="accent" fill-opacity="0.55"/>'
      '<path d="M96 16 l8 3 -2 8 -8 -2 z" fill="accent2" fill-opacity="0.5"/>'
      '<path d="M56 44 l7 -5 6 6 -5 7 z" fill="ink" fill-opacity="0.22"/>'
      '<path d="M118 58 l7 4 -4 7 -7 -3 z" fill="accent" fill-opacity="0.45"/>'
      '<path d="M28 76 l8 -3 4 8 -8 3 z" fill="accent2" fill-opacity="0.45"/>'
      '<path d="M80 92 l9 2 -3 8 -8 -2 z" fill="accent" fill-opacity="0.5"/>'
      '<path d="M42 116 l6 -6 7 5 -5 7 z" fill="ink" fill-opacity="0.2"/>'
      '<path d="M108 122 l8 4 -5 6 -6 -4 z" fill="accent2" fill-opacity="0.42"/>'
      '<circle cx="70" cy="12" r="2.4" fill="accent2" fill-opacity="0.4"/>'
      '<circle cx="12" cy="98" r="2.2" fill="accent" fill-opacity="0.4"/>'
      '<circle cx="130" cy="90" r="2" fill="ink" fill-opacity="0.18"/>'
      '<circle cx="94" cy="64" r="2.6" fill="accent" fill-opacity="0.35"/>'
      '</g>'),
    figure=(
      # An ARCH, which is the form terrazzo lives on: a doorway, a table, a
      # room you are being let into. The chips ride inside it.
      '<g>'
      '<path d="M22 82 L22 48 A 28 28 0 0 1 78 48 L78 82 Z" fill="accent" fill-opacity="0.2"/>'
      '<path d="M22 82 L22 48 A 28 28 0 0 1 78 48 L78 82" fill="none" stroke="accent" stroke-width="2.4" stroke-opacity="0.8" stroke-linejoin="round"/>'
      '<path d="M40 62 l7 -4 5 7 -6 5 z" fill="accent2" fill-opacity="0.75"/>'
      '<path d="M58 44 l6 3 -2 7 -6 -2 z" fill="accent2" fill-opacity="0.55"/>'
      '<path d="M32 70 l6 -3 3 7 -6 3 z" fill="accent" fill-opacity="0.5"/>'
      '<circle cx="62" cy="70" r="3" fill="accent" fill-opacity="0.6"/>'
      '<circle cx="12" cy="40" r="3.4" fill="accent2" fill-opacity="0.45"/>'
      '<circle cx="90" cy="66" r="3" fill="accent" fill-opacity="0.4"/>'
      '</g>'),
    wide=(
      '<g>'
      '<path d="M126 84 L126 50 A 24 24 0 0 1 174 50 L174 84 Z" fill="accent" fill-opacity="0.2"/>'
      '<path d="M126 84 L126 50 A 24 24 0 0 1 174 50 L174 84" fill="none" stroke="accent" stroke-width="2.4" stroke-opacity="0.8" stroke-linejoin="round"/>'
      '<path d="M92 84 L92 58 A 16 16 0 0 1 124 58 L124 84" fill="none" stroke="accent2" stroke-width="1.8" stroke-opacity="0.5" stroke-linejoin="round"/>'
      '<path d="M176 84 L176 58 A 16 16 0 0 1 208 58 L208 84" fill="none" stroke="accent2" stroke-width="1.8" stroke-opacity="0.5" stroke-linejoin="round"/>'
      '<path d="M142 62 l7 -4 5 7 -6 5 z" fill="accent2" fill-opacity="0.75"/>'
      '<path d="M158 48 l6 3 -2 7 -6 -2 z" fill="accent2" fill-opacity="0.5"/>'
      '<circle cx="136" cy="72" r="3" fill="accent" fill-opacity="0.55"/>'
      '<circle cx="76" cy="46" r="3.2" fill="accent2" fill-opacity="0.4"/>'
      '<circle cx="224" cy="52" r="3" fill="accent" fill-opacity="0.38"/>'
      '</g>'),
))

# ── 3. topo-ridge ────────────────────────────────────────────────────────────
BANK.append(M(
    "topo-ridge", "subject", "band",
    ["trip","gathering"],
    ["camping","hike","mountain","cabin","outdoors","retreat","weekend away"],
    "organic", box=(160,120), gw=0.8,
    ground=(
      '<g fill="none" stroke-linecap="round">'
      '<path d="M-10 26 C 24 12, 56 40, 88 26 S 150 12, 172 30" stroke="accent" stroke-width="1.4" stroke-opacity="0.5"/>'
      '<path d="M-10 46 C 26 32, 58 60, 90 46 S 152 32, 172 50" stroke="accent" stroke-width="1.1" stroke-opacity="0.35"/>'
      '<path d="M-10 66 C 28 52, 60 80, 92 66 S 154 52, 172 70" stroke="ink" stroke-width="1" stroke-opacity="0.22"/>'
      '<path d="M-10 86 C 30 72, 62 100, 94 86 S 156 72, 172 90" stroke="accent2" stroke-width="1.2" stroke-opacity="0.4"/>'
      '<path d="M-10 106 C 32 92, 64 120, 96 106 S 158 92, 172 110" stroke="accent2" stroke-width="1" stroke-opacity="0.28"/>'
      '</g>'),
    figure=(
      '<g>'
      '<path d="M4 74 L30 38 L44 56 L60 28 L96 74 Z" fill="accent" fill-opacity="0.22"/>'
      '<path d="M4 74 L30 38 L44 56 L60 28 L96 74" fill="none" stroke="accent" stroke-width="2" stroke-opacity="0.75" stroke-linejoin="round"/>'
      '<path d="M52 38 L60 28 L68 40 L60 44 Z" fill="accent2" fill-opacity="0.65"/>'
      '<path d="M6 76 L22 54 L34 70" fill="none" stroke="accent2" stroke-width="1.6" stroke-opacity="0.45" stroke-linejoin="round"/>'
      '<circle cx="80" cy="36" r="6.5" fill="accent2" fill-opacity="0.45"/>'
      '</g>'),
    wide=(
      '<g>'
      '<path d="M96 76 L124 36 L140 58 L158 26 L204 76 Z" fill="accent" fill-opacity="0.2"/>'
      '<path d="M96 76 L124 36 L140 58 L158 26 L204 76" fill="none" stroke="accent" stroke-width="2" stroke-opacity="0.75" stroke-linejoin="round"/>'
      '<path d="M150 38 L158 26 L167 40 L158 45 Z" fill="accent2" fill-opacity="0.65"/>'
      '<path d="M60 78 L84 52 L100 72 Z" fill="none" stroke="ink" stroke-width="1.4" stroke-opacity="0.22" stroke-linejoin="round"/>'
      '<path d="M200 78 L226 48 L246 78 Z" fill="none" stroke="ink" stroke-width="1.4" stroke-opacity="0.22" stroke-linejoin="round"/>'
      '<circle cx="188" cy="24" r="6" fill="accent2" fill-opacity="0.4"/>'
      '<path d="M40 82 C 90 74, 210 74, 262 82" fill="none" stroke="accent2" stroke-width="1.2" stroke-opacity="0.3"/>'
      '</g>'),
))

# ── 4. lane-dash ─────────────────────────────────────────────────────────────
BANK.append(M(
    "lane-dash", "ground", "band",
    ["drive","trip","day_of"],
    ["carpool","rideshare","road trip","drive","pickup","shuttle","moving"],
    "geometric", box=(120,120),
    ground=(
      '<g>'
      '<rect x="0" y="28" width="120" height="1.6" fill="ink" fill-opacity="0.14"/>'
      '<rect x="0" y="88" width="120" height="1.6" fill="ink" fill-opacity="0.14"/>'
      '<rect x="8" y="57" width="22" height="3" rx="1.5" fill="accent" fill-opacity="0.6"/>'
      '<rect x="46" y="57" width="22" height="3" rx="1.5" fill="accent" fill-opacity="0.6"/>'
      '<rect x="84" y="57" width="22" height="3" rx="1.5" fill="accent2" fill-opacity="0.55"/>'
      '<rect x="24" y="14" width="10" height="2.4" rx="1.2" fill="accent2" fill-opacity="0.35"/>'
      '<rect x="72" y="102" width="10" height="2.4" rx="1.2" fill="accent" fill-opacity="0.3"/>'
      '</g>'),
    figure=(
      # A route between two points. Decoration, not a map: no pin, no arrow.
      '<g>'
      '<path d="M12 74 C 34 74, 30 44, 52 44 S 70 68, 90 62" fill="none" stroke="accent" stroke-width="3.4" stroke-opacity="0.75" stroke-linecap="round"/>'
      '<path d="M12 74 C 34 74, 30 44, 52 44 S 70 68, 90 62" fill="none" stroke="accent2" stroke-width="1.4" stroke-opacity="0.85" stroke-linecap="round" stroke-dasharray="5 7"/>'
      '<circle cx="12" cy="74" r="5" fill="accent2" fill-opacity="0.9"/>'
      '<circle cx="90" cy="62" r="5" fill="accent" fill-opacity="0.9"/>'
      '<circle cx="90" cy="62" r="9" fill="none" stroke="accent" stroke-width="1.4" stroke-opacity="0.4"/>'
      '<rect x="16" y="30" width="14" height="2.6" rx="1.3" fill="accent2" fill-opacity="0.3"/>'
      '<rect x="70" y="86" width="14" height="2.6" rx="1.3" fill="accent" fill-opacity="0.25"/>'
      '</g>'),
    wide=(
      '<g>'
      '<path d="M74 72 C 112 72, 108 34, 150 34 S 192 66, 228 56" fill="none" stroke="accent" stroke-width="3.4" stroke-opacity="0.75" stroke-linecap="round"/>'
      '<path d="M74 72 C 112 72, 108 34, 150 34 S 192 66, 228 56" fill="none" stroke="accent2" stroke-width="1.4" stroke-opacity="0.85" stroke-linecap="round" stroke-dasharray="5 7"/>'
      '<circle cx="74" cy="72" r="4.6" fill="accent2" fill-opacity="0.9"/>'
      '<circle cx="228" cy="56" r="4.6" fill="accent" fill-opacity="0.9"/>'
      '<circle cx="228" cy="56" r="8.5" fill="none" stroke="accent" stroke-width="1.3" stroke-opacity="0.4"/>'
      '<rect x="36" y="46" width="20" height="2.6" rx="1.3" fill="accent2" fill-opacity="0.28"/>'
      '<rect x="248" y="76" width="20" height="2.6" rx="1.3" fill="accent" fill-opacity="0.24"/>'
      '</g>'),
))

# ── 5. bloom-scatter ─────────────────────────────────────────────────────────
BANK.append(M(
    "bloom-scatter", "subject", "band",
    ["gathering","series"],
    ["garden","shower","picnic","tea","spring","wedding","baby","flowers"],
    "organic", box=(130,130), gw=0.85,
    ground=(
      # FIVE overlapping petals around the centre, not four on the axes: four
      # thin ellipses at 0/90/180/270 read as a PLUS SIGN at tile scale, which
      # the first contact sheet showed plainly and no assertion would have.
      '<g>'
      '<g transform="translate(28,28)">'
      '<ellipse cx="0" cy="-5.4" rx="4.2" ry="7" fill="accent" fill-opacity="0.42"/>'
      '<ellipse cx="0" cy="-5.4" rx="4.2" ry="7" fill="accent" fill-opacity="0.42" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-5.4" rx="4.2" ry="7" fill="accent" fill-opacity="0.42" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-5.4" rx="4.2" ry="7" fill="accent" fill-opacity="0.42" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-5.4" rx="4.2" ry="7" fill="accent" fill-opacity="0.42" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="3.2" fill="accent2" fill-opacity="0.8"/>'
      '</g>'
      '<g transform="translate(95,62) rotate(24)">'
      '<ellipse cx="0" cy="-4.6" rx="3.6" ry="6" fill="accent2" fill-opacity="0.4"/>'
      '<ellipse cx="0" cy="-4.6" rx="3.6" ry="6" fill="accent2" fill-opacity="0.4" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-4.6" rx="3.6" ry="6" fill="accent2" fill-opacity="0.4" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-4.6" rx="3.6" ry="6" fill="accent2" fill-opacity="0.4" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-4.6" rx="3.6" ry="6" fill="accent2" fill-opacity="0.4" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="2.8" fill="accent" fill-opacity="0.7"/>'
      '</g>'
      '<g transform="translate(54,104) rotate(-16)">'
      '<ellipse cx="0" cy="-5" rx="3.8" ry="6.4" fill="accent" fill-opacity="0.32"/>'
      '<ellipse cx="0" cy="-5" rx="3.8" ry="6.4" fill="accent" fill-opacity="0.32" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-5" rx="3.8" ry="6.4" fill="accent" fill-opacity="0.32" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-5" rx="3.8" ry="6.4" fill="accent" fill-opacity="0.32" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-5" rx="3.8" ry="6.4" fill="accent" fill-opacity="0.32" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="2.6" fill="accent2" fill-opacity="0.6"/>'
      '</g>'
      '<path d="M112 110 C 118 100, 124 104, 126 114" fill="none" stroke="ink" stroke-width="1.1" stroke-opacity="0.2" stroke-linecap="round"/>'
      '<path d="M8 76 C 14 66, 20 70, 22 80" fill="none" stroke="ink" stroke-width="1.1" stroke-opacity="0.18" stroke-linecap="round"/>'
      '</g>'),
    figure=(
      '<g>'
      '<g transform="translate(50,50)">'
      '<ellipse cx="0" cy="-16" rx="12" ry="21" fill="accent" fill-opacity="0.55"/>'
      '<ellipse cx="0" cy="-16" rx="12" ry="21" fill="accent" fill-opacity="0.55" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-16" rx="12" ry="21" fill="accent" fill-opacity="0.55" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-16" rx="12" ry="21" fill="accent" fill-opacity="0.55" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-16" rx="12" ry="21" fill="accent" fill-opacity="0.55" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="9" fill="accent2" fill-opacity="0.9"/>'
      '</g>'
      '<circle cx="14" cy="36" r="3.4" fill="accent2" fill-opacity="0.5"/>'
      '<circle cx="88" cy="60" r="3" fill="accent" fill-opacity="0.45"/>'
      '</g>'),
    wide=(
      '<g>'
      '<g transform="translate(150,50)">'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent" fill-opacity="0.55"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent" fill-opacity="0.55" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent" fill-opacity="0.55" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent" fill-opacity="0.55" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent" fill-opacity="0.55" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="8" fill="accent2" fill-opacity="0.9"/>'
      '</g>'
      '<g transform="translate(96,62) scale(0.6)">'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.45"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.45" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.45" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.45" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.45" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="8" fill="accent" fill-opacity="0.8"/>'
      '</g>'
      '<g transform="translate(206,40) scale(0.5)">'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.4"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.4" transform="rotate(72)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.4" transform="rotate(144)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.4" transform="rotate(216)"/>'
      '<ellipse cx="0" cy="-15" rx="11" ry="19" fill="accent2" fill-opacity="0.4" transform="rotate(288)"/>'
      '<circle cx="0" cy="0" r="8" fill="accent" fill-opacity="0.75"/>'
      '</g>'
      '<path d="M70 80 C 110 70, 190 70, 232 80" fill="none" stroke="ink" stroke-width="1.2" stroke-opacity="0.2" stroke-linecap="round"/>'
      '</g>'),
))

# ── 6. tide-rule ─────────────────────────────────────────────────────────────
BANK.append(M(
    "tide-rule", "subject", "band",
    ["day_of","trip","gathering"],
    ["beach","pool","summer","coast","boat","sunset","lake","swim"],
    "organic", box=(150,90), gw=0.8,
    ground=(
      '<g fill="none" stroke-linecap="round">'
      '<path d="M-6 18 q 19 -9 38 0 t 38 0 t 38 0 t 38 0" stroke="accent" stroke-width="1.6" stroke-opacity="0.45"/>'
      '<path d="M-6 38 q 19 -9 38 0 t 38 0 t 38 0 t 38 0" stroke="accent2" stroke-width="1.3" stroke-opacity="0.4"/>'
      '<path d="M-6 58 q 19 -9 38 0 t 38 0 t 38 0 t 38 0" stroke="accent" stroke-width="1.2" stroke-opacity="0.3"/>'
      '<path d="M-6 78 q 19 -9 38 0 t 38 0 t 38 0 t 38 0" stroke="ink" stroke-width="1" stroke-opacity="0.18"/>'
      '</g>'),
    figure=(
      '<g>'
      '<circle cx="50" cy="42" r="17" fill="accent" fill-opacity="0.7"/>'
      '<circle cx="50" cy="42" r="26" fill="none" stroke="accent2" stroke-width="1.6" stroke-opacity="0.4"/>'
      '<g fill="none" stroke-linecap="round">'
      '<path d="M6 66 q 11 -7 22 0 t 22 0 t 22 0 t 22 0" stroke="accent2" stroke-width="2" stroke-opacity="0.6"/>'
      '<path d="M6 76 q 11 -7 22 0 t 22 0 t 22 0 t 22 0" stroke="accent" stroke-width="1.7" stroke-opacity="0.45"/>'
      '<path d="M6 86 q 11 -7 22 0 t 22 0 t 22 0 t 22 0" stroke="ink" stroke-width="1.4" stroke-opacity="0.22"/>'
      '</g>'
      '</g>'),
    wide=(
      '<g>'
      '<circle cx="150" cy="34" r="15" fill="accent" fill-opacity="0.7"/>'
      '<circle cx="150" cy="34" r="24" fill="none" stroke="accent2" stroke-width="1.5" stroke-opacity="0.38"/>'
      '<g fill="none" stroke-linecap="round">'
      '<path d="M-4 62 q 16 -8 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0" stroke="accent2" stroke-width="2" stroke-opacity="0.55"/>'
      '<path d="M-4 74 q 16 -8 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0" stroke="accent" stroke-width="1.7" stroke-opacity="0.42"/>'
      '<path d="M-4 86 q 16 -8 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0 t 32 0" stroke="ink" stroke-width="1.4" stroke-opacity="0.2"/>'
      '</g>'
      '</g>'),
))

# ── 7. grid-plot ─────────────────────────────────────────────────────────────
BANK.append(M(
    "grid-plot", "ground", "card",
    ["log","series","decision"],
    ["tracker","habit","study","chore","rota","checklist","standup","budget"],
    "geometric", box=(120,120), gw=0.9,
    ground=(
      '<g>'
      '<rect x="0" y="0" width="120" height="1" fill="ink" fill-opacity="0.12"/>'
      '<rect x="0" y="0" width="1" height="120" fill="ink" fill-opacity="0.12"/>'
      '<rect x="0" y="60" width="120" height="0.8" fill="ink" fill-opacity="0.07"/>'
      '<rect x="60" y="0" width="0.8" height="120" fill="ink" fill-opacity="0.07"/>'
      '<rect x="12" y="12" width="14" height="14" rx="3.4" fill="accent" fill-opacity="0.34"/>'
      '<rect x="78" y="64" width="12" height="12" rx="3" fill="accent2" fill-opacity="0.3"/>'
      '<rect x="44" y="96" width="11" height="11" rx="2.8" fill="accent" fill-opacity="0.22"/>'
      '</g>'),
    figure=(
      # Six cells, three of them filled. A count, not a chart: no axis, no
      # scale, nothing that claims to measure anything.
      '<g>'
      '<rect x="16" y="30" width="20" height="20" rx="5" fill="accent" fill-opacity="0.85"/>'
      '<rect x="40" y="30" width="20" height="20" rx="5" fill="accent" fill-opacity="0.85"/>'
      '<rect x="64" y="30" width="20" height="20" rx="5" fill="accent2" fill-opacity="0.85"/>'
      '<rect x="16" y="54" width="20" height="20" rx="5" fill="none" stroke="accent" stroke-width="1.5" stroke-opacity="0.35"/>'
      '<rect x="40" y="54" width="20" height="20" rx="5" fill="none" stroke="accent" stroke-width="1.5" stroke-opacity="0.35"/>'
      '<rect x="64" y="54" width="20" height="20" rx="5" fill="none" stroke="accent" stroke-width="1.5" stroke-opacity="0.35"/>'
      '</g>'),
    wide=(
      '<g>'
      '<rect x="104" y="30" width="18" height="18" rx="4.5" fill="accent" fill-opacity="0.85"/>'
      '<rect x="126" y="30" width="18" height="18" rx="4.5" fill="accent" fill-opacity="0.85"/>'
      '<rect x="148" y="30" width="18" height="18" rx="4.5" fill="accent" fill-opacity="0.85"/>'
      '<rect x="170" y="30" width="18" height="18" rx="4.5" fill="accent2" fill-opacity="0.85"/>'
      '<rect x="104" y="52" width="18" height="18" rx="4.5" fill="none" stroke="accent" stroke-width="1.4" stroke-opacity="0.35"/>'
      '<rect x="126" y="52" width="18" height="18" rx="4.5" fill="none" stroke="accent" stroke-width="1.4" stroke-opacity="0.35"/>'
      '<rect x="148" y="52" width="18" height="18" rx="4.5" fill="none" stroke="accent" stroke-width="1.4" stroke-opacity="0.35"/>'
      '<rect x="170" y="52" width="18" height="18" rx="4.5" fill="none" stroke="accent" stroke-width="1.4" stroke-opacity="0.35"/>'
      '<rect x="80" y="40" width="14" height="14" rx="3.4" fill="accent" fill-opacity="0.3"/>'
      '<rect x="198" y="46" width="14" height="14" rx="3.4" fill="accent2" fill-opacity="0.3"/>'
      '</g>'),
))

# ── 8. star-drift ────────────────────────────────────────────────────────────
BANK.append(M(
    "star-drift", "subject", "none",
    ["gathering","decision","day_of"],
    ["night","evening","drinks","dinner party","new year","late","bar","gala"],
    "geometric", box=(140,140), gw=0.9,
    ground=(
      '<g>'
      '<path d="M30 18 l1.8 5.2 5.2 1.8 -5.2 1.8 -1.8 5.2 -1.8 -5.2 -5.2 -1.8 5.2 -1.8 z" fill="accent" fill-opacity="0.6"/>'
      '<path d="M104 46 l1.4 4 4 1.4 -4 1.4 -1.4 4 -1.4 -4 -4 -1.4 4 -1.4 z" fill="accent2" fill-opacity="0.55"/>'
      '<path d="M62 88 l1.6 4.6 4.6 1.6 -4.6 1.6 -1.6 4.6 -1.6 -4.6 -4.6 -1.6 4.6 -1.6 z" fill="accent" fill-opacity="0.45"/>'
      '<path d="M122 112 l1.2 3.4 3.4 1.2 -3.4 1.2 -1.2 3.4 -1.2 -3.4 -3.4 -1.2 3.4 -1.2 z" fill="accent2" fill-opacity="0.4"/>'
      '<circle cx="78" cy="22" r="1.5" fill="ink" fill-opacity="0.22"/>'
      '<circle cx="18" cy="70" r="1.7" fill="accent2" fill-opacity="0.4"/>'
      '<circle cx="94" cy="128" r="1.4" fill="accent" fill-opacity="0.35"/>'
      '<circle cx="44" cy="122" r="1.2" fill="ink" fill-opacity="0.18"/>'
      '<circle cx="132" cy="76" r="1.3" fill="accent" fill-opacity="0.3"/>'
      '</g>'),
    figure=(
      '<g>'
      '<path d="M50 16 l4.6 13.4 13.4 4.6 -13.4 4.6 -4.6 13.4 -4.6 -13.4 -13.4 -4.6 13.4 -4.6 z" fill="accent" fill-opacity="0.85"/>'
      '<path d="M22 52 l2.8 8 8 2.8 -8 2.8 -2.8 8 -2.8 -8 -8 -2.8 8 -2.8 z" fill="accent2" fill-opacity="0.7"/>'
      '<path d="M80 58 l2.4 6.8 6.8 2.4 -6.8 2.4 -2.4 6.8 -2.4 -6.8 -6.8 -2.4 6.8 -2.4 z" fill="accent2" fill-opacity="0.6"/>'
      '<circle cx="66" cy="72" r="2.4" fill="accent2" fill-opacity="0.45"/>'
      '<circle cx="34" cy="30" r="1.8" fill="accent" fill-opacity="0.5"/>'
      '</g>'),
    wide=(
      '<g>'
      '<path d="M150 18 l4.4 12.8 12.8 4.4 -12.8 4.4 -4.4 12.8 -4.4 -12.8 -12.8 -4.4 12.8 -4.4 z" fill="accent" fill-opacity="0.85"/>'
      '<path d="M108 48 l2.8 8 8 2.8 -8 2.8 -2.8 8 -2.8 -8 -8 -2.8 8 -2.8 z" fill="accent2" fill-opacity="0.7"/>'
      '<path d="M196 56 l2.4 6.8 6.8 2.4 -6.8 2.4 -2.4 6.8 -2.4 -6.8 -6.8 -2.4 6.8 -2.4 z" fill="accent2" fill-opacity="0.6"/>'
      '<path d="M74 70 l1.8 5 5 1.8 -5 1.8 -1.8 5 -1.8 -5 -5 -1.8 5 -1.8 z" fill="accent" fill-opacity="0.45"/>'
      '<path d="M232 32 l1.8 5 5 1.8 -5 1.8 -1.8 5 -1.8 -5 -5 -1.8 5 -1.8 z" fill="accent" fill-opacity="0.45"/>'
      '<circle cx="170" cy="76" r="2.2" fill="accent2" fill-opacity="0.45"/>'
      '<circle cx="128" cy="26" r="1.8" fill="accent" fill-opacity="0.5"/>'
      '<circle cx="210" cy="82" r="1.6" fill="accent2" fill-opacity="0.4"/>'
      '</g>'),
))

for m in BANK:
    with open(os.path.join(OUT, m["id"] + ".json"), "w", encoding="utf-8") as f:
        json.dump(m, f, indent=2, ensure_ascii=False)
        f.write("\n")
print(f"wrote {len(BANK)} motifs to {OUT}/")
