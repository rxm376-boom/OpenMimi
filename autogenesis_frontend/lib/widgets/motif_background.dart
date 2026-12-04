import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../renderer/design_tokens.dart';
import 'text_roles.dart';

/// VISUAL-PLAN — the event's generated artwork, painted from the event's theme.
///
/// The server composes the motif per surface and sends it with its ROLE NAMES
/// still in place (`fill="accent"`, `fill="surface-alt"`, …). This file is the
/// client half: it substitutes those five names for the colors `DesignTokens`
/// resolved for THIS page, in THIS brightness.
///
/// That is what makes a theme change a repaint rather than a regeneration, and
/// what makes dark mode work without a second motif: the ground tones and the
/// text color flip with the tokens, so the artwork flips with the page.
///
/// The artwork is decorative by construction. It is never in the AST, it holds
/// no state, it carries no text and it takes no taps — so it needs no audience
/// resolution, no accessibility semantics and no place in `page_text`. It is
/// wrapped in [ExcludeSemantics] and [IgnorePointer] to make that literal.
class MotifPaint {
  /// The role vocabulary, mirroring `Autogenesis.Motif.Palette.roles/0`.
  ///
  /// A role the server knows and this map does not would be left as the literal
  /// word "accent3" in a fill attribute, which flutter_svg renders as black.
  /// If a role is ever added, it is added in both places.
  ///
  /// The two accents are the drawing's versions (`artAccent`): moved by
  /// lightness until they show on the page's ground, so a dark page's
  /// artwork in a deep accent is not drawn into the dark.
  static Map<String, String> rolesFor(DesignTokens t) => {
    'accent': _hex(t.artAccent),
    'accent2': _hex(t.artAccent2),
    'surface': _hex(t.bg),
    'surface-alt': _hex(t.surfaceAlt),
    'ink': _hex(t.text),
  };

  /// The motif's OWN palette for this brightness, from `build['motif']`.
  ///
  /// Roles resolve from the theme; slots do not, and that is the point. A host
  /// who asked for a rainbow keeps the rainbow through a restyle, because those
  /// colors are the subject rather than the styling. `palette_dark` is used only
  /// when it exists and the page is actually dark.
  static Map<String, String> slotsFor(Map? motif, DesignTokens t) {
    if (motif == null) return const {};
    final dark = motif['palette_dark'];
    final light = motif['palette'];
    final chosen = (t.isDark && dark is Map && dark.isNotEmpty) ? dark : light;
    if (chosen is! Map) return const {};

    final out = <String, String>{};
    chosen.forEach((k, v) {
      if (k is String && v is String && v.startsWith('#')) out[k] = v;
    });
    return out;
  }

  /// Substitute role names for concrete colors. Returns null for null input, so
  /// a caller can pass a possibly-absent motif straight through.
  ///
  /// Only the three color attributes are touched, and only when the WHOLE
  /// attribute value is a role name — the server's validator has already
  /// guaranteed that is the only thing they can contain, and matching on the
  /// closing quote is what keeps `surface` from eating `surface-alt`.
  static String? paint(String? svg, DesignTokens tokens, {Map? motif}) {
    if (svg == null || svg.isEmpty) return null;

    // Slots first, then roles — a slot may never shadow a role, and building
    // the map in this order means a malformed palette cannot redefine what
    // `accent` means. Longest name first so `surface` cannot eat `surface-alt`.
    final names = <String, String>{
      ...slotsFor(motif, tokens),
      ...rolesFor(tokens),
    };
    final ordered = names.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    var out = svg;
    for (final name in ordered) {
      for (final attr in const ['fill', 'stroke', 'stop-color']) {
        out = out.replaceAll('$attr="$name"', '$attr="${names[name]}"');
      }
    }
    return out;
  }

  /// Resolve ONE colour name — a role or one of the artwork's own slots — the
  /// way a fill attribute inside the artwork would be resolved.
  ///
  /// EVENT-IMAGE-PLAN §1: the display block carries a name like everything else
  /// in a motif, so it has to go through this same map. A name resolved
  /// anywhere else would drift from the artwork it sits on, and an unresolved
  /// one would render as the literal word.
  static Color? colorFor(String? name, DesignTokens tokens, {Map? motif}) {
    if (name == null || name.isEmpty) return null;
    final names = <String, String>{
      ...slotsFor(motif, tokens),
      ...rolesFor(tokens),
    };
    final hex = names[name];
    if (hex == null) return null;
    final n = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
    return n == null ? null : Color(0xFF000000 | n);
  }

  static String _hex(Color c) =>
      '#${(c.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
}

/// The one glyph a motif may put on a surface, drawn by the PLATFORM.
///
/// EVENT-IMAGE-PLAN §1. The artwork itself contains no text — the server's
/// validator rejects it outright — so a big "26" on a 26th birthday arrives as
/// a small declaration (a string, a colour name, a position and a size as
/// percentages) and this widget draws it in the event's own display face.
///
/// That is what keeps it EDITABLE: the string is a field on the event, so
/// changing it is a write, not a regeneration.
/// Line spacing for a multi-line display, as a multiple of the font size.
///
/// Mirrors `Autogenesis.Motif.Display.line_height/0`. The server lays the card
/// and the poster out at this lead and decides whether a block fits with it, so
/// a different number here would put the same words in different places on two
/// surfaces.
const double kMotifLineHeight = 1.04;

class MotifDisplay extends StatelessWidget {
  const MotifDisplay({
    super.key,
    required this.display,
    this.tokens,
    this.color,
    this.motif,
  });

  /// The `display` block from `build['motif']`.
  final Map? display;

  /// The event page's tokens, which carry the display face and the palette.
  /// NULL is legitimate: the archive tile draws the same glyph on the home
  /// rail, where the event's tokens are not in scope and the server has
  /// already resolved the colour. One placement implementation either way -
  /// a second copy of the x/y/size/rotate maths is how the word ends up
  /// sitting in two different places on two surfaces.
  final DesignTokens? tokens;

  /// Overrides the palette lookup. Used by the caller that has no tokens.
  final Color? color;
  final Map? motif;

  @override
  Widget build(BuildContext context) {
    final d = display;
    if (d == null) return const SizedBox.shrink();

    final raw = '${d['text'] ?? ''}';
    if (raw.trim().isEmpty) return const SizedBox.shrink();
    // ARTWORK-PLAN - the display is up to three lines now. The server wraps and
    // sends `lines`; this only cases them, exactly as it already cased `text`.
    // Splitting the string here as well would be a second wrap implementation,
    // which is the thing this widget exists to prevent.
    final lines = _linesOf(d, raw);
    if (lines.isEmpty) return const SizedBox.shrink();

    final x = _num(d['x'], 50).clamp(0, 100).toDouble();
    final y = _num(d['y'], 48).clamp(0, 100).toDouble();
    final size = _num(d['size'], 54).clamp(8, 100).toDouble();
    final rotate = _num(d['rotate'], 0).clamp(-30, 30).toDouble();
    final t = tokens;
    // Words on the artwork read as text on the page's ground (`artInk`, 3:1)
    // – a wine "30" on a dark page was all but invisible (journey 10).
    final ink = color ??
        (t == null
            ? null
            : t.artInk(MotifPaint.colorFor(d['role'] as String?, t, motif: motif) ?? t.accent));

    return LayoutBuilder(
      builder: (context, constraints) {
        final h = constraints.maxHeight;
        if (!h.isFinite || h <= 0) return const SizedBox.shrink();

        return Align(
          // Alignment runs -1..1 across the box, so a percentage across the
          // surface is the same number the server composes with.
          alignment: Alignment(x / 50 - 1, y / 50 - 1),
          child: Transform.rotate(
            angle: rotate * 3.1415926535 / 180,
            // THE SERVER ESTIMATES A LINE'S WIDTH AND THIS MEASURES IT.
            // `Display.fit_size/4` predicts the width from an average glyph
            // advance because resvg offers no metrics before the fact; Flutter
            // has real ones, so scaleDown does the honest version of the same
            // job here. It only ever shrinks, so a display that already fits is
            // untouched and one line stays pixel-identical to what this drew
            // before multi-line existed.
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth.isFinite
                    ? constraints.maxWidth * 0.9
                    : double.infinity,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  lines.join('\n'),
                  maxLines: lines.length,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.visible,
                  softWrap: false,
                  // statValueStyle already knows which display faces render
                  // digits as blobs and swaps them out — which is exactly the
                  // case this draws most often.
                  style: (t == null
                          // No tokens: the wall's own uniform face. A gallery of
                          // memories should not change typeface under the thumb -
                          // the same rule the memory view is built on.
                          ? TextStyle(
                              color: ink ?? Colors.black,
                              fontSize: h * size / 100,
                              fontWeight: FontWeight.w900,
                            )
                          : t.statValueStyle(color: ink, size: h * size / 100))
                      // Autogenesis.Motif.Display.line_height/0 is the one place
                      // this number lives; the card and the poster lay their
                      // lines out at the same lead.
                      .copyWith(height: kMotifLineHeight),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The lines to draw, cased.
  ///
  /// `lines` is what the server wrapped. The fallback splits the raw string on
  /// its own newlines, which is what an OLD stored display (or a caller holding
  /// a spec that never went through `Display.resolve/2`) carries - it is a
  /// fallback, not a second wrap: it never re-breaks a long line.
  static List<String> _linesOf(Map d, String raw) {
    final declared = d['lines'];
    final source = declared is List && declared.isNotEmpty
        ? declared.map((e) => '$e').toList()
        : raw.split('\n');
    final upper = d['case'] != 'none';
    return source
        .map((line) => upper ? line.toUpperCase() : line)
        .where((line) => line.trim().isNotEmpty)
        .toList();
  }

  static double _num(Object? v, double fallback) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v) ?? fallback;
    return fallback;
  }
}

/// The event page's generated ground.
///
/// Sits directly above the flat `tokens.bg` fill and below every piece of
/// content, sized to the viewport rather than the scroll extent — it is a
/// ground the page moves over, not a texture that scrolls with it.
///
/// The server has already clamped this surface's opacity to the background cap,
/// so a motif that asked to be loud arrives quiet. Nothing here can make it
/// louder, which is deliberate: legibility is the platform's call, not the
/// model's.
/// MOTION-PLAN §11 — the event's PAGE GROUND: the light in the room.
///
/// The motif is the event's CLOTHING and is clamped to 0.10 on the background
/// because body text sits on it. This is the other half: the depth behind
/// everything, chosen SERVER-SIDE by `Autogenesis.Ground` so that the two
/// engines cannot disagree about which picture is the ground. Three shapes
/// arrive here and this widget only draws them:
///
///   * `art`   — an SVG composed from the event's own palette. It carries its
///     own legibility guarantee (every colour inside the neutral ramp's
///     lightness band), so it takes NO wash.
///   * `image` — somebody else's pixels, so the guarantee is the wash the
///     tokens already define, and a cover-derived ground is blurred as well:
///     it is the same picture as the band above it, and a sharp copy of the
///     hero behind the whole page is a double image, not depth.
///   * absent  — the page exactly as it was, `tokens.backdrop` and nothing
///     else. An event created before this shipped, a host who asked for a flat
///     page, and a ground that failed to compose all land here.
///
/// Decorative by construction, the same as the motif: no state, no text, no
/// taps, [IgnorePointer] and [ExcludeSemantics].
class PageGround extends StatelessWidget {
  const PageGround({
    super.key,
    required this.tokens,
    this.ground,
    this.child,
  });

  /// `build['ground']` — `{kind, svg | url, treatment, blur}`, or null.
  final Map? ground;
  final DesignTokens tokens;

  /// The page. Null at the call sites that draw the ground as its own
  /// full-bleed layer rather than wrapping anything.
  final Widget? child;

  /// Whether this page's artwork is allowed to move at all: the device's
  /// reduced-motion setting first, which outranks everything, then the event's
  /// own `theme.motion`. Read once, here, so the ground and the effect layer
  /// can never disagree about it.
  bool _moving(BuildContext context) =>
      !MediaQuery.of(context).disableAnimations && tokens.motion != 'off';

  @override
  Widget build(BuildContext context) {
    final g = ground;
    final kind = g == null ? null : g['kind'];

    if (kind != 'art' && kind != 'image') {
      final plain = child;
      return plain == null
          ? DecoratedBox(decoration: tokens.backdrop)
          : DecoratedBox(decoration: tokens.backdrop, child: plain);
    }

    final layers = <Widget>[
      // The flat page colour under everything, so a ground that fails to load
      // leaves the page it would have been rather than a hole.
      Positioned.fill(child: ColoredBox(color: tokens.bg)),
      Positioned.fill(
        child: IgnorePointer(
          child: ExcludeSemantics(child: _ground(g!, _moving(context))),
        ),
      ),
      if (child != null) child!,
    ];

    // PASSTHROUGH, not expand: this replaces a DecoratedBox, which sized itself
    // to its child, and passthrough hands the incoming constraints straight on
    // instead of inventing new ones.
    return Stack(fit: StackFit.passthrough, children: layers);
  }

  /// COVER-PLAN §2 – the host's Strength slider, 0 (a hint of the picture)
  /// to 1 (the full picture), or null when they never moved it.
  static double? strengthOf(Map g) {
    final s = g['strength'];
    return s is num ? s.toDouble().clamp(0.0, 1.0) : null;
  }

  /// How far a picture is washed toward the page colour. Without the slider,
  /// the treatment's own values, exactly as before. With it: from 0.9 (a
  /// hint) down to the platform's floor at the full end – 0.45 on a light
  /// page, 0.52 on a dark one – the most of the picture that still leaves
  /// every line of the page's text readable over it.
  static double washFor(Map g, {required bool dark}) {
    final s = strengthOf(g);
    if (s == null) {
      return g['treatment'] == 'tint' ? (dark ? 0.88 : 0.85) : (dark ? 0.62 : 0.55);
    }
    return dark ? 0.92 - 0.40 * s : 0.90 - 0.45 * s;
  }

  /// The blur's sigma: the Blur slider (0 sharp – 1 very soft, 40) when the
  /// host moved it, else the ground's own (a cover's copy 26, a photo sharp).
  static double blurFor(Map g) {
    final level = g['blur_level'];
    if (level is num) return 40 * level.toDouble().clamp(0.0, 1.0);
    return g['blur'] == true ? 26 : 0;
  }

  Widget _ground(Map g, bool moving) {
    if (g['kind'] == 'art') {
      final svg = g['svg'];
      if (svg is! String || svg.isEmpty) return const SizedBox.shrink();
      Widget art = SvgPicture.string(
        svg,
        fit: BoxFit.cover,
        alignment: Alignment.topCenter,
        // Same contract as the motif: a ground that fails to parse on this
        // device draws NOTHING and the page is the page it is without one.
        placeholderBuilder: (_) => const SizedBox.shrink(),
      );
      // A drawn background has no wash – its colours are composed inside the
      // readable band – so the Strength slider is how much of it shows.
      final s = strengthOf(g);
      if (s != null) art = Opacity(opacity: 0.15 + 0.85 * s, child: art);
      return moving ? _BreathingArt(child: art) : art;
    }

    final url = g['url'];
    if (url is! String || url.isEmpty) return const SizedBox.shrink();

    // The wash values are `DesignTokens.backdrop`'s own, restated here because
    // this draws the image itself rather than handing it to a BoxDecoration
    // (a decoration cannot blur). If those move, they move together.
    final wash = washFor(g, dark: tokens.isDark);

    Widget picture = Image.network(
      url,
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
    // The cover as the room wears the cover's tint (COVER-PLAN §5).
    final tint = coverTintFilter(g['tint']);
    if (tint != null) picture = ColorFiltered(colorFilter: tint, child: picture);

    final sigma = blurFor(g);
    if (sigma > 0) {
      picture = ImageFiltered(
        // clamp, not decal: a decal edge draws a transparent halo down the
        // sides of a full-bleed picture, which reads as a border nobody asked
        // for.
        imageFilter: ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.clamp,
        ),
        child: picture,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        picture,
        ColoredBox(color: tokens.bg.withOpacity(wash)),
      ],
    );
  }
}

/// COVER-PLAN §5 – how far the host zoomed in about the photo's point
/// (`artwork.cover_focus.zoom`, 1–3); 1 when they did not.
double coverZoom(Object? focus) {
  if (focus is! Map) return 1;
  final z = focus['zoom'];
  return z is num ? z.toDouble().clamp(1.0, 3.0) : 1;
}

Color? _hexColor(Object? v) {
  final s = '${v ?? ''}'.trim();
  if (!RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(s)) return null;
  return Color(0xFF000000 | int.parse(s.substring(1), radix: 16));
}

// [c] mixed toward black (to 0) or white (to 1) by [t], as "#rrggbb" – the
// server's `Palette.mix/3`, channel by channel.
String _mixHex(Color c, double to, double t) => '#${[c.r, c.g, c.b].map((v) => ((v + (to - v) * t).clamp(0.0, 1.0) * 255).round().toRadixString(16).padLeft(2, '0')).join()}';

/// COVER-PLAN §5 – TINT THE COVER WITH THE EVENT'S COLOURS, worked out from
/// the theme the page wears (the draft's, while the host edits): strength from
/// `theme.cover_tint`, the darks a deep shade of the event's colour and the
/// lights a pale shade of its second one. The server's
/// `Autogenesis.CoverTint.colours/1` answers the same for the surfaces it
/// sends to (the home card, the opening screens, the share card), so all
/// tint alike. Null when the tint is off.
Map<String, dynamic>? coverTintFor(Map? theme, {Color? fallbackAccent}) {
  final raw = theme?['cover_tint'];
  if (raw is! num || raw <= 0) return null;
  final accent = _hexColor(theme?['accent']) ?? fallbackAccent;
  if (accent == null) return null;
  final accent2 = _hexColor(theme?['accent2']) ?? accent;
  return {
    'strength': raw.toDouble().clamp(0.0, 1.0),
    'shadow': _mixHex(accent, 0, 0.75),
    'highlight': _mixHex(accent2, 1, 0.35),
  };
}

/// The tint as a colour filter – the same matrix as the server's
/// (`Autogenesis.CoverTint.matrix/1`): the picture's lightness mapped from
/// shadow to highlight, mixed with the picture by strength. Null: no tint.
ColorFilter? coverTintFilter(Object? tint) {
  if (tint is! Map) return null;
  final raw = tint['strength'];
  final t = raw is num ? raw.toDouble().clamp(0.0, 1.0) : 0.0;
  final s = _hexColor(tint['shadow']);
  final h = _hexColor(tint['highlight']);
  if (t <= 0 || s == null || h == null) return null;
  const l = [0.2126, 0.7152, 0.0722];
  List<double> row(double sc, double hc, int own) => [
        for (var i = 0; i < 3; i++) (i == own ? 1 - t : 0.0) + t * (hc - sc) * l[i],
        0,
        t * sc * 255,
      ];
  return ColorFilter.matrix([
    ...row(s.r, h.r, 0),
    ...row(s.g, h.g, 1),
    ...row(s.b, h.b, 2),
    0, 0, 0, 1, 0,
  ]);
}

/// THE HOST'S PHOTO AS EVERY SURFACE DRAWS IT (COVER-PLAN §5): tinted in the
/// event's colours, zoomed in about its point, and – on the event page only,
/// when the host turned it on – drifting slowly. [picture] is the photo
/// already covering its box at [alignment].
Widget dressCover(
  Widget picture, {
  Alignment alignment = Alignment.center,
  double zoom = 1,
  Object? tint,
  bool drift = false,
}) {
  var w = picture;
  final filter = coverTintFilter(tint);
  if (filter != null) w = ColorFiltered(colorFilter: filter, child: w);
  final zoomed = zoom > 1.001;
  if (zoomed) w = Transform.scale(scale: zoom, alignment: alignment, child: w);
  if (drift) w = CoverDrift(alignment: alignment, child: w);
  return zoomed || drift ? ClipRect(child: w) : w;
}

/// A MOVING COVER (COVER-PLAN §5): a slow drift in and out about the photo's
/// point, a few percent over half a minute – never a flourish. Off unless the
/// host turned it on; Still (`theme.motion`) and the device's reduce-motion
/// stop it, the latter checked here as well.
class CoverDrift extends StatefulWidget {
  const CoverDrift({super.key, required this.child, this.alignment = Alignment.center});

  final Widget child;
  final Alignment alignment;

  @override
  State<CoverDrift> createState() => _CoverDriftState();
}

class _CoverDriftState extends State<CoverDrift> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 16));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return widget.child;
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.scale(
        scale: 1 + 0.06 * Curves.easeInOut.transform(_c.value),
        alignment: widget.alignment,
        child: child,
      ),
    );
  }
}

/// THE PHOTO'S POINT AS AN ALIGNMENT (owner, Sep 27 2026). A crop to cover
/// aligned at (2x − 1, 2y − 1) keeps the point in view and as near the
/// middle as the picture's overflow lets it – the same answer on every
/// surface, so the banner, the opening screen and the home's cards all keep
/// the same part of the photo. Null for no point: the centre.
Alignment? coverAlignment(Object? focus) {
  if (focus is! Map) return null;
  final x = focus['x'];
  final y = focus['y'];
  if (x is! num || y is! num) return null;
  return Alignment(
    (x.toDouble().clamp(0.0, 1.0) * 2 - 1),
    (y.toDouble().clamp(0.0, 1.0) * 2 - 1),
  );
}

/// THE BANNER'S FIGURE, WHOLE (owner, Sep 27 2026).
///
/// The composed hero is the motif's small repeating tile AND its figure in one
/// fixed box, cover-cropped again into the banner: a desktop banner kept a thin
/// middle slice of the figure over rows of tile, and the tile – very often a
/// miniature of the figure – wore the same drawing at two sizes. The server now
/// also sends each figure on its own at its own proportions
/// (`Motif.hero_figures/2`); this draws the one whose shape is closer to the
/// banner's, FITTED so it is seen whole, centred, with room around it, and
/// nothing behind it but the band.
class MotifFigure extends StatelessWidget {
  const MotifFigure({super.key, required this.figures, required this.tokens, this.motif});

  /// `[{svg, aspect}]`, aspect = width / height.
  final List<Map> figures;
  final DesignTokens tokens;
  final Map? motif;

  /// Whether there is a figure to draw.
  static bool any(List<Map>? figures) =>
      figures != null && figures.any((f) => f['svg'] is String && (f['svg'] as String).isNotEmpty);

  /// The figure whose shape is closest to a box of [aspect] (width / height).
  static Map? pick(List<Map> figures, double aspect) {
    Map? best;
    var bestGap = double.infinity;
    for (final f in figures) {
      final svg = f['svg'];
      final a = f['aspect'];
      if (svg is! String || svg.isEmpty || a is! num || a <= 0) continue;
      final gap = (math.log(a.toDouble()) - math.log(aspect)).abs();
      if (gap < bestGap) {
        bestGap = gap;
        best = f;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, box) {
            if (!box.hasBoundedWidth || !box.hasBoundedHeight || box.maxHeight <= 0) {
              return const SizedBox.shrink();
            }
            final chosen = pick(figures, box.maxWidth / box.maxHeight);
            final painted = MotifPaint.paint(chosen?['svg'] as String?, tokens, motif: motif);
            if (painted == null) return const SizedBox.shrink();
            return Padding(
              // Room around it: a figure fitted edge to edge reads as cropped.
              padding: EdgeInsets.symmetric(
                horizontal: box.maxWidth * 0.05,
                vertical: box.maxHeight * 0.1,
              ),
              child: SvgPicture.string(
                painted,
                fit: BoxFit.contain,
                alignment: Alignment.center,
                placeholderBuilder: (_) => const SizedBox.shrink(),
              ),
            );
          },
        ),
      ),
    );
  }
}

class MotifBackground extends StatelessWidget {
  const MotifBackground({
    super.key,
    required this.svg,
    required this.tokens,
    this.motif,
  });

  /// The unpainted background SVG from `build['motif']['background']`.
  final String? svg;
  final DesignTokens tokens;

  /// The whole `build['motif']` map, for its declared palette.
  final Map? motif;

  @override
  Widget build(BuildContext context) {
    final painted = MotifPaint.paint(svg, tokens, motif: motif);
    if (painted == null) return const SizedBox.shrink();

    return IgnorePointer(
      child: ExcludeSemantics(
        child: SvgPicture.string(
          painted,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          // A motif that fails to parse on this device draws NOTHING and the
          // page is exactly the page it is without one. It must never be the
          // reason an event looks broken.
          placeholderBuilder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// MOTION-PLAN §11 — the art ground, breathing.
///
/// Not a declaration and not a per-motif choice: an art ground is composed by
/// the platform from the event's own palette, so how it moves is the
/// platform's answer too. It is a very slow sway with a little scale to it,
/// and both numbers are chosen against the geometry rather than by taste.
///
/// THE GEOMETRY. The canvas is 800x1600 drawn `cover`, so on a 390x844 window
/// it lands at 422x844 — 32 spare pixels across and NONE down. A translation
/// alone would therefore show the page colour along the bottom edge within one
/// frame. Scaling up first is what buys the room: at 1.05 the drawing is
/// 443x886, which is 53 spare across and 42 down, and the sway below stays
/// inside both. Scaling a ground can only ever add coverage, never reveal an
/// edge, which is why it is the safe half of the pair.
///
/// It never reverses visibly because there is nothing in a gradient to track —
/// the whole point of the ground being featureless is that it can move without
/// anybody being able to say which way.
class _BreathingArt extends StatefulWidget {
  const _BreathingArt({required this.child});

  final Widget child;

  @override
  State<_BreathingArt> createState() => _BreathingArtState();
}

class _BreathingArtState extends State<_BreathingArt>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  )..repeat(reverse: true);

  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Curves.easeInOutSine,
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The picture is built once and handed through as `child`: per frame this
    // is a matrix on a retained layer, never a re-raster of the drawing.
    return AnimatedBuilder(
      animation: _t,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final v = _t.value;
        return Transform(
          transform: Matrix4.identity()
            ..translate(-12.0 + 24.0 * v, 8.0 - 16.0 * v)
            ..scale(1.05),
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }
}

/// MOTION-PLAN §11 — THE EFFECT LAYER: the motif's own figure, falling.
///
/// Partiful's tumbling graduation cap, with the one difference that matters:
/// theirs is an authored render delivered as alpha video, and this is the
/// drawing the event already has. Every bank entry carries a `figure` layer,
/// enforced at compile time, and the server composes it on its own at full
/// weight as `build['motif']['effect']`. No new art, no new bytes, no new
/// dependency.
///
/// ## Below the content, and that is a decision
///
/// Theirs is drawn in FRONT and lands on top of the date field and the poll
/// link. This one is drawn under the page: an event page is a working surface —
/// an RSVP, a bring list, a chat — and obscuring it to decorate it is the wrong
/// trade. Cards are opaque (`tokens.surface` is the ramp, not a translucent
/// wash), so an object passing behind one is properly hidden rather than
/// showing through as a smudge, and the effect reads in the page's own margins.
///
/// ## Three ways it stops
///
/// The device's reduced-motion setting, which outranks everything; the event's
/// own `theme.motion`; and a motif that simply declares no motion, which is
/// most of them. Off is a still page, never a slower animation.
///
/// Decorative by construction like the rest of this file: no state, no text,
/// no taps.
class MotifEffect extends StatefulWidget {
  const MotifEffect({
    super.key,
    required this.svg,
    required this.motion,
    required this.tokens,
    this.motif,
  });

  /// `build['motif']['effect']` — the figure alone, role names unresolved.
  final String? svg;

  /// `build['motif']['motion']` — `{effect, ground, seconds, count}`.
  final Map? motion;

  final DesignTokens tokens;

  /// The whole `build['motif']` map, for its declared palette.
  final Map? motif;

  @override
  State<MotifEffect> createState() => _MotifEffectState();
}

class _MotifEffectState extends State<MotifEffect>
    with SingleTickerProviderStateMixin {
  // ONE ticker for every object on the page. Each one reads its own phase off
  // the same clock, so five falling petals cost one animation, not five.
  //
  // CREATED ON FIRST USE, AND ONLY THEN. Most motifs declare no motion, so
  // build() returns before it ever reads the clock. This used to be a
  // `late final` disposed unconditionally — which meant dispose() was the
  // FIRST read on a still page, constructing the controller during teardown.
  // A ticker looks up TickerMode on creation, and the element is already
  // deactivated by then: "Looking up a deactivated widget's ancestor is
  // unsafe", thrown mid-unmount. An aborted unmount is the likely source of
  // the "Duplicate GlobalKey" errors that were logged after it.
  AnimationController? _clockCtrl;
  AnimationController get _clock => _clockCtrl ??= AnimationController(
        vsync: this,
        duration: const Duration(seconds: 60),
      )..repeat();

  @override
  void dispose() {
    _clockCtrl?.dispose();
    super.dispose();
  }

  /// Small deterministic numbers from an index, so an object's lane, size and
  /// phase are stable across rebuilds — a petal that jumps sideways when the
  /// page rebuilds is worse than no petal.
  double _vary(int i, int salt, double lo, double hi) {
    final h = (i * 2654435761 + salt * 40503) % 1000;
    return lo + (hi - lo) * (h / 1000.0);
  }

  @override
  Widget build(BuildContext context) {
    // The device's own setting, and then the event's. Reduced motion is not a
    // preference to weigh against the design; it wins.
    if (MediaQuery.of(context).disableAnimations) return const SizedBox.shrink();
    if (widget.tokens.motion == 'off') return const SizedBox.shrink();

    // THE HOST'S EFFECT (MEDIA-AUDIT U5): the platform's own, or nothing.
    // Null and 'artwork' fall through to the drawing's figure, as before.
    final chosen = widget.tokens.effect;
    if (chosen == 'none') return const SizedBox.shrink();
    if (_platformKinds.contains(chosen)) return _platform(chosen!);

    final m = widget.motion;
    final kind = m == null ? null : m['effect'];
    if (kind != 'fall' && kind != 'float') return const SizedBox.shrink();

    final painted = MotifPaint.paint(widget.svg, widget.tokens, motif: widget.motif);
    if (painted == null) return const SizedBox.shrink();

    final seconds = (m!['seconds'] is num) ? (m['seconds'] as num).toDouble() : 18.0;
    final count = (m['count'] is num) ? (m['count'] as num).toInt().clamp(1, 6) : 4;

    return IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth.isFinite ? c.maxWidth : 390.0;
              final h = c.maxHeight.isFinite ? c.maxHeight : 844.0;

              return Stack(
                children: [
                  for (var i = 0; i < count; i++)
                    _sprite(i, count, kind as String, seconds, w, h, painted),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // ── the platform's own effects (MEDIA-AUDIT U5, Sep 28 2026) ─────────────
  //
  // Partiful treats an effect as its own layer; so does this now. Confetti,
  // snow, hearts or one emoji of the host's choosing, drawn from the event's
  // own colours, BELOW the page (cards are opaque, so a piece passing behind
  // one is hidden) and at the same readability cap the drawing's figure keeps
  // (`Motif.effect_weight/0`, 0.45): body text sits on the page ground, and a
  // piece passing under a line must not take it below AA. Small pieces, so
  // more of them than figures, and all on the one clock.
  static const _platformKinds = {'confetti', 'snow', 'hearts', 'emoji'};
  static const double _effectWeight = 0.45;

  Widget _platform(String effect) {
    final tok = widget.tokens;
    final emoji = tok.effectEmoji;
    if (effect == 'emoji' && (emoji == null || emoji.isEmpty)) return const SizedBox.shrink();

    final count = switch (effect) {
      'confetti' => 14,
      'snow' => 16,
      'hearts' => 9,
      _ => 8,
    };
    final seconds = switch (effect) {
      'snow' => 26.0,
      'hearts' => 22.0,
      _ => 18.0,
    };
    final colours = [tok.accent, tok.accent2 ?? tok.accent, Color.lerp(tok.accent, Colors.white, 0.45)!];

    Widget piece(int i, double size) {
      final Widget drawn = switch (effect) {
        'confetti' => Transform.rotate(
            angle: _vary(i, 5, 0, 3.1),
            child: Container(
              width: size,
              height: size * 0.42,
              decoration: BoxDecoration(
                color: colours[i % colours.length],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        'snow' => Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: Color.lerp(Colors.white, tok.accent, 0.18),
              shape: BoxShape.circle,
              border: Border.all(color: tok.accent.withOpacity(0.35)),
            ),
          ),
        'hearts' => Icon(Icons.favorite, size: size, color: colours[i % 2]),
        _ => Text(emoji!, style: TextStyle(fontSize: size, height: 1)),
      };
      return RepaintBoundary(
        child: Opacity(
          opacity: _effectWeight,
          child: SizedBox(width: size, height: size, child: Center(child: drawn)),
        ),
      );
    }

    final (lo, hi) = switch (effect) {
      'confetti' => (10.0, 20.0),
      'snow' => (8.0, 18.0),
      'hearts' => (16.0, 30.0),
      _ => (22.0, 40.0),
    };
    final motion = effect == 'hearts' ? 'float' : 'fall';

    return IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth.isFinite ? c.maxWidth : 390.0;
              final h = c.maxHeight.isFinite ? c.maxHeight : 844.0;
              return Stack(
                children: [
                  for (var i = 0; i < count; i++)
                    () {
                      final size = _vary(i, 11, lo, hi);
                      return _mover(i, count, motion, seconds, w, h, size, piece(i, size),
                          tumble: effect == 'confetti');
                    }(),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // One piece on the clock: its lane, phase and pace are its own, stable
  // across rebuilds. `fall` drifts down swaying (tumbling when [tumble]);
  // `float` rises and sways without turning over.
  Widget _mover(
    int i,
    int count,
    String kind,
    double seconds,
    double w,
    double h,
    double size,
    Widget child, {
    bool tumble = false,
  }) {
    final lane = w / count;
    final x = lane * i + _vary(i, 23, 0.08, 0.72) * lane;
    final phase = _vary(i, 37, 0.0, 1.0);
    final span = seconds * _vary(i, 53, 0.82, 1.35);
    final travel = h + size * 2;

    return AnimatedBuilder(
      animation: _clock,
      child: child,
      builder: (context, child) {
        final t = ((_clock.value * 60.0 / span) + phase) % 1.0;
        final double dy;
        final double sway;
        final double angle;
        if (kind == 'fall') {
          dy = -size + t * travel;
          sway = math.sin((t * 2 + phase) * math.pi * 2) * 14;
          angle = tumble ? t * math.pi * 2 * _vary(i, 71, 0.6, 1.6) : 0;
        } else {
          dy = h + size - t * travel;
          sway = math.sin((t + phase) * math.pi * 2) * 22;
          angle = math.sin((t + phase) * math.pi * 2) * 0.12;
        }
        return Transform(
          transform: Matrix4.identity()
            ..translate(x + sway, dy)
            ..rotateZ(angle),
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }

  Widget _sprite(
    int i,
    int count,
    String kind,
    double seconds,
    double w,
    double h,
    String painted,
  ) {
    // MEASURED, not chosen: drawn alone at 44-108 the objects read as specks
    // against a page. Partiful's tumbling cap is ~270 on a 414 device; this is
    // the same idea at a size that still leaves the page to the page.
    final size = _vary(i, 11, 62.0, 148.0);
    // Lanes rather than free positions: `count` objects spread across the width
    // with a jitter inside each lane. Random x puts three petals in one corner
    // often enough to look like a bug.
    final lane = w / count;
    final x = lane * i + _vary(i, 23, 0.08, 0.72) * lane;
    final phase = _vary(i, 37, 0.0, 1.0);
    final span = seconds * _vary(i, 53, 0.82, 1.35);
    final travel = h + size * 2;

    // The picture is built ONCE and handed to the builder as `child`, so the
    // per-frame work is a matrix on a retained layer and never a re-raster of
    // the drawing. That is the whole cost argument for doing this in vector.
    final art = RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: SvgPicture.string(
          painted,
          fit: BoxFit.contain,
          placeholderBuilder: (_) => const SizedBox.shrink(),
        ),
      ),
    );

    return AnimatedBuilder(
      animation: _clock,
      child: art,
      builder: (context, child) {
        // One clock, many periods: each object's progress is its own phase
        // advanced at its own rate, wrapped into 0..1.
        final t = ((_clock.value * 60.0 / span) + phase) % 1.0;

        final double dy;
        final double sway;
        final double angle;

        if (kind == 'fall') {
          dy = -size + t * travel;
          sway = math.sin((t * 2 + phase) * math.pi * 2) * 14;
          angle = t * math.pi * 2 * _vary(i, 71, 0.6, 1.6);
        } else {
          // FLOAT rises and does not tumble. A star turning end over end reads
          // as debris; a star drifting upward reads as light.
          dy = h + size - t * travel;
          sway = math.sin((t + phase) * math.pi * 2) * 22;
          angle = math.sin((t + phase) * math.pi * 2) * 0.12;
        }

        return Transform(
          transform: Matrix4.identity()
            ..translate(x + sway, dy)
            ..rotateZ(angle),
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }
}

/// Whether this cover URL is served by GIPHY, and so owes their mark.
///
/// The server's `Cover.attribution/1`, restated here because Dart cannot call
/// it. Their terms make the mark a CONDITION of the free tier, not a courtesy,
/// so every surface that shows one of their pictures carries it — the share
/// card composites its own (`ShareCard.Svg.attribution_markup/1`), and this is
/// the live page's.
///
/// Host, not substring: a photograph whose filename happens to say "giphy"
/// is not their content, and crediting them for it would be a false credit.
bool coverNeedsGiphyMark(String? url) {
  if (url == null || url.isEmpty) return false;
  final host = Uri.tryParse(url)?.host.toLowerCase();
  if (host == null || host.isEmpty) return false;
  return host == 'giphy.com' || host.endsWith('.giphy.com');
}

/// The mark itself: white on a translucent lozenge, because it sits over a
/// picture nobody chose the contrast of.
class GiphyMark extends StatelessWidget {
  const GiphyMark({super.key});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.42),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          'POWERED BY GIPHY',
          style: TextStyle(
            color: Colors.white,
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.7,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

/// MEDIA-AUDIT U6 (Sep 28 2026) – the photographer of a stock cover, named the
/// way GIPHY's mark sits on a GIF: small, white on a translucent lozenge, over
/// a picture nobody chose the contrast of. Pexels asks for the credit where
/// possible; the picker named them and the event did not.
class PhotoCredit extends StatelessWidget {
  const PhotoCredit({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Photo by $name on Pexels',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.42),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              'Photo: $name · Pexels',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: MimiType.micro,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The band of artwork above an event's title.
///
/// Same motif, same theme, louder: the server composes this surface with the
/// figure layer included and a higher opacity cap, which is why the hero and
/// the background can never clash with each other — they are one drawing at two
/// volumes.
class MotifHero extends StatelessWidget {
  const MotifHero({
    super.key,
    required this.svg,
    required this.tokens,
    this.motif,
    this.display,
    this.cover,
    this.band,
    this.height = 132,
    this.label,
    this.figures,
    this.coverAspect,
    this.coverFocus,
    this.coverCredit,
    this.coverZoom = 1,
    this.coverTint,
    this.coverDrift = false,
  });

  /// Where the photo's crop is aligned (see [MotifScope.coverFocus]).
  final Alignment? coverFocus;

  /// See [MotifScope.coverZoom], [MotifScope.coverTint], [MotifScope.coverDrift].
  final double coverZoom;
  final Map? coverTint;
  final bool coverDrift;

  /// See [MotifScope.coverCredit].
  final String? coverCredit;

  /// The photo's shape (see [MotifScope.coverAspect]); with one, a photo band
  /// is as tall as its width over this, not [height].
  final double? coverAspect;

  final String? svg;
  final DesignTokens tokens;
  final Map? motif;

  /// The figure on its own, whole ([MotifFigure]) – drawn instead of [svg]
  /// when there is one.
  final List<Map>? figures;

  /// UX-AUDIT-4 M6 — what a screen reader says for the host's cover picture:
  /// the event's title. Only a PICTURE is announced. The generated artwork and
  /// the band ground are decoration and stay out of the tree, as they were.
  final String? label;

  /// MOTION-PLAN §11 — the BAND half of the page ground, composed from the same
  /// palette by the same function and drawn UNDER everything else in here.
  ///
  /// The ground is pinned to the viewport and every line of the event's words
  /// passes over it, so it has to stay quiet. This box does not work that way:
  /// it scrolls off, and nothing is ever drawn on it but the event's own
  /// display word. That is why the band is allowed to be the deep one, and why
  /// its composition opens out to the page's surface colour across the middle
  /// where the word sits.
  final String? band;

  /// EVENT-IMAGE-PLAN §4 — the host's own picture. When there is one it IS the
  /// band: it outranks the generated artwork, which drops back to being the
  /// page's quiet ground behind everything. Two full-bleed images stacked is
  /// nobody's intent, and this is the one they picked by hand.
  final String? cover;

  /// The declared display block, drawn over the artwork by [MotifDisplay].
  final Map? display;

  /// EVENT-IMAGE-PLAN §3 — how tall this event's band is, sent by the server
  /// with the artwork rather than decided here. The server composes the hero at
  /// the matching PROPORTIONS, so a height chosen independently on this side
  /// would be silently cropped by BoxFit.cover and look like a bad generation.
  final double height;

  @override
  Widget build(BuildContext context) {
    final aspect = coverAspect;
    if (cover != null && aspect != null && aspect > 0) {
      return LayoutBuilder(
        builder: (context, box) {
          // A SQUARE PHOTO ON A WIDE SCREEN (MEDIA-AUDIT V3): a square the
          // size of a poster, centred, rather than one as tall as the page is
          // wide.
          if (aspect <= 1.01 && box.hasBoundedWidth && box.maxWidth >= 760) {
            final side = (box.maxWidth * 0.45).clamp(280.0, 480.0);
            return Center(
              child: SizedBox(width: side, height: side, child: _drawn(context, side)),
            );
          }
          return _drawn(
            context,
            box.hasBoundedWidth ? box.maxWidth / aspect : height,
          );
        },
      );
    }
    return _drawn(context, height);
  }

  Widget _drawn(BuildContext context, double height) {
    final photo = cover;
    final figure = photo == null && MotifFigure.any(figures);
    final painted = photo == null && !figure ? MotifPaint.paint(svg, tokens, motif: motif) : null;
    final bandSvg = (band != null && band!.isNotEmpty) ? band : null;
    if (painted == null && photo == null && bandSvg == null && !figure) {
      return const SizedBox.shrink();
    }

    // A tall band is a picture and should be seen; a short one is a texture
    // above a title and should hand over quickly. Same gradient, later start.
    final tall = height >= 190;

    // UX-AUDIT-4 M6: the host's cover picture is a picture of the event, so a
    // screen reader hears its title. Everything else in the band is drawing.
    final spoken = (photo != null && label != null && label!.trim().isNotEmpty)
        ? label!.trim()
        : null;
    final drawn = IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Under the artwork and under the picture: the band's own ground.
              // A photo covers it completely and that is correct - a host's
              // picture is the band, and two grounds behind one picture is one
              // more than anybody can see.
              if (bandSvg != null && photo == null)
                SvgPicture.string(
                  bandSvg,
                  // FILL, not cover, and it is the one place in this file that
                  // does. Every other surface here is a DRAWING, where cover is
                  // the only honest fit — stretching a flower is worse than
                  // cropping one. The band ground is a GRADIENT: it has no
                  // aspect to preserve, and cover punishes it at width. The box
                  // is 132pt tall whatever the window is, so a 390 device gets
                  // roughly the 3.33:1 the band is composed at while a 762
                  // desktop column gets 5.8:1 — and cover answers that by
                  // cropping away the top and bottom, which is exactly where
                  // the band keeps its depth. Filling keeps the composition:
                  // deep edges, open middle, at every width.
                  fit: BoxFit.fill,
                  placeholderBuilder: (_) => const SizedBox.shrink(),
                ),
              if (photo != null)
                dressCover(
                  Image.network(
                    photo,
                    fit: BoxFit.cover,
                    alignment: coverFocus ?? Alignment.center,
                    // A picture that will not load leaves the band empty rather
                    // than showing a broken-image glyph on somebody's event.
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                  alignment: coverFocus ?? Alignment.center,
                  zoom: coverZoom,
                  tint: coverTint,
                  drift: coverDrift,
                )
              else if (figure)
                MotifFigure(figures: figures!, tokens: tokens, motif: motif)
              else if (painted != null)
                SvgPicture.string(
                  painted,
                  fit: BoxFit.cover,
                  placeholderBuilder: (_) => const SizedBox.shrink(),
                ),
              // The platform owns the contrast guarantee, not the model. The
              // band fades into the page ground at its bottom edge so whatever
              // the artwork did up there, the first line of the event's own
              // words begins on a settled surface.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      tokens.bg.withOpacity(0.0),
                      tokens.bg.withOpacity(0.55),
                      tokens.bg,
                    ],
                    stops: tall
                        ? const [0.66, 0.9, 1.0]
                        : const [0.45, 0.8, 1.0],
                  ),
                ),
              ),
              // Over the fade, not under it: this is the event's own word and
              // the point of it is to be read. Nothing else is drawn in the
              // band, so it has the whole face to itself.
              MotifDisplay(display: display, tokens: tokens, motif: motif),
              // Top right, the one corner of the band nothing else uses: the
              // display sits centred and the fade owns the bottom edge.
              if (coverNeedsGiphyMark(photo))
                const Positioned(top: 8, right: 8, child: GiphyMark()),
              if (photo != null && coverCredit != null)
                Positioned(top: 8, left: 8, child: PhotoCredit(name: coverCredit!)),
            ],
          ),
        ),
      ),
    );
    if (spoken == null) return drawn;
    return Semantics(
      container: true,
      image: true,
      label: spoken,
      child: drawn,
    );
  }
}

/// An already-painted motif, drawn to fill its box.
///
/// The thumbnail in the theme sheet: the caller has resolved the colors, so
/// this is only the drawing. Separate from [MotifBackground] because a preview
/// has no opacity story and no page behind it — it is the artwork on its own,
/// which is exactly what a host is choosing between.
class MotifPreview extends StatelessWidget {
  const MotifPreview({super.key, required this.svg});

  final String svg;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SvgPicture.string(
        svg,
        fit: BoxFit.cover,
        placeholderBuilder: (_) => const SizedBox.shrink(),
      ),
    );
  }
}

/// Carries the event's motif down to the renderer.
///
/// The hero band is drawn by `AstRenderer._page` as the first child of the
/// page's own content column, so it SCROLLS with the page rather than sitting
/// above it as fixed chrome. The renderer has no business knowing about builds
/// or channels, so the motif reaches it the same way page width and edit state
/// already do: through a scope the host screen provides.
///
/// Absent scope, or absent hero, draws nothing.
class MotifScope extends InheritedWidget {
  const MotifScope({
    super.key,
    required this.hero,
    required this.motif,
    this.display,
    this.cover,
    this.band,
    this.heroHeight = 132,
    this.title,
    this.figures,
    this.coverAspect,
    this.coverFocus,
    this.coverCredit,
    this.coverZoom = 1,
    this.coverTint,
    this.coverDrift = false,
    required super.child,
  });

  /// COVER-PLAN §5 – how far the host zoomed the photo in about its point
  /// ([coverZoom] of `artwork.cover_focus`), its tint in the event's colours
  /// ([coverTintFor]) and whether it drifts (the host's Moving cover, and
  /// the page not set Still). Drawn by [dressCover].
  final double coverZoom;
  final Map? coverTint;
  final bool coverDrift;

  /// The photographer of a stock cover ([eventCoverCredit]), named small on
  /// the banner. Null: nothing owed.
  final String? coverCredit;

  /// Where every crop of the host's photo is aligned (`CoverFocus`, Sep 27
  /// 2026) – [coverAlignment] of `artwork.cover_focus`. Null: the centre.
  final Alignment? coverFocus;

  /// The host's photo's one shape, width / height (`Motif.cover_aspect/1`):
  /// every surface draws the photo at it (owner, Sep 27 2026). Null for an
  /// app payload from before it, which keeps the old fixed height.
  final double? coverAspect;

  /// UX-AUDIT-4 M6 — the event's title, which is what a screen reader says for
  /// the host's cover picture in the band.
  final String? title;

  /// `build['motif']['figures']` – the banner's figure on its own, whole
  /// ([MotifFigure]). Null or empty: the banner draws [hero] as before.
  final List<Map>? figures;

  /// The unpainted hero SVG from `build['motif']['hero']`.
  final String? hero;

  /// The whole `build['motif']` map, for its declared palette.
  final Map? motif;

  /// The declared display block from `build['motif']['display']`.
  final Map? display;

  /// The host's own picture from `build['artwork']['cover_image']`.
  final String? cover;

  /// MOTION-PLAN §11 — the band ground from `build['ground']['band']`, when the
  /// event's ground is art. Travels beside the hero because it is drawn into
  /// the same box, by the same widget, at the same moment.
  final String? band;

  /// The band's drawn height, from `build['motif']['hero_height']`.
  final double heroHeight;

  static MotifScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MotifScope>();

  @override
  bool updateShouldNotify(MotifScope old) =>
      old.hero != hero ||
      old.motif != motif ||
      old.display != display ||
      old.cover != cover ||
      old.band != band ||
      old.heroHeight != heroHeight ||
      old.title != title ||
      old.figures != figures ||
      old.coverAspect != coverAspect ||
      old.coverFocus != coverFocus ||
      old.coverCredit != coverCredit ||
      old.coverZoom != coverZoom ||
      old.coverTint.toString() != coverTint.toString() ||
      old.coverDrift != coverDrift;
}
