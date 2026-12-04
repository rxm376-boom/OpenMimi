// The logged-out landing's pieces (FRONT-DOOR, Sep 18 2026).
//
// The composition lives in landing_screen.dart; this file holds what it is
// made of:
//
//   * THE WALL – slow, tilted columns of what Mimi does on the "Plans for
//     now." side: her notices with a one-tap fix, things she has done, the
//     notifications you get, and the event widgets she builds. Every line is
//     one the product really produces (the notices are watchers.ex titles);
//     nothing here advertises a capability the platform does not have. No
//     Mimi badge on the cards – the owner found it distracting.
//   * THE EVENING – the "Memories for later." side: a dusk gradient, stars and
//     a string of lights along the seam.
//   * THE MEMORY SLOTS – two polaroids, each rotating through its own group of
//     events: the pinned photo, the event's name, and its motif as a sticker.
//
// The motif stickers are drawn from a tiny local SVG vocabulary rather than
// real generated motifs – the landing has no server to ask. No `<pattern>`
// (flutter_svg cannot draw one; see autogenesis/CLAUDE.md).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../widgets/mimi_wordmark.dart';
import '../widgets/word_fit.dart';
import '../widgets/mimi_ui.dart';

const Color kLandingInk = Color(0xFF12374A);
const Color kLandingBody = Color(0xFF3F5A68);
const Color kLandingPaper = Color(0xFFF3FAFD);
const Color kLandingBlue = Color(0xFF2E9BC9);
const Color _muted = Color(0xFF6A8290);

const List<Color> kLandingNowGradient = [Color(0xFF2E9BC9), Color(0xFF7C3AED)];
const List<Color> kLandingLaterGradient = [Color(0xFFFF8FB8), Color(0xFFFFB020)];

// ---- motif stickers ---------------------------------------------------------

const Map<String, List<String>> _palettes = {
  'tomato': ['#FF6B4A', '#FFE7C2', '#2B1B4A'],
  'sky': ['#87CEEB', '#0B3954', '#FFD166'],
  'violet': ['#6D3CE0', '#F6C9FF', '#FFB020'],
  'forest': ['#1F5E4A', '#F2E6C9', '#F28F3B'],
  'pink': ['#FF8FB8', '#3A1238', '#FFF1C9'],
  'night': ['#13233A', '#F7C548', '#7FD1E8'],
  'lime': ['#C9F27A', '#1E2A14', '#FF5DA2'],
  'sand': ['#F3D9B1', '#B8432F', '#22313F'],
};

String _n(double v) => v.toStringAsFixed(1);

/// A small motif drawing (200x250) in one of six shapes. Public for tests.
String landingMotifSvg(String kind, String palette) {
  final p = _palettes[palette] ?? _palettes['sky']!;
  final bg = p[0], fg = p[1], ac = p[2];
  final s = StringBuffer();
  switch (kind) {
    case 'sun':
      s.write('<circle cx="100" cy="185" r="82" fill="$fg"/>');
      for (var i = 0; i < 5; i++) {
        s.write('<rect x="0" y="${158 + i * 17}" width="200" height="${_n(3 + i * 2.4)}" fill="$bg"/>');
      }
      s.write('<circle cx="164" cy="96" r="11" fill="$ac"/>');
    case 'dots':
      for (var r = 0; r < 6; r++) {
        for (var c = 0; c < 6; c++) {
          s.write('<circle cx="${20 + c * 32}" cy="${100 + r * 30}" '
              'r="${(r + c) % 3 == 0 ? 12 : 8}" fill="${(r + c).isOdd ? fg : ac}"/>');
        }
      }
    case 'wave':
      for (var i = 0; i < 5; i++) {
        final y = 110 + i * 30;
        s.write('<path d="M-10 $y C 40 ${y - 34}, 90 ${y + 34}, 140 $y S 230 ${y - 30}, 230 $y" '
            'stroke="${i.isOdd ? fg : ac}" stroke-width="13" fill="none" stroke-linecap="round"/>');
      }
    case 'burst':
      for (var i = 0; i < 14; i++) {
        final a1 = math.pi + i * math.pi / 14, a2 = a1 + math.pi / 28;
        s.write('<path d="M100 250 L${_n(100 + 320 * math.cos(a1))} ${_n(250 + 320 * math.sin(a1))} '
            'L${_n(100 + 320 * math.cos(a2))} ${_n(250 + 320 * math.sin(a2))}Z" fill="$fg" fill-opacity="0.6"/>');
      }
      s.write('<circle cx="100" cy="250" r="48" fill="$ac"/>');
    case 'blob':
      s.write('<ellipse cx="60" cy="195" rx="95" ry="70" fill="$fg" transform="rotate(-20 60 195)"/>'
          '<ellipse cx="160" cy="135" rx="58" ry="82" fill="$ac" transform="rotate(25 160 135)"/>');
    default: // check
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 5; c++) {
          if ((r + c).isOdd) {
            s.write('<rect x="${c * 40}" y="${132 + r * 30}" width="40" height="30" fill="$fg"/>');
          }
        }
      }
      s.write('<circle cx="150" cy="112" r="22" fill="$ac"/>');
  }
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 250">'
      '<rect width="200" height="250" fill="$bg"/>$s</svg>';
}

class LandingMotif extends StatelessWidget {
  const LandingMotif({super.key, required this.kind, required this.palette});

  final String kind;
  final String palette;

  @override
  Widget build(BuildContext context) =>
      SvgPicture.string(landingMotifSvg(kind, palette), fit: BoxFit.cover);
}

// ---- small type helpers -----------------------------------------------------

/// A word painted in a gradient (the "now." and "later." of the headlines).
class LandingGradientText extends StatelessWidget {
  const LandingGradientText(this.text, {super.key, required this.style, required this.colors, this.textScaler});

  final String text;
  final TextStyle style;
  final List<Color> colors;

  /// Pass [TextScaler.noScaling] inside a WidgetSpan: the line it sits in
  /// already scales it, and scaling it again draws the word far too big.
  final TextScaler? textScaler;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => LinearGradient(colors: colors).createShader(Offset.zero & bounds.size),
      child: Text(text, style: style, textScaler: textScaler),
    );
  }
}

/// "Plans / for now." and "Memories / for later.": two lines, the last word in
/// a gradient. One Text.rich so it wraps rather than overflows at the largest
/// text sizes.
class LandingHeadline extends StatelessWidget {
  const LandingHeadline({
    super.key,
    required this.first,
    required this.lead,
    required this.word,
    required this.size,
    required this.color,
    required this.gradient,
    this.italic = false,
    this.textAlign = TextAlign.start,
    this.screenBound = false,
    this.gutter = 40,
  });

  final String first;
  final String lead;
  final String word;
  final double size;
  final Color color;
  final List<Color> gradient;
  final bool italic;
  final TextAlign textAlign;

  /// Measure against the screen rather than the layout (WordFit's mode for
  /// places under an intrinsic-size query – the device layout is one).
  final bool screenBound;

  /// With [screenBound]: the screen width minus the width the headline has.
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final style = mimiHeaderStyle(TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w900,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      height: 0.95,
      letterSpacing: -size * 0.035,
      color: color,
    ));
    // Words stay whole at the largest text sizes: "Plans" and "Memories"
    // shrink just enough to fit rather than breaking mid-word.
    return WordFit(
      text: '$first $lead$word',
      style: style,
      screenBound: screenBound,
      gutter: gutter,
      child: Text.rich(
        TextSpan(
          style: style,
          children: [
            TextSpan(text: '$first\n$lead'),
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              // Italic glyphs lean past their advance; the padding keeps the
              // gradient's last letter from being clipped.
              child: Padding(
                padding: EdgeInsets.only(right: italic ? size * 0.08 : 0),
                child: LandingGradientText(word, style: style, colors: gradient, textScaler: TextScaler.noScaling),
              ),
            ),
          ],
        ),
        textAlign: textAlign,
      ),
    );
  }
}

/// The wordmark on a near-white pill, so it reads over the moving wall.
class LandingWordmarkPill extends StatelessWidget {
  const LandingWordmarkPill({super.key, required this.fontSize});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: fontSize * 0.6, vertical: fontSize * 0.32),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(999),
        boxShadow: [BoxShadow(color: kLandingInk.withValues(alpha: 0.14), blurRadius: 24, offset: const Offset(0, 8))],
      ),
      child: MimiWordmark(color: kLandingBlue, fontSize: fontSize),
    );
  }
}

/// Paints the page ground behind [child] and a fade above it, feathered on the
/// right, so the wall dissolves before it reaches the words.
class LandingDissolve extends StatelessWidget {
  const LandingDissolve({required this.child, required this.fade, required this.feather, required this.reach});

  final Widget child;

  /// Height of the fade above the words.
  final double fade;

  /// Width of the soft right edge past the words.
  final double feather;

  /// How far the ground extends left and below, to the page edges.
  final double reach;

  @override
  Widget build(BuildContext context) {
    Widget feathered(Widget w) => ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (b) => LinearGradient(
            colors: const [Colors.white, Colors.white, Color(0x00FFFFFF)],
            stops: [0, 1 - feather / math.max(b.width, feather + 1), 1],
          ).createShader(Offset.zero & b.size),
          child: w,
        );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -reach,
          right: -feather,
          top: -fade,
          height: fade,
          // Eased, not linear: a straight ramp reads as a hard line where it
          // reaches full strength.
          child: feathered(const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00F3FAFD), Color(0x66F3FAFD), Color(0xD9F3FAFD), kLandingPaper],
                stops: [0, 0.4, 0.75, 1],
              ),
            ),
          )),
        ),
        Positioned(
          left: -reach,
          right: -feather,
          top: 0,
          bottom: -reach,
          child: feathered(const ColoredBox(color: kLandingPaper)),
        ),
        child,
      ],
    );
  }
}

// ---- the wall ---------------------------------------------------------------

BoxDecoration _cardBox(Color color, {double radius = 16}) => BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      boxShadow: [BoxShadow(color: kLandingInk.withValues(alpha: 0.18), blurRadius: 28, offset: const Offset(0, 12))],
    );

TextStyle _eyebrow(Color c) => TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w700, letterSpacing: 1.8, color: c);

Widget _card(Color color, Widget child, {EdgeInsets padding = const EdgeInsets.fromLTRB(16, 13, 16, 13), double radius = 16}) =>
    Container(decoration: _cardBox(color, radius: radius), padding: padding, child: child);

Widget _bar(double frac, Color fg, Color bg, {double height = 8}) => Container(
      height: height,
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(height / 2)),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: frac,
        child: Container(decoration: BoxDecoration(color: fg, borderRadius: BorderRadius.circular(height / 2))),
      ),
    );

Widget _pill(String label, Color bg, Color fg) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: fg)),
    );

/// Something Mimi noticed, with its one-tap fix.
Widget _notice(String context, String line, String action) => _card(
      Colors.white,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context, style: const TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600, color: kMimiMuted)),
          const SizedBox(height: 8),
          Text(line, style: const TextStyle(fontSize: MimiType.lead, height: 1.35, fontWeight: FontWeight.w700, color: kMimiText)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            _pill(action, kLandingInk, Colors.white),
            _pill('Later', kChromeButtonGround, kMimiInk),
          ]),
        ],
      ),
      radius: 18,
    );

/// Something Mimi already did.
Widget _done(String text) => _card(
      Colors.white,
      Row(children: [
        Container(
          width: 20,
          height: 20,
          decoration: const BoxDecoration(color: Color(0xFF2E9E6A), shape: BoxShape.circle),
          child: const Icon(Icons.check_rounded, size: 14, color: Colors.white),
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(text, style: const TextStyle(fontSize: MimiType.body, height: 1.3, fontWeight: FontWeight.w700, color: kMimiText))),
      ]),
      padding: const EdgeInsets.fromLTRB(11, 11, 14, 11),
      radius: 999,
    );

/// A notification as it lands on the device.
Widget _push(String kind, String palette, String event, String line, String time) => _card(
      Colors.white,
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: SizedBox(width: 44, height: 44, child: LandingMotif(kind: kind, palette: palette)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(event, style: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700, color: kMimiText)),
            const SizedBox(height: 2),
            Text(line, style: const TextStyle(fontSize: MimiType.body, height: 1.3, color: kMimiMuted)),
          ]),
        ),
        const SizedBox(width: 8),
        Text(time, style: const TextStyle(fontSize: MimiType.body, color: Color(0xFF8BA0AB))),
      ]),
      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
      radius: 18,
    );

Widget _voteRow(String label, String count, double frac, Color text, Color fg, Color bg, {bool lead = false}) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: lead ? FontWeight.w700 : FontWeight.w600, color: text))),
          Text(count, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: text)),
        ]),
        const SizedBox(height: 5),
        _bar(frac, fg, bg),
      ]),
    );

Widget _avatars(Color ring) {
  const colors = [Color(0xFFFFD166), Color(0xFF7C3AED), Color(0xFF0891B2)];
  return SizedBox(
    width: 28 + 2 * 19,
    height: 28,
    child: Stack(children: [
      for (var i = 0; i < colors.length; i++)
        Positioned(
          left: i * 19.0,
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: colors[i], shape: BoxShape.circle, border: Border.all(color: ring, width: 2)),
          ),
        ),
    ]),
  );
}

/// Every card on the wall, in wall order. Public for tests.
List<Widget> landingWallCards() {
  const tomato = Color(0xFFFF6B4A), cream = Color(0xFFFFE7C2), plum = Color(0xFF2B1B4A);
  const lime = Color(0xFFC9F27A), limeInk = Color(0xFF1E2A14);
  const forest = Color(0xFF1F5E4A), forestInk = Color(0xFFF2E6C9);
  return [
    _card(
      tomato,
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // One word, never broken mid-word: it shrinks to fit at 390
            // (walk, Journey 35: "FRIENDSGIVI / NG").
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text('FRIENDSGIVING', maxLines: 1, softWrap: false, style: _eyebrow(cream)),
            ),
            const SizedBox(height: 4),
            const Text('Dessert – still needed', style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700, color: Colors.white)),
          ]),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(color: plum, borderRadius: BorderRadius.circular(10)),
          child: const Text('Claim', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: Colors.white)),
        ),
      ]),
    ),
    _notice('Friendsgiving · now', 'A vegetarian is coming – no veggie main claimed', 'Ask Sam'),
    Container(
      decoration: _cardBox(Colors.white),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: MimiBrand.skyBlue,
          padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
          child: Text('REUNION · PICK A NIGHT', style: _eyebrow(const Color(0xFF0B3954))),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 13),
          child: Column(children: [
            _voteRow('Fri, Sep 12', '4', 0.57, kLandingInk, MimiBrand.skyBlue, const Color(0xFFE6F4FA)),
            _voteRow('Sat, Sep 20', '7', 1, kMimiInk, kLandingBlue, const Color(0xFFE6F4FA), lead: true),
          ]),
        ),
      ]),
    ),
    _done("Sent tomorrow's plan to 12 people"),
    _card(
      lime,
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text("BOOK CLUB · NEXT MONTH'S BOOK", style: _eyebrow(const Color(0xFF3D5A1A))),
        _voteRow('Piranesi', '6', 1, limeInk, limeInk, limeInk.withValues(alpha: 0.14), lead: true),
        _voteRow('Intermezzo', '4', 0.66, limeInk, const Color(0xFF4E6B2A), limeInk.withValues(alpha: 0.14)),
        _voteRow('Demon Copperhead', '2', 0.33, limeInk, const Color(0xFF4E6B2A), limeInk.withValues(alpha: 0.14)),
      ]),
    ),
    _notice('Book club · 2m', "3 haven't answered · quiet for 4 days", 'Nudge them'),
    _card(
      const Color(0xFFFF8FB8),
      Row(mainAxisSize: MainAxisSize.min, children: [
        _avatars(const Color(0xFFFF8FB8)),
        const SizedBox(width: 10),
        const Flexible(child: Text('12 going · 3 maybe', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: Color(0xFF3A1238)))),
      ]),
      padding: const EdgeInsets.fromLTRB(10, 9, 16, 9),
      radius: 999,
    ),
    _card(
      Colors.white,
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          // "· THE GOAL" was the kicker the `goal` time shape put on a share
          // card, and that shape is gone (UX-AUDIT-9, Sep 20 2026). The card
          // itself is MORE true than before, not less: a salon pop-up raising
          // money is exactly the case that survived — a dated event with an
          // amount outcome — and the bar under it is still drawn, now off the
          // outcome rather than off a shape. So it wears the kicker a dated
          // event actually gets, which is its day. A landing page showing a
          // string the product no longer produces is a promise it cannot keep.
          Expanded(child: Text('SALON POP-UP · SAT, NOV 20', style: _eyebrow(_muted))),
          const Text('32%', style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: Color(0xFF15803D))),
        ]),
        const SizedBox(height: 8),
        _bar(0.32, const Color(0xFF15803D), const Color(0x2615803D), height: 10),
        const SizedBox(height: 8),
        const Text('\$640 of \$2,000 raised', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: kLandingBody)),
      ]),
    ),
    _card(
      forest,
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('BIRTHDAY DINNER · WHERE?', style: _eyebrow(const Color(0xFFF2B98A))),
        const SizedBox(height: 3),
        Text('Place not picked yet – vote', style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600, color: forestInk.withValues(alpha: 0.8))),
        const SizedBox(height: 10),
        _placeRow("Lucia's, Mission St", '5', filled: true),
        const SizedBox(height: 7),
        _placeRow("The rooftop at Sam's", '3', filled: false),
      ]),
    ),
    _card(
      Colors.white,
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('GAME NIGHT · BRACKET', style: _eyebrow(_muted)),
        const SizedBox(height: 8),
        const Row(children: [
          Text('Sam', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: kLandingInk)),
          Expanded(child: Text('SEMIS', textAlign: TextAlign.center, style: TextStyle(fontSize: MimiType.micro, fontWeight: FontWeight.w700, color: _muted))),
          Text('Riley', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: kLandingInk)),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _bar(1, kLandingBlue, const Color(0xFFE6F4FA), height: 6)),
          const SizedBox(width: 4),
          Expanded(child: _bar(0, kLandingBlue, const Color(0xFFE6F4FA), height: 6)),
        ]),
      ]),
    ),
    _notice('Picnic · 9am', '70% chance of rain Saturday', 'Blast'),
    _card(
      const Color(0xFF6D3CE0),
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('SECRET SANTA', style: _eyebrow(const Color(0xFFF6C9FF))),
        const SizedBox(height: 4),
        const Text('You drew Priya. Shh.', style: TextStyle(fontSize: MimiType.section, fontWeight: FontWeight.w800, color: Colors.white)),
      ]),
    ),
    _done('Reminded 4 people about the carpool'),
    _push('dots', 'night', 'Deck Night', 'Priya is going (+1)', 'now'),
    _card(
      Colors.white,
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('VOLUNTEER SHIFTS', style: _eyebrow(_muted)),
        const SizedBox(height: 8),
        _bar(0.6, const Color(0xFFB45309), const Color(0x26B45309)),
        const SizedBox(height: 8),
        const Text('3 of 5 filled · Sat 9–12', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: kLandingBody)),
      ]),
    ),
    _notice('Supper club · 5m', '2 spots open · 5 waiting', 'Offer them'),
    _card(
      plum,
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('TONIGHT · THE PLAN', style: _eyebrow(const Color(0xFFFFB4A0))),
        const SizedBox(height: 8),
        Row(children: [
          const SizedBox(width: 46, child: Text('7:00', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w800, color: cream))),
          const Expanded(child: Text('Dinner', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: cream))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(color: tomato, borderRadius: BorderRadius.circular(999)),
            child: const Text('NOW', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1, color: Colors.white)),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          SizedBox(width: 46, child: Text('8:30', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w800, color: cream.withValues(alpha: 0.7)))),
          Text('Pie + charades', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: cream.withValues(alpha: 0.7))),
        ]),
      ]),
    ),
    _push('dots', 'lime', 'Secret Santa', 'Everyone has drawn a name', '3h'),
  ];
}

Widget _placeRow(String label, String count, {required bool filled}) {
  const ink = Color(0xFFF2E6C9);
  return Row(children: [
    Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        color: filled ? const Color(0xFFF28F3B) : null,
        shape: BoxShape.circle,
        border: filled ? null : Border.all(color: ink, width: 1.5),
      ),
    ),
    const SizedBox(width: 9),
    Expanded(child: Text(label, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: filled ? FontWeight.w700 : FontWeight.w600, color: filled ? ink : ink.withValues(alpha: 0.85)))),
    Text(count, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: filled ? ink : ink.withValues(alpha: 0.85))),
  ]);
}

/// One scrolling column. The cards are laid out twice and slid by half the
/// column's own height, so the loop has no seam. The column is cached behind a
/// RepaintBoundary and only its translation changes per frame.
class _WallColumn extends StatelessWidget {
  const _WallColumn({required this.clock, required this.phase, required this.down, required this.cards, required this.gap});

  final Animation<double> clock;
  final double phase;
  final bool down;
  final List<Widget> cards;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: clock,
      child: RepaintBoundary(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final c in [...cards, ...cards]) Padding(padding: EdgeInsets.only(bottom: gap), child: c),
          ],
        ),
      ),
      builder: (context, child) {
        final v = (clock.value + phase) % 1.0;
        return FractionalTranslation(translation: Offset(0, down ? -(1 - v) * 0.5 : -v * 0.5), child: child);
      },
    );
  }
}

/// The tilted wall filling whatever box it is given.
class LandingWall extends StatelessWidget {
  const LandingWall({super.key, required this.clock, required this.columnWidth, required this.gap});

  final Animation<double> clock;
  final double columnWidth;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      final extraW = w * 0.25 + columnWidth;
      final extraH = h * 0.6 + 200;
      final boxW = w + extraW * 2;
      final count = (boxW / (columnWidth + gap)).ceil();
      final cards = landingWallCards();
      // The wall is a PICTURE of the product, not text to read: it keeps one
      // text size and is hidden from screen readers. Everything a visitor
      // reads or taps (the headlines, the lines under them, the buttons)
      // still follows the device's text size.
      return ExcludeSemantics(
        child: MediaQuery.withNoTextScaling(
          child: _clipped(cards, w, h, extraW, extraH, boxW, count),
        ),
      );
    });
  }

  Widget _clipped(List<Widget> cards, double w, double h, double extraW, double extraH, double boxW, int count) {
    return ClipRect(
      child: Stack(children: [
        Positioned(
          left: -extraW,
          top: -extraH / 2,
          width: boxW,
          height: h + extraH,
          child: Transform.rotate(
            angle: -8 * math.pi / 180,
            child: Stack(clipBehavior: Clip.none, children: [
              for (var i = 0; i < count; i++)
                Positioned(
                  left: i * (columnWidth + gap),
                  top: 0,
                  width: columnWidth,
                  child: _WallColumn(
                    clock: clock,
                    phase: (i * 0.37) % 1.0,
                    down: i.isOdd,
                    gap: gap,
                    cards: [...cards.skip((i * 7) % cards.length), ...cards.take((i * 7) % cards.length)],
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ---- the evening ------------------------------------------------------------

/// The dusk ground, its stars and a string of lights along the seam from
/// [seamA] to [seamB]. [region] is the dusk's outline in the painter's box.
class LandingDuskPainter extends CustomPainter {
  LandingDuskPainter({
    required this.region,
    required this.seamA,
    required this.seamB,
    required this.swags,
    required this.sag,
    this.stars = 30,
  });

  final Path Function(Size) region;
  final Offset Function(Size) seamA;
  final Offset Function(Size) seamB;
  final int swags;
  final Offset sag;
  final int stars;

  static const _dusk = [Color(0xFF1B2A6B), Color(0xFF3B2285), Color(0xFF7A2A8C), Color(0xFFD9467A)];
  static const _bulbs = [Color(0xFFFFD166), Color(0xFFFF8FB8), MimiBrand.skyBlue, Color(0xFFC9F27A), Color(0xFFFFB020)];

  @override
  void paint(Canvas canvas, Size size) {
    final path = region(size);
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipPath(path);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(-0.35, -1),
          end: Alignment(0.35, 1),
          colors: _dusk,
          stops: [0, 0.42, 0.74, 1],
        ).createShader(rect),
    );
    final rnd = math.Random(11);
    final b = path.getBounds();
    for (var i = 0; i < stars; i++) {
      final p = Offset(b.left + rnd.nextDouble() * b.width, b.top + rnd.nextDouble() * b.height * 0.65);
      canvas.drawCircle(p, 0.8 + rnd.nextDouble() * 1.2, Paint()..color = Colors.white.withValues(alpha: 0.35 + rnd.nextDouble() * 0.6));
    }
    canvas.restore();

    final a0 = seamA(size), b0 = seamB(size);
    final wire = Path();
    final glow = Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    var k = 0;
    for (var i = 0; i < swags; i++) {
      final a = Offset.lerp(a0, b0, i / swags)!;
      final e = Offset.lerp(a0, b0, (i + 1) / swags)!;
      final c = (a + e) / 2 + sag * 2;
      wire
        ..moveTo(a.dx, a.dy)
        ..quadraticBezierTo(c.dx, c.dy, e.dx, e.dy);
      for (final t in const [0.2, 0.4, 0.6, 0.8]) {
        final p = a * ((1 - t) * (1 - t)) + c * (2 * (1 - t) * t) + e * (t * t);
        final color = _bulbs[k++ % _bulbs.length];
        canvas.drawCircle(p, 11, glow..color = color.withValues(alpha: 0.4));
        canvas.drawCircle(p + const Offset(0, 3), 4.5, Paint()..color = color);
      }
    }
    canvas.drawPath(
      wire,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xB31A1330),
    );
  }

  @override
  bool shouldRepaint(LandingDuskPainter old) => false;

  // A painter claims every tap in its box unless told otherwise, and this one
  // spans the whole landing on a wide screen – it swallowed the clicks meant
  // for the button beneath it. It is scenery: never a hit target.
  @override
  bool? hitTest(Offset position) => false;
}

// ---- the memory slots -------------------------------------------------------

class LandingMemory {
  const LandingMemory(this.asset, this.name, this.motif, this.palette);

  final String asset;
  final String name;
  final String motif;
  final String palette;
}

/// Each slot rotates through its own group of events.
const kLandingMemoryGroups = [
  [
    LandingMemory('assets/landing/maya.jpg', 'Maya turns 30', 'blob', 'pink'),
    LandingMemory('assets/landing/friendsgiving.jpg', 'Friendsgiving', 'sun', 'tomato'),
    LandingMemory('assets/landing/ski_house.jpg', 'Ski House', 'burst', 'violet'),
  ],
  [
    LandingMemory('assets/landing/deck_night.jpg', 'Deck Night', 'dots', 'night'),
    LandingMemory('assets/landing/picnic.jpg', 'Picnic', 'wave', 'forest'),
    LandingMemory('assets/landing/housewarming.jpg', 'Housewarming', 'check', 'sky'),
  ],
];

/// The clock's period. Divisible by the slot step so the rotation never jumps
/// when the clock wraps.
const Duration kLandingClock = Duration(seconds: 54);
const double _slotStepSeconds = 3;

class _MemorySlot extends StatelessWidget {
  const _MemorySlot({
    required this.clock,
    required this.group,
    required this.photo,
    required this.offsetSeconds,
    required this.degrees,
    this.stickerLeft = false,
  });

  final Animation<double> clock;
  final List<LandingMemory> group;
  final double photo;
  final double offsetSeconds;
  final double degrees;

  /// Which side of the photo the motif sticker sits on – the outer side, so
  /// the other slot never covers it.
  final bool stickerLeft;

  @override
  Widget build(BuildContext context) {
    final width = photo + 18;
    return Transform.rotate(
      angle: degrees * math.pi / 180,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          width: width,
          padding: const EdgeInsets.fromLTRB(9, 9, 9, 0),
          decoration: BoxDecoration(
            color: const Color(0xFFFBFAF6),
            borderRadius: BorderRadius.circular(3),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.38), blurRadius: 40, offset: const Offset(0, 20))],
          ),
          child: AnimatedBuilder(
            animation: clock,
            builder: (context, _) {
              final seconds = clock.value * kLandingClock.inSeconds + offsetSeconds;
              final i = (seconds / _slotStepSeconds).floor() % group.length;
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 700),
                child: _SlotFace(key: ValueKey(i), memory: group[i], photo: photo, stickerLeft: stickerLeft),
              );
            },
          ),
        ),
        Positioned(
          top: -11,
          left: width / 2 - 32,
          child: Transform.rotate(
            angle: -4 * math.pi / 180,
            child: Container(width: 64, height: 22, color: const Color(0xCCFFECBE)),
          ),
        ),
      ]),
    );
  }
}

class _SlotFace extends StatelessWidget {
  const _SlotFace({super.key, required this.memory, required this.photo, this.stickerLeft = false});

  final LandingMemory memory;
  final double photo;
  final bool stickerLeft;

  @override
  Widget build(BuildContext context) {
    final sticker = math.max(34.0, photo * 0.3);
    return Stack(clipBehavior: Clip.none, children: [
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: photo,
          height: photo,
          child: Image.asset(memory.asset, fit: BoxFit.cover, excludeFromSemantics: true),
        ),
        SizedBox(
          width: photo,
          child: Padding(
            padding: EdgeInsets.fromLTRB(2, photo * 0.07, 2, photo * 0.09),
            // Part of the picture: it shrinks to fit its photo rather than
            // cutting the event's name off.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                memory.name,
                maxLines: 1,
                style: mimiHeaderStyle(TextStyle(
                  fontSize: math.max(12.0, photo * 0.1),
                  fontWeight: FontWeight.w700,
                  fontStyle: FontStyle.italic,
                  color: const Color(0xFF2B2B2B),
                )),
              ),
            ),
          ),
        ),
      ]),
      Positioned(
        right: stickerLeft ? null : -sticker * 0.4,
        left: stickerLeft ? -sticker * 0.4 : null,
        bottom: photo * 0.2,
        child: Transform.rotate(
          angle: (stickerLeft ? -9 : 9) * math.pi / 180,
          child: Container(
            width: sticker,
            height: sticker * 1.25,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 18, offset: const Offset(0, 8))],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LandingMotif(kind: memory.motif, palette: memory.palette),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// The two memory slots, overlapping. The first sits lower and the second
/// overlaps only its PHOTO's top corner – never a caption – and each sticker
/// sits on its photo's outer side.
class LandingMemoryPair extends StatelessWidget {
  const LandingMemoryPair({super.key, required this.clock, required this.photo});

  final Animation<double> clock;
  final double photo;

  /// The pair's footprint for a given photo size.
  static double widthFor(double photo) => photo * 1.72 + 36;
  static double heightFor(double photo) => photo * 1.62 + 24;

  /// The largest photo whose pair fits [width] × [height].
  static double photoFor(double width, double height) =>
      math.min((width - 36) / 1.72, (height - 24) / 1.62);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widthFor(photo),
      height: heightFor(photo),
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          left: 0,
          top: photo * 0.34,
          child: _MemorySlot(
            clock: clock,
            group: kLandingMemoryGroups[0],
            photo: photo,
            offsetSeconds: 0,
            degrees: -5,
            stickerLeft: true,
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          child: _MemorySlot(clock: clock, group: kLandingMemoryGroups[1], photo: photo, offsetSeconds: 1.5, degrees: 5),
        ),
      ]),
    );
  }
}
