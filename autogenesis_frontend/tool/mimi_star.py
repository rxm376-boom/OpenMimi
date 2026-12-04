#!/usr/bin/env python
"""Draw the Mimi star – the assistant's face – and write every copy of it.

    python tool/mimi_star.py

The star is GENERATED, not hand-drawn, so a change to its shape or a face is
one number here and a re-run, and every size stays the same drawing. Owner
picked body A ("Plump") from the drafts, Sep 24 2026.

Writes:

1. lib/widgets/mimi_star_art.dart – the SVG for each pose in three cuts
   (free-standing, in its disc, and in its disc for small sizes), as Dart
   strings. `MimiStar` (lib/widgets/mimi_star.dart) is the only reader.
2. web/icons/mimi-star-192.png – the calm star in its disc, for what the
   server sends outside the app: the web push icon and the email line
   ("Mimi, for Sam:"). Needs resvg (https://github.com/linebender/resvg) on
   PATH, or RESVG pointing at it; without it the PNG is left as it is.

THE BODY. A concave superellipse |x|^p + |y|^p = 1 (p < 1 pulls the sides in
and makes four points), each point its own length, leaned and skewed a touch
so it is not a stamp, then pushed outward by `rho` with ROUND corners. That
last step is what rounds the tips, and it is baked into the outline, so the
file is one filled path – no stroke tricks, nothing a renderer can disagree
about.

NO SVG `<pattern>`, EVER: flutter_svg does not implement it and a document
that uses one draws nothing at all (autogenesis/CLAUDE.md). Only paths,
ellipses, a circle and linear gradients are used here, which both flutter_svg
and resvg draw identically.
"""
import math
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)

# ── The body ──────────────────────────────────────────────────────────────
# p: how far the sides pull in (lower = pointier). rho: tip rounding.
# amps: tip lengths top, right, bottom, left (fractions of R). lean, skew: the
# touch of asymmetry. twist: a sweep on the points (0 for body A).
BODY = dict(p=0.72, rho=11, amps=(1.0, 0.95, 0.86, 0.92), lean=3, twist=0, skew=0.04, R=80)
CX, CY = 100, 104

INK = "#17242C"  # kMimiText
BLUSH = "#F7A99A"
FILL = ("#FFF6D8", "#FFE39A", "#FBC98A")  # butter: top, middle, foot
DISC = ("#A7DDF2", "#74C2E3")  # MimiBrand.skyBlue, lit from above
SPARK = "#FFD36B"
ALERT = "#FFB84D"
# The sleeping z's sit off the body, so they must read on a light AND a dark
# panel – a mid blue-grey, not the ink.
ZZZ = "#7C93A1"

POSES = ["calm", "headsUp", "working", "happy", "asleep", "wink"]


def _body_points(pts=720):
    b = BODY
    p, R = b["p"], b["R"]
    top, right, bottom, left = b["amps"]
    out = []
    for i in range(pts):
        t = 2 * math.pi * i / pts
        co, si = math.cos(t), math.sin(t)
        x = math.copysign(abs(co) ** (2 / p), co)
        y = math.copysign(abs(si) ** (2 / p), si)
        x *= right if x > 0 else left
        y *= bottom if y > 0 else top
        x, y = x * R, y * R
        x += b["skew"] * y
        r = math.hypot(x, y) / R
        a = math.radians(b["lean"] + b["twist"] * r * r)
        out.append((x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a)))
    kept = [out[0]]
    for q in out[1:]:
        if math.dist(q, kept[-1]) > 0.35:
            kept.append(q)
    return kept


def _offset_round(P, rho):
    """Push a closed polygon outward by rho, rounding every convex corner."""
    n = len(P)
    area = sum(P[i][0] * P[(i + 1) % n][1] - P[(i + 1) % n][0] * P[i][1] for i in range(n))
    sign = 1 if area > 0 else -1

    def normal(a, b):
        dx, dy = b[0] - a[0], b[1] - a[1]
        L = math.hypot(dx, dy) or 1
        return (sign * dy / L, -sign * dx / L)

    res = []
    for i in range(n):
        a, b, c = P[i - 1], P[i], P[(i + 1) % n]
        n1, n2 = normal(a, b), normal(b, c)
        a1, a2 = math.atan2(n1[1], n1[0]), math.atan2(n2[1], n2[0])
        d = (a2 - a1 + math.pi) % (2 * math.pi) - math.pi
        cross = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        if cross * sign > 0 and abs(d) > math.radians(6):
            steps = max(2, int(abs(d) / math.radians(6)))
            for k in range(steps + 1):
                ang = a1 + d * k / steps
                res.append((b[0] + rho * math.cos(ang), b[1] + rho * math.sin(ang)))
        else:
            nx, ny = n1[0] + n2[0], n1[1] + n2[1]
            L = math.hypot(nx, ny) or 1
            res.append((b[0] + rho * nx / L, b[1] + rho * ny / L))
    return res


def body_path():
    P = _offset_round(_body_points(), BODY["rho"])
    kept = [P[0]]
    for q in P[1:]:
        if math.dist(q, kept[-1]) > 1.4:
            kept.append(q)
    return "M" + " L".join(f"{CX + x:.1f},{CY + y:.1f}" for x, y in kept) + " Z"


def _top_tip():
    return min(((CX + x, CY + y) for x, y in _body_points()), key=lambda q: q[1])


# ── The face ──────────────────────────────────────────────────────────────
def _eye(x, y, s=1.0, look=(0, 0)):
    lx, ly = look
    return (
        f'<ellipse cx="{x + lx:.1f}" cy="{y + ly:.1f}" rx="{7.2 * s:.1f}" ry="{9.6 * s:.1f}" fill="{INK}"/>'
        f'<ellipse cx="{x + lx + 2.2 * s:.1f}" cy="{y + ly - 3.4 * s:.1f}" rx="{2.4 * s:.1f}" ry="{2.8 * s:.1f}" fill="#FFFFFF"/>'
    )


def _arc(x1, y1, cx, cy, x2, y2, w):
    return (
        f'<path d="M{x1:.1f},{y1:.1f} Q{cx:.1f},{cy:.1f} {x2:.1f},{y2:.1f}" fill="none" '
        f'stroke="{INK}" stroke-width="{w:.1f}" stroke-linecap="round"/>'
    )


def face(pose, small):
    ex1, ex2, ey, my = 82, 120, 100, 122
    k = 1.25 if small else 1.0  # small sizes: heavier features
    w = 4.6 * k
    out = []
    if pose == "calm":
        out += [_eye(ex1, ey, k), _eye(ex2, ey, k), _arc(92, my, 101, my + 9, 110, my, w)]
    elif pose == "headsUp":
        out += [_eye(ex1, ey + 1, 1.08 * k), _eye(ex2, ey + 1, 1.08 * k)]
        out += [_arc(74, 82, 82, 76, 90, 80, 3.6 * k), _arc(112, 80, 120, 76, 128, 82, 3.6 * k)]
        out.append(f'<ellipse cx="101" cy="{my + 3}" rx="{4.6 * k:.1f}" ry="{5.4 * k:.1f}" fill="{INK}"/>')
    elif pose == "working":
        out += [_eye(ex1, ey, k, (3, -3)), _eye(ex2, ey, k, (3, -3)), _arc(94, my + 2, 102, my + 6, 110, my + 1, w)]
    elif pose == "happy":
        out += [_arc(ex1 - 8, ey + 3, ex1, ey - 8, ex1 + 8, ey + 3, 5.2 * k), _arc(ex2 - 8, ey + 3, ex2, ey - 8, ex2 + 8, ey + 3, 5.2 * k)]
        out.append(
            f'<path d="M88,{my - 2} Q101,{my + 1} 114,{my - 2} Q112,{my + 15} 101,{my + 15} Q90,{my + 15} 88,{my - 2} Z" fill="{INK}"/>'
            f'<path d="M94,{my + 10} Q101,{my + 6} 108,{my + 10} Q105,{my + 14} 101,{my + 14} Q97,{my + 14} 94,{my + 10} Z" fill="#F08A7E"/>'
        )
    elif pose == "asleep":
        out += [_arc(ex1 - 8, ey + 1, ex1, ey + 8, ex1 + 8, ey + 1, w), _arc(ex2 - 8, ey + 1, ex2, ey + 8, ex2 + 8, ey + 1, w)]
        out.append(f'<ellipse cx="101" cy="{my + 2}" rx="{3.6 * k:.1f}" ry="{3.0 * k:.1f}" fill="{INK}"/>')
    elif pose == "wink":
        out += [_eye(ex1, ey, k), _arc(ex2 - 9, ey + 1, ex2, ey - 8, ex2 + 9, ey + 1, 5.2 * k)]
        out += [_arc(112, 80, 121, 74, 130, 80, 3.6 * k), _arc(90, my - 1, 102, my + 11, 113, my - 3, w)]
    if not small:
        out.append(f'<ellipse cx="{ex1 - 13}" cy="{ey + 17}" rx="9" ry="5.5" fill="{BLUSH}" opacity="0.55"/>')
        out.append(f'<ellipse cx="{ex2 + 13}" cy="{ey + 17}" rx="9" ry="5.5" fill="{BLUSH}" opacity="0.55"/>')
    return "".join(out)


def _spark(x, y, s):
    return (
        f'<path d="M{x},{y - s} Q{x + s * 0.18:.1f},{y - s * 0.18:.1f} {x + s},{y} '
        f'Q{x + s * 0.18:.1f},{y + s * 0.18:.1f} {x},{y + s} Q{x - s * 0.18:.1f},{y + s * 0.18:.1f} {x - s},{y} '
        f'Q{x - s * 0.18:.1f},{y - s * 0.18:.1f} {x},{y - s} Z" fill="{SPARK}"/>'
    )


def marks(pose):
    """The small marks around a free-standing star. Never in the disc."""
    if pose == "working":
        return _spark(172, 30, 11)
    if pose == "happy":
        return _spark(26, 34, 10) + _spark(176, 44, 7)
    if pose == "asleep":
        return (
            f'<path d="M150,30 h14 l-14,16 h14" fill="none" stroke="{ZZZ}" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round"/>'
            f'<path d="M172,12 h9 l-9,10 h9" fill="none" stroke="{ZZZ}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" opacity="0.75"/>'
        )
    if pose == "headsUp":
        return (
            f'<path d="M168,22 l6,-12" stroke="{ALERT}" stroke-width="5" stroke-linecap="round"/>'
            f'<path d="M182,36 l12,-5" stroke="{ALERT}" stroke-width="5" stroke-linecap="round"/>'
        )
    if pose == "wink":
        return _spark(176, 30, 9)
    return ""


TILT = {"headsUp": -5, "asleep": 7, "wink": -3}


def svg(pose, cut):
    """cut: 'free' | 'disc' | 'discSmall'."""
    small = cut == "discSmall"
    disc = cut != "free"
    top, mid, foot = FILL
    defs = (
        '<defs><linearGradient id="f" x1="0.3" y1="0" x2="0.7" y2="1">'
        f'<stop offset="0" stop-color="{top}"/><stop offset="0.55" stop-color="{mid}"/><stop offset="1" stop-color="{foot}"/>'
        "</linearGradient>"
        + (f'<linearGradient id="d" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{DISC[0]}"/><stop offset="1" stop-color="{DISC[1]}"/></linearGradient>' if disc else "")
        + "</defs>"
    )
    f = face(pose, small)
    if small:
        f = f'<g transform="translate(101 108) scale(1.18) translate(-101 -108)">{f}</g>'
    tx, ty = _top_tip()
    hx, hy = tx - 11, ty + 34
    highlight = "" if small else f'<ellipse cx="{hx:.1f}" cy="{hy:.1f}" rx="7" ry="15" transform="rotate(22 {hx:.1f} {hy:.1f})" fill="#FFFFFF" opacity="0.6"/>'
    body = f'<g transform="rotate({TILT.get(pose, 0)} 100 104)"><path d="{body_path()}" fill="url(#f)"/>{highlight}{f}</g>'
    if disc:
        inner = f'<circle cx="100" cy="100" r="100" fill="url(#d)"/><g transform="translate(100 100) scale(0.8) translate(-100 -104)">{body}</g>'
    else:
        inner = body + marks(pose)
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200">{defs}{inner}</svg>'


def dart_file():
    lines = [
        "// GENERATED by tool/mimi_star.py – edit that, then re-run it. Do not edit by hand.",
        "//",
        "// The Mimi star (the assistant's face) in every pose, in three cuts. Read",
        "// only by MimiStar (mimi_star.dart).",
        "",
        "part of 'mimi_star.dart';",
        "",
    ]
    for cut, name in (("free", "_kFree"), ("disc", "_kDisc"), ("discSmall", "_kDiscSmall")):
        lines.append(f"const Map<MimiPose, String> {name} = {{")
        for pose in POSES:
            s = svg(pose, cut)
            assert "'" not in s and "<pattern" not in s
            lines.append(f"  MimiPose.{pose}: r'{s}',")
        lines.append("};")
        lines.append("")
    return "\n".join(lines)


def resvg():
    exe = os.environ.get("RESVG") or shutil.which("resvg")
    if exe:
        return exe
    guess = os.path.join(os.environ.get("LOCALAPPDATA", ""), "resvg", "resvg.exe")
    return guess if os.path.exists(guess) else None


def main():
    out = os.path.join(APP, "lib", "widgets", "mimi_star_art.dart")
    with open(out, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(dart_file())
    print("wrote", os.path.relpath(out, APP))

    exe = resvg()
    png = os.path.join(APP, "web", "icons", "mimi-star-192.png")
    if not exe:
        print("resvg not found – left", os.path.relpath(png, APP), "as it is")
        return
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "star.svg")
        with open(src, "w", encoding="utf-8") as fh:
            fh.write(svg("calm", "disc"))
        subprocess.run([exe, "-w", "192", "-h", "192", src, png], check=True)
    print("wrote", os.path.relpath(png, APP))


if __name__ == "__main__":
    sys.exit(main())
