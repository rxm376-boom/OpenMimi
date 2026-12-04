import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// ============================================================================
/// DESIGN TOKENS
/// ============================================================================
///
/// The single source of visual truth. Every color, spacing value, radius,
/// shadow, and type size in the renderer is derived from a [DesignTokens]
/// instance — nothing in the AST emits raw CSS, hex (with ONE exception,
/// the theme accent), or pixel values.
///
/// PRINCIPLE ALIGNMENT
/// -------------------
/// The theme is a BUILD-LEVEL capability, not application state. It is chosen
/// by the generating LLM and mutable only by the build owner (via evolve). It
/// lives entirely OUTSIDE the $state / $local synced-state system — no Action,
/// derived_key, or binding can read or write it. This keeps the collaborative
/// state model clean: theme is to a build what a stylesheet is to a site.
///
/// The AST's `theme` block is a closed set of SEMANTIC choices:
///   - accent:     the one constrained open value (a hex brand color)
///   - mode:       light | dark | auto
///   - font:       a named font PAIRING (display + body), from a fixed set
///   - density:    compact | comfortable | spacious
///   - radius:     sharp | rounded | soft | pill
///   - surface:    paper | slate | warm | ink   (the neutral substrate)
///
/// From those six choices we derive the entire system below.
/// ============================================================================

enum ThemeModeChoice { light, dark, auto }

enum Density { compact, comfortable, spacious }

enum RadiusScale { sharp, rounded, soft, pill }

/// VISUAL PERSONALITY preset — bundles shadow depth + border weight into a
/// recognizable "feel", on top of accent/font/surface/radius. This is what
/// makes apps look intentionally designed rather than same-y.
///   clean     — balanced soft shadows, hairline borders (the tasteful default)
///   soft      — large diffuse shadows, faint borders (airy consumer)
///   brutalist — hard offset shadows, heavy black borders (bold, raw)
///   minimal   — no shadows, barely-there borders (flat, lots of whitespace)
///   premium   — deep dramatic shadows, subtle borders (luxury, dark)
///   terminal  — no shadows, crisp thin borders (data/dev, dense)
enum StyleChoice { clean, soft, brutalist, minimal, premium, terminal }

/// The neutral substrate the whole app sits on. This is what makes an app feel
/// like "paper" (editorial/news), "ink" (premium/dark), "slate" (product/SaaS),
/// or "warm" (lifestyle). It sets the background ramp and default text colors.
enum SurfaceFamily { paper, slate, warm, ink }

/// Named font PAIRINGS. The whole point of enterprise polish is a distinctive
/// display face paired with a readable body face — never one generic family.
/// These map to bundled font families; the renderer falls back gracefully if
/// a family isn't bundled.
enum FontPairing {
  /// Editorial / news: high-contrast serif display + clean grotesque body.
  editorial,

  /// Modern product / SaaS: geometric display + neutral body.
  geometric,

  /// Premium / luxury: refined serif throughout.
  refined,

  /// Technical / data: mono-influenced display + grotesque body.
  technical,

  /// Friendly / consumer: rounded humanist throughout.
  humanist,

  /// Bold / impactful: condensed heavy display + neutral body (sports, events, bold brands).
  bold,

  /// Elegant / premium: high-contrast modern serif display + clean body (luxury, fashion).
  elegant,

  /// Playful / fun: rounded display + rounded body (kids, social, casual).
  playful,

  /// Classic / institutional: transitional serif display + humanist sans (finance, legal, gov).
  classic,

  /// Mono / terminal: monospace display + neutral body (dev tools, data, technical).
  mono,
}

/// THE STATUS COLOURS – meanings, so the same on every event page, in the
/// host tools inside it and on every platform screen (DESIGN-SYSTEM.md,
/// "Colour names"). The page drew its own set (#059669 / #D97706 / #DC2626)
/// beside the house's, so one event screen carried two reds. The house's
/// values won: they were chosen for dark mode too (its red is 2.7:1 on a dark
/// card). `HousePalette` and the `kMimi…` status constants read these.
abstract final class StatusColours {
  static const Color good = Color(0xFF2F8A4C);
  static const Color goodDark = Color(0xFF7BCB94);
  static const Color headsUp = Color(0xFFB8651B);
  static const Color headsUpDark = Color(0xFFF2B066);
  static const Color danger = Color(0xFFB3261E);
  static const Color dangerDark = Color(0xFFF28B82);
}

class DesignTokens {
  final Color accent;

  /// Optional SECONDARY brand color. Drives the two-tone hero gradient and is
  /// available for secondary accents / data-viz series. Derived from accent if
  /// not set, so single-accent apps still get depth.
  final Color? accent2;

  final ThemeModeChoice mode;
  final FontPairing font;
  final Density density;
  final RadiusScale radius;
  final SurfaceFamily surfaceFamily;
  final StyleChoice style;
  final Brightness brightness;

  /// Optional override for body/heading text color. When null, text uses the
  /// brightness-based defaults. On-accent (band) text stays contrast-based for
  /// readability regardless of this.
  final Color? textColor;

  /// A literal Google Fonts family name ("Pacifico", "Dancing Script", …) when
  /// theme.font isn't one of the curated pairing tokens. Applied to BOTH display
  /// and body, so an app can use ANY font, not just the 10 pairings.
  final String? customFont;

  /// THE PAGE'S TWO FONTS (LLM-CALLS-PLAN E, owner Sep 26 2026):
  /// `theme.heading_font` sets the display face (headings, titles, eyebrows)
  /// and `theme.body_font` the body face, each overriding its half of `font`
  /// – so a page can take a themed heading face and keep a readable body,
  /// which one `customFont` for both could not say. A Google family, or a
  /// pairing token (that pairing's display or body face). Null inherits.
  final String? headingFont;
  final String? bodyFont;

  /// A BLOCK'S OWN FONT, scoped over its subtree (`withNodeFont`): the
  /// block's headline face – its title, its big numbers – and, on a
  /// container, the headings inside it. Outranks the page's heading font.
  final String? nodeFont;

  /// Optional page BACKDROP IMAGE (theme.background_image) — the whole app
  /// body renders over it, washed toward `bg` per [backgroundTreatment] so
  /// cards and text keep their contrast guarantees. A build-level capability
  /// like the rest of the theme: owner/LLM set, never state-addressable.
  final String? backgroundImage;

  /// How hard the backdrop image is washed toward the surface color:
  /// 'tint' (subtle, texture-like), 'vivid' (the image clearly reads) or
  /// 'none' (a flat page — MOTION-PLAN §11, which turns the backdrop image off
  /// as well).
  ///
  /// ABSENCE IS 'vivid', because `Autogenesis.Ground.for_build/1` is the one
  /// answer to what the page ground is and reads an absent treatment that way
  /// (`treatment || "vivid"`), and `SavedLooks.complete/1` bakes that same
  /// "vivid" into every look it writes. This used to default to 'tint', so an
  /// event with a backdrop photo and no declared treatment drew one way on the
  /// authed page (PageGround, from the server's ground) and another on the
  /// guest page and the preview (here) — and merely saving and re-applying a
  /// look, which changes no pixel of the host's intent, moved it.
  final String backgroundTreatment;

  /// MOTION-PLAN §11 — 'on' (the default) or 'off': whether this event's
  /// artwork moves at all.
  ///
  /// WHAT the movement is belongs to the drawing and arrives on the motif;
  /// this is the event's own switch, and it is a theme token so that the host
  /// reaches it through the same style sheet as every other look decision. It
  /// is not the only thing that can stop an animation - the device's
  /// reduced-motion setting outranks it, and always wins.
  final String motion;

  /// THE EFFECT (owner, Sep 28 2026 – MEDIA-AUDIT U5): what moves across the
  /// page, as its own choice. Null follows the drawing (its figure drifts on
  /// Bold, or when it declares motion – as before); 'artwork' says so
  /// outright; 'confetti' | 'snow' | 'hearts' | 'emoji' are the platform's
  /// own, and work on a photo event too; 'none' is nothing moving. [motion]
  /// 'off' and the device's reduced-motion setting still stop all of it.
  final String? effect;

  /// The emoji an 'emoji' [effect] rains – one, the host's pick.
  final String? effectEmoji;

  static const effects = ['artwork', 'confetti', 'snow', 'hearts', 'emoji', 'none'];

  const DesignTokens({
    required this.accent,
    this.accent2,
    required this.mode,
    required this.font,
    required this.density,
    required this.radius,
    required this.surfaceFamily,
    this.style = StyleChoice.clean,
    required this.brightness,
    this.textColor,
    this.customFont,
    this.headingFont,
    this.bodyFont,
    this.nodeFont,
    this.backgroundImage,
    this.backgroundTreatment = 'vivid',
    this.motion = 'on',
    this.effect,
    this.effectEmoji,
  });

  bool get isDark => brightness == Brightness.dark;

  /// A copy re-branded to a different accent — powers the NODE-SCOPED restyle
  /// (Edit Mode "set_style" with an accent hex): the subtree under a
  /// TokenScope built from this re-derives every accent-dependent color.
  /// accent2 resets unless provided so the secondary re-derives from the new
  /// hue instead of clashing with the old brand.
  DesignTokens withBrand(Color newAccent, {Color? newAccent2}) => DesignTokens(
        accent: newAccent,
        accent2: newAccent2,
        mode: mode,
        font: font,
        density: density,
        radius: radius,
        surfaceFamily: surfaceFamily,
        style: style,
        brightness: brightness,
        textColor: textColor,
        customFont: customFont,
        headingFont: headingFont,
        bodyFont: bodyFont,
        nodeFont: nodeFont,
        backgroundImage: backgroundImage,
        backgroundTreatment: backgroundTreatment,
        motion: motion,
        effect: effect,
        effectEmoji: effectEmoji,
      );

  /// A copy drawn as if the page were [b] – the opening banner's words on a
  /// photograph ("On the picture") take the dark page's light ink over the
  /// shade the platform lays, whatever the page itself is.
  DesignTokens withBrightness(Brightness b) => DesignTokens(
        accent: accent,
        accent2: accent2,
        mode: mode,
        font: font,
        density: density,
        radius: radius,
        surfaceFamily: surfaceFamily,
        style: style,
        brightness: b,
        textColor: b == brightness ? textColor : null,
        customFont: customFont,
        headingFont: headingFont,
        bodyFont: bodyFont,
        nodeFont: nodeFont,
        backgroundImage: backgroundImage,
        backgroundTreatment: backgroundTreatment,
        motion: motion,
        effect: effect,
        effectEmoji: effectEmoji,
      );

  /// A copy whose headline face is `family` – a block's own `font`
  /// (LLM-CALLS-PLAN E): the subtree under a TokenScope built from this draws
  /// its titles and big numbers in it; its small print keeps the body face.
  DesignTokens withNodeFont(String family) => DesignTokens(
        accent: accent,
        accent2: accent2,
        mode: mode,
        font: font,
        density: density,
        radius: radius,
        surfaceFamily: surfaceFamily,
        style: style,
        brightness: brightness,
        textColor: textColor,
        customFont: customFont,
        headingFont: headingFont,
        bodyFont: bodyFont,
        nodeFont: family,
        backgroundImage: backgroundImage,
        backgroundTreatment: backgroundTreatment,
        motion: motion,
        effect: effect,
        effectEmoji: effectEmoji,
      );

  /// Build tokens from an AST `theme` block (already string-keyed) plus the
  /// resolved brightness (auto mode is resolved upstream against the platform).
  factory DesignTokens.fromThemeBlock(
    Map<String, dynamic>? theme,
    Brightness brightness,
  ) {
    final t = theme ?? const {};

    return DesignTokens(
      accent: _parseAccent(t['accent']),
      accent2: _parseColorOrNull(t['accent2']),
      mode: _parseMode(t['mode']),
      font: _parseFont(t['font']),
      density: _parseDensity(t['density']),
      radius: _parseRadius(t['radius']),
      surfaceFamily: _parseSurface(t['surface']),
      style: _parseStyle(t['style']),
      brightness: brightness,
      textColor: _parseColorOrNull(t['text_color']),
      customFont: _parseCustomFont(t['font']),
      headingFont: _parsePageFont(t['heading_font']),
      bodyFont: _parsePageFont(t['body_font']),
      backgroundImage: _parseBackgroundImage(t['background_image']),
      backgroundTreatment:
          const {'tint', 'vivid', 'none'}.contains(t['background_treatment'])
              ? t['background_treatment'] as String
              : 'vivid',
      motion: t['motion'] == 'off' ? 'off' : 'on',
      effect: effects.contains(t['effect']) ? t['effect'] as String : null,
      effectEmoji: t['effect_emoji'] is String && (t['effect_emoji'] as String).trim().isNotEmpty
          ? (t['effect_emoji'] as String).trim().characters.take(1).toString()
          : null,
    );
  }

  // Curated pairing tokens are handled by _parseFont. Anything else that's a
  // non-empty string is treated as a literal Google Fonts family name the app
  // wants applied to both display and body (e.g. "Pacifico" for a cursive look).
  static const Set<String> _pairingTokens = {
    'geometric', 'editorial', 'refined', 'technical', 'humanist',
    'bold', 'elegant', 'playful', 'classic', 'mono'
  };

  static String? _parseBackgroundImage(dynamic v) {
    if (v is! String) return null;
    final s = v.trim();
    if (!s.startsWith('http')) return null; // no data:/asset smuggling
    return s;
  }

  // A page font: any non-empty name ("" is a cleared one, which a look or the
  // FONT row writes). Pairing tokens pass and are resolved where drawn.
  static String? _parsePageFont(dynamic v) {
    if (v is! String) return null;
    final s = v.trim();
    return s.isEmpty ? null : s;
  }

  static String? _parseCustomFont(dynamic v) {
    if (v is! String) return null;
    final s = v.trim();
    if (s.isEmpty || _pairingTokens.contains(s.toLowerCase())) return null;
    return s;
  }

  // Parse an optional hex color ("#rrggbb" / "#aarrggbb"); null if absent/bad.
  static Color? _parseColorOrNull(dynamic v) {
    if (v is! String) return null;
    var hex = v.trim().replaceFirst('#', '');
    if (hex.length == 6) hex = 'ff$hex';
    if (hex.length != 8) return null;
    final n = int.tryParse(hex, radix: 16);
    return n == null ? null : Color(n);
  }

  /// A sensible neutral default when a build has no theme block at all.
  factory DesignTokens.fallback(Brightness brightness) => DesignTokens(
        accent: const Color(0xFF2563EB),
        mode: ThemeModeChoice.auto,
        font: FontPairing.geometric,
        density: Density.comfortable,
        radius: RadiusScale.soft,
        surfaceFamily: SurfaceFamily.slate,
        brightness: brightness,
      );

  // ==========================================================================
  // COLOR SYSTEM
  // ==========================================================================
  //
  // We build a small, deliberate palette rather than Material's full scheme:
  //   - a neutral background ramp (bg → surface → surfaceAlt → surfaceInset)
  //   - text ramp (textStrong → text → textMuted → textFaint)
  //   - a hairline/border ramp
  //   - the accent and its soft/strong/contrast variants
  //   - the 4 status tones (success/warning/danger/info), each soft+strong
  //
  // Everything is derived from accent + surfaceFamily + brightness so the
  // whole app reads as one coherent brand, not a Material default.

  /// Page background — the deepest layer.
  Color get bg => _surfaceRamp[0];

  /// Default card / panel surface.
  Color get surface => _surfaceRamp[1];

  /// Alternating band / subtle raised surface.
  Color get surfaceAlt => _surfaceRamp[2];

  /// Inset surface (wells, input fills, code blocks).
  Color get surfaceInset => _surfaceRamp[3];

  /// A full-bleed band using the accent at low intensity.
  Color get accentBand => isDark
      ? Color.alphaBlend(accent.withOpacity(0.16), bg)
      : Color.alphaBlend(accent.withOpacity(0.08), bg);

  List<Color> get _surfaceRamp {
    // Base hue tint pulled from the surface family; accent bleeds in subtly
    // so even neutral surfaces feel like they belong to the brand.
    var base = _surfaceBase();
    if (isDark) {
      // Dark surfaces DESATURATE: a warm/paper family's daylight saturation
      // (0.18–0.30) at 7–15% lightness reads as brown mud, not "warm dark".
      // Clamping keeps a hint of the family's temperature while the ramp
      // stays a rich near-neutral dark.
      base = base.withSaturation(math.min(base.saturation, 0.14));
      return [
        base.withLightness(0.07).toColor(),
        base.withLightness(0.11).toColor(),
        base.withLightness(0.15).toColor(),
        base.withLightness(0.19).toColor(),
      ];
    }
    // Light mode: the page bg sits VISIBLY below the white card surface —
    // the old near-white bg (0.985) made cards blend into the page and the
    // whole app read flat. A deeper bg + stepped alt/inset restores the
    // surface hierarchy that shadows alone can't carry in light mode.
    return [
      base.withLightness(0.964).toColor(),
      base.withLightness(1.0).toColor() == const Color(0xFFFFFFFF)
          ? Colors.white
          : base.withLightness(0.998).toColor(),
      base.withLightness(0.942).toColor(),
      base.withLightness(0.912).toColor(),
    ];
  }

  HSLColor _surfaceBase() {
    switch (surfaceFamily) {
      case SurfaceFamily.paper:
        // Warm off-white / true paper. Very low saturation, slight warm hue.
        return const HSLColor.fromAHSL(1, 40, 0.18, 0.5);
      case SurfaceFamily.warm:
        // Warmer, sand-leaning.
        return const HSLColor.fromAHSL(1, 28, 0.30, 0.5);
      case SurfaceFamily.ink:
        // Cool near-neutral, designed to live in dark mode.
        return const HSLColor.fromAHSL(1, 230, 0.14, 0.5);
      case SurfaceFamily.slate:
        // Cool grey-blue, the SaaS default.
        return HSLColor.fromAHSL(1, HSLColor.fromColor(accent).hue, 0.10, 0.5);
    }
  }

  // ---- Contrast guarantee -------------------------------------------------
  //
  // A hard, renderer-level guarantee that text is never illegible against the
  // surface it sits on — no matter what `accent`, `text_color`, `surface`, or
  // `mode` the theme (or a per-user override) chose. This is the structural
  // answer to "dark text on a dark background" / "light on light": it can't be
  // expressed, because every text color is clamped here before it's used.
  //
  // Reference surface is [surfaceInset] — the extreme end of the neutral ramp
  // (the LIGHTEST surface in dark mode, the DARKEST in light mode). Meeting the
  // ratio against that worst case guarantees legibility on every neutral
  // surface in the app (bg, surface, surfaceAlt all have more contrast).

  /// WCAG contrast ratio between two opaque colors (1.0 = identical, 21 = max).
  static double _contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = math.max(la, lb);
    final lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Flatten any translucent color onto the reference surface so contrast math
  /// is done on what the eye actually sees, not on a color with alpha.
  Color _flatten(Color c) => Color.alphaBlend(c, surfaceInset);

  /// Return [fg] unchanged if it already meets [min] contrast against the
  /// reference surface; otherwise nudge its lightness toward the legible end
  /// (preserving hue/saturation so the brand tint survives) until it does. If
  /// the hue can't reach the target by lightness alone, fall back to a
  /// guaranteed-legible near-black/near-white.
  Color _legible(Color fg, double min) {
    final bg = surfaceInset;
    final flat = _flatten(fg);
    if (_contrastRatio(flat, bg) >= min) return fg;

    final bgIsDark = bg.computeLuminance() < 0.5;
    var hsl = HSLColor.fromColor(flat);
    for (var i = 0; i < 25; i++) {
      final next = (bgIsDark ? hsl.lightness + 0.04 : hsl.lightness - 0.04)
          .clamp(0.0, 1.0);
      hsl = hsl.withLightness(next);
      final candidate = hsl.toColor();
      if (_contrastRatio(candidate, bg) >= min) return candidate;
      if (next == 0.0 || next == 1.0) break;
    }
    return bgIsDark ? const Color(0xFFF8FAFC) : const Color(0xFF0B1220);
  }

  Color get textStrong => _legible(
      textColor ?? (isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0B1220)),
      4.5);
  Color get text => _legible(
      textColor ?? (isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1F2937)),
      4.5);
  Color get textMuted => _legible(
      textColor != null
          ? textColor!.withOpacity(0.62)
          : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF6B7280)),
      3.0);
  Color get textFaint => _legible(
      textColor != null
          ? textColor!.withOpacity(0.45)
          : (isDark ? const Color(0xFF64748B) : const Color(0xFF9CA3AF)),
      2.3);

  /// Text color that sits legibly on the accent color.
  ///
  /// PICKED BY MEASURED CONTRAST, never by a lightness threshold. This was
  /// `luminance > 0.55 ? ink : white`, which is far above the break-even
  /// (~0.196 against this ink), so every mid-luminance accent got white text.
  /// It made 9 of the 23 vibe presets worse and four of them illegible:
  /// luxe-noir's gold took white at 2.1:1 where black is 8.7:1, and
  /// midnight-terminal's cyan took white at 1.8:1 where black is 10.1:1 —
  /// below even the 3:1 large-text floor, on live templates.
  ///
  /// The server has always done it this way (Motif.Palette.ink_on/1): compare
  /// both inks against the actual background and take the winner. There is no
  /// threshold to get wrong.
  Color get onAccent => inkOn(accent);

  static const Color _inkOnLight = Color(0xFF0B1220);

  /// Whichever of the platform's two ink tones reads better on [background].
  static Color inkOn(Color background) {
    final dark = _contrastRatio(_inkOnLight, background);
    final light = _contrastRatio(Colors.white, background);
    return dark >= light ? _inkOnLight : Colors.white;
  }

  /// THE ACCENT AS INK – the colour for words, numbers and icons drawn "in
  /// the accent" on the page's neutral surfaces: the accent itself while it
  /// reads (3:1 on [surfaceInset], the worst neutral surface), else the accent
  /// lifted or deepened until it does ([inkOrText]). An accent is picked for
  /// fills, and a pale one (a yellow, a mint) – or a deep one on a dark page –
  /// is not a text colour as it stands: a Link, a countdown or a tab drawn in
  /// it raw disappeared while the host tools beside it, which always checked,
  /// read fine. Fills keep [accent].
  Color get accentInk => inkOrText(accent);

  /// Whether the accent reads as it stands (false: [accentInk] had to move
  /// it, so a link also says it is one some other way – an underline).
  bool get accentReads => _contrastRatio(_flatten(accent), surfaceInset) >= 3.0;

  /// [ink] while it reads at 3:1 on [surfaceInset]; else the same colour moved
  /// by lightness alone until it does – lighter on a dark page, deeper on a
  /// light one, so the event keeps its colour (journey 10: a wine accent on a
  /// dark page used to turn every accent word plain white); [textStrong] only
  /// when no lightness gets there. The one rule behind [accentInk] and the host
  /// tools' ink (`eventPanelInk`).
  Color inkOrText(Color ink) {
    final flat = _flatten(ink);
    if (_contrastRatio(flat, surfaceInset) >= 3.0) return ink;
    return _reach(flat, surfaceInset, 3.0) ?? textStrong;
  }

  /// [c] moved by lightness alone – hue and saturation kept – until it reads
  /// at [min] on [against]: lighter against a dark colour, deeper against a
  /// light one. Null when no lightness gets there.
  static Color? _reach(Color c, Color against, double min) {
    if (_contrastRatio(c, against) >= min) return c;
    final lighter = against.computeLuminance() < 0.5;
    var hsl = HSLColor.fromColor(c);
    for (var i = 0; i < 25; i++) {
      final next = (lighter ? hsl.lightness + 0.04 : hsl.lightness - 0.04).clamp(0.0, 1.0);
      hsl = hsl.withLightness(next);
      final candidate = hsl.toColor();
      if (_contrastRatio(candidate, against) >= min) return candidate;
      if (next == 0.0 || next == 1.0) break;
    }
    return null;
  }

  /// THE ACCENTS IN THE ARTWORK, as they stand on the page's ground ([bg]).
  /// A drawing is shapes, not words, so its floor is 2:1 – enough to be seen
  /// – and a words-on-the-artwork glyph (a big "30") takes the text floor,
  /// 3:1 ([artInk]). Journey 10: a wine accent on a dark page drew the "30"
  /// and its sparkles all but invisible.
  Color get artAccent => _reach(accent, bg, 2.0) ?? accent;
  Color get artAccent2 => _reach(accentSecondary, bg, 2.0) ?? accentSecondary;

  /// [c] for words drawn on the artwork: 3:1 on the page's ground.
  Color artInk(Color c) => _reach(c, bg, 3.0) ?? textStrong;

  /// Muted / faint variants of [onAccent] for secondary text on a colored band.
  Color get onAccentMuted => onAccent.withOpacity(0.78);
  Color get onAccentFaint => onAccent.withOpacity(0.60);

  /// Contrast-aware content colors. When [on] is true the subtree sits on a
  /// saturated/dark "accent" band, so text must use the on-accent ramp; a null
  /// `tone` returns null on a normal surface (callers fall back to their default
  /// ramp). This is what lets the SAME component read legibly on white and on
  /// an accent band without the template having to hand-tune colors.
  Color? contentColor(String? tone, bool on) {
    if (tone != null && tone != 'neutral') {
      if (tone == 'muted') return on ? onAccentMuted : textMuted;
      return toneText(tone);
    }
    return on ? onAccent : null;
  }

  Color mutedContent(bool on) => on ? onAccentMuted : textMuted;
  Color faintContent(bool on) => on ? onAccentFaint : textFaint;

  Color get hairline {
    switch (style) {
      case StyleChoice.brutalist:
        return isDark ? const Color(0x66FFFFFF) : const Color(0x55000000);
      case StyleChoice.minimal:
        return isDark ? const Color(0x14FFFFFF) : const Color(0x10000000);
      default:
        // Slightly warmer/darker than pure alpha-black so card edges are
        // actually visible on the tinted bg instead of dissolving into it.
        return isDark ? const Color(0x24FFFFFF) : const Color(0x1C000000);
    }
  }

  Color get border {
    switch (style) {
      case StyleChoice.brutalist:
        return isDark ? const Color(0xCCFFFFFF) : const Color(0xCC000000);
      case StyleChoice.minimal:
      case StyleChoice.soft:
        return isDark ? const Color(0x24FFFFFF) : const Color(0x17000000);
      case StyleChoice.terminal:
        return isDark ? const Color(0x55FFFFFF) : const Color(0x33000000);
      default:
        return isDark ? const Color(0x3DFFFFFF) : const Color(0x26000000);
    }
  }

  Color get borderStrong {
    switch (style) {
      case StyleChoice.brutalist:
        return isDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
      default:
        return isDark ? const Color(0x4DFFFFFF) : const Color(0x33000000);
    }
  }

  Color get accentSoft => isDark
      ? Color.alphaBlend(accent.withOpacity(0.22), surface)
      : Color.alphaBlend(accent.withOpacity(0.12), surface);

  Color get accentStrong {
    final hsl = HSLColor.fromColor(accent);
    return hsl
        .withLightness((hsl.lightness - 0.08).clamp(0.0, 1.0))
        .toColor();
  }

  // A slightly lighter accent for the far end of the hero gradient.
  Color get accentLift {
    final hsl = HSLColor.fromColor(accent);
    return hsl
        .withLightness((hsl.lightness + 0.10).clamp(0.0, 1.0))
        .withSaturation((hsl.saturation + 0.05).clamp(0.0, 1.0))
        .toColor();
  }

  /// The secondary accent: the explicit accent2 if set, else a hue-rotated
  /// sibling of the primary so every app gets a TWO-COLOR identity, not a
  /// monochrome one. Use for secondary actions and data-viz series.
  Color get accentSecondary {
    if (accent2 != null) return accent2!;
    final hsl = HSLColor.fromColor(accent);
    return hsl.withHue((hsl.hue + 35) % 360).toColor();
  }

  /// A cohesive DATA-VIZ palette derived from the brand (accent + secondary),
  /// so multi-series charts and pie slices read as one identity instead of a
  /// generic rainbow. Cycles when there are more series than colors.
  List<Color> get chartPalette {
    final a = HSLColor.fromColor(accent);
    final b = HSLColor.fromColor(accentSecondary);
    return [
      accent,
      accentSecondary,
      a.withHue((a.hue + 180) % 360).toColor(),
      b.withHue((b.hue + 195) % 360).toColor(),
      a.withLightness((a.lightness + 0.16).clamp(0.0, 1.0)).toColor(),
      b.withLightness((b.lightness - 0.12).clamp(0.0, 1.0)).toColor(),
    ];
  }

  Color chartColor(int i) {
    final p = chartPalette;
    return p[i % p.length];
  }

  // Diagonal TWO-TONE gradient for accent hero bands: primary → secondary. This
  // is most of what makes one app's hero look different from the next.
  LinearGradient get accentGradient {
    final endHsl = HSLColor.fromColor(accentSecondary);
    var end = endHsl
        .withLightness((endHsl.lightness - 0.04).clamp(0.0, 1.0))
        .toColor();
    // CONTRAST GUARD: on-band text color is chosen from the PRIMARY accent
    // (see onAccent). If that choice is dark text, the gradient's far end
    // must stay light enough to carry it — otherwise black text drifts over
    // a deep secondary and goes illegible. (White text needs no guard: the
    // end only ever darkens.)
    if (onAccent != Colors.white) {
      var h = HSLColor.fromColor(end);
      while (_contrastRatio(h.toColor(), onAccent) < 3.0 && h.lightness < 1.0) {
        h = h.withLightness((h.lightness + 0.04).clamp(0.0, 1.0));
      }
      end = h.toColor();
    }
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [accentLift, accent, end],
      stops: const [0.0, 0.5, 1.0],
    );
  }

  /// The two-tone fill for DISPLAY WORDS on the page's own surfaces: the
  /// colours of [accentGradient], each moved until it reads as text
  /// ([inkOrText]). [accentGradient] is a fill for bands; a hero title glyph-
  /// filled with it raw was a wine word on a dark page (journey 10).
  LinearGradient get inkGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [inkOrText(accentLift), accentInk, inkOrText(accentSecondary)],
        stops: const [0.0, 0.5, 1.0],
      );

  // APP BACKDROP — a gentle, brand-tinted wash painted behind the WHOLE app so
  // pages read as "designed" instead of a flat fill. Dark themes get a top-center
  // radial vignette with a faint accent tint (the premium, lit look); light
  // themes get a soft top→bottom wash. minimal/terminal opt out (they're flat by
  // intent). Subtle on purpose — it should register as depth, not decoration.
  /// The solid color at the TOP of [backdrop]. A top chrome bar (e.g. a profile
  /// app bar) should paint THIS so it blends seamlessly into the body's
  /// brand-tinted wash instead of showing a flat `bg` seam where the bar meets
  /// the page. minimal/terminal are flat by intent, so it is just `bg`.
  Color get backdropTop {
    if (style == StyleChoice.minimal || style == StyleChoice.terminal) {
      return bg;
    }
    // Dark tint kept subtle: 0.14 of a warm accent washed the whole page
    // brown and cost the cards their separation from the backdrop.
    return Color.alphaBlend(accent.withOpacity(isDark ? 0.08 : 0.06), bg);
  }

  BoxDecoration get backdrop {
    // Backdrop IMAGE (theme.background_image): the image covers the body,
    // washed toward `bg` hard enough that the existing text/card contrast
    // guarantees still hold. 'tint' reads as texture; 'vivid' as a poster.
    // Overrides the flat minimal/terminal opt-out — an explicit image is an
    // explicit choice.
    final img = backgroundImage;
    // 'none' is a host asking for a flat page (MOTION-PLAN §11). It turns off
    // the picture here as well as the page ground, because a backdrop the host
    // switched off must not come back through the token that predates the
    // switch.
    if (img != null && img.isNotEmpty && backgroundTreatment != 'none') {
      final wash = backgroundTreatment == 'vivid'
          ? (isDark ? 0.62 : 0.55)
          : (isDark ? 0.88 : 0.85);
      return BoxDecoration(
        color: bg,
        image: DecorationImage(
          image: CachedNetworkImageProvider(img),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          colorFilter: ColorFilter.mode(
            bg.withOpacity(wash),
            BlendMode.srcATop,
          ),
        ),
      );
    }
    if (style == StyleChoice.minimal || style == StyleChoice.terminal) {
      return BoxDecoration(color: bg);
    }
    final tintTop = backdropTop;
    if (isDark) {
      final bottom = Color.alphaBlend(Colors.black.withOpacity(0.12), bg);
      return BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0.0, -0.75),
          radius: 1.35,
          colors: [tintTop, bg, bottom],
          stops: const [0.0, 0.5, 1.0],
        ),
      );
    }
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [tintTop, bg],
        stops: const [0.0, 0.6],
      ),
    );
  }

  // ---- Status tones -------------------------------------------------------

  Color toneColor(String? tone) {
    switch (tone) {
      case 'accent':
      case 'primary':
        return accent;
      // The SECONDARY accent as a tone — the natural pick for a second chart
      // series / paired stat. Previously unhandled: templates using
      // tone:"accent2" silently rendered muted. Falls back to a hue-rotated
      // accent when the theme sets no explicit accent2 (see accentSecondary).
      case 'accent2':
      case 'secondary':
        return accentSecondary;
      // The platform's status colours (StatusColours): a meaning is the same
      // on the page as in the host tools beside it.
      case 'success':
        return isDark ? StatusColours.goodDark : StatusColours.good;
      case 'warning':
        return isDark ? StatusColours.headsUpDark : StatusColours.headsUp;
      case 'danger':
        return isDark ? StatusColours.dangerDark : StatusColours.danger;
      case 'info':
        return isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
      // WHITE, for words on a photograph (walk, Journey 35: the one colour
      // words over a picture want was missing, so a dark-green kicker vanished
      // into the photo). The host's own choice; nothing defaults to it.
      case 'light':
        return const Color(0xFFFFFFFF);
      case 'muted':
        return textMuted;
      case 'neutral':
      default:
        return textMuted;
    }
  }

  Color toneSoft(String? tone) {
    if (tone == null || tone == 'neutral') return surfaceInset;
    final c = toneColor(tone);
    return isDark
        ? Color.alphaBlend(c.withOpacity(0.20), surface)
        : Color.alphaBlend(c.withOpacity(0.12), surface);
  }

  Color toneText(String? tone) {
    switch (tone) {
      case null:
      case 'neutral':
        return text;
      case 'muted':
        return textMuted;
      default:
        // On soft backgrounds, the strong variant of the tone reads best.
        final c = toneColor(tone);
        if (!isDark) {
          final hsl = HSLColor.fromColor(c);
          // Headings/labels are large-ish text → AA-large floor of 3.0, so a
          // saturated accent can't render as near-invisible on its surface.
          return _legible(
              hsl
                  .withLightness((hsl.lightness - 0.12).clamp(0.0, 1.0))
                  .toColor(),
              3.0);
        }
        return _legible(c, 3.0);
    }
  }

  Color onTone(String? tone) => inkOn(toneColor(tone));

  /// A tone as INK – words or an icon "in the tone" on a neutral surface:
  /// [toneColor] while it reads, else the strongest text ([inkOrText]). The
  /// status tones always read (StatusColours is chosen for both looks), so
  /// what this catches is the accent tones – `tone: "accent"` is the default
  /// on many parts, and a pale accent drawn raw as a row's value or a
  /// status icon disappeared. Fills keep [toneColor].
  Color toneInk(String? tone) => inkOrText(toneColor(tone));

  // ==========================================================================
  // SPACING SCALE  (density-aware, semantic)
  // ==========================================================================
  //
  // A single base unit scaled by density. Semantic names map to multiples so
  // the whole app breathes consistently and density retunes everything at once.

  double get _unit {
    switch (density) {
      case Density.compact:
        return 3.5;
      case Density.comfortable:
        return 4.0;
      case Density.spacious:
        return 5.0;
    }
  }

  double space(String? name) {
    switch (name) {
      case 'none':
        return 0;
      case 'xtight':
        return _unit * 1; // 4
      case 'tight':
        return _unit * 2; // 8
      case 'snug':
        return _unit * 3; // 12
      case 'normal':
        return _unit * 4; // 16
      case 'relaxed':
        return _unit * 6; // 24
      case 'loose':
        return _unit * 8; // 32
      case 'xloose':
        return _unit * 12; // 48
      case 'section':
        return _unit * 16; // 64 — between major page bands
      default:
        return _unit * 4;
    }
  }

  EdgeInsets pad(String? name) => EdgeInsets.all(space(name));

  EdgeInsets padSymmetric({String? h, String? v}) =>
      EdgeInsets.symmetric(horizontal: space(h), vertical: space(v));

  // ==========================================================================
  // RADIUS SCALE
  // ==========================================================================

  double radiusFor(String role) {
    // role: 'control' (buttons/inputs) | 'card' | 'pill' | 'surface'
    final base = switch (radius) {
      RadiusScale.sharp => 0.0,
      RadiusScale.rounded => 6.0,
      RadiusScale.soft => 12.0,
      RadiusScale.pill => 16.0,
    };
    switch (role) {
      case 'pill':
        return 999;
      case 'control':
        return radius == RadiusScale.pill ? 999 : base.clamp(0, 14);
      case 'card':
        return radius == RadiusScale.sharp ? 0 : base + 4;
      case 'surface':
        return radius == RadiusScale.sharp ? 0 : base + 8;
      default:
        return base;
    }
  }

  BorderRadius brFor(String role) =>
      BorderRadius.circular(radiusFor(role));

  // ==========================================================================
  // ELEVATION  (shadows tuned to surface family + mode)
  // ==========================================================================

  List<BoxShadow> elevation(int level) {
    if (level <= 0) return const [];

    // Personality retunes shadow depth (see StyleChoice).
    switch (style) {
      case StyleChoice.minimal:
      case StyleChoice.terminal:
        return const [];
      case StyleChoice.brutalist:
        final o = level.toDouble() + 1;
        return [
          BoxShadow(
            color: (isDark ? Colors.white : Colors.black)
                .withOpacity(isDark ? 0.85 : 0.9),
            offset: Offset(o, o),
            blurRadius: 0,
          ),
        ];
      case StyleChoice.soft:
        return [
          // Micro edge-definition so the airy blur doesn't leave the card
          // borderless-and-floaty against a same-value background.
          BoxShadow(
            color: (isDark ? Colors.black : const Color(0xFF0B1220))
                .withOpacity(isDark ? 0.30 : 0.05),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: (isDark ? Colors.black : const Color(0xFF0B1220))
                .withOpacity(isDark ? 0.45 : 0.12),
            blurRadius: 18.0 + level * 12,
            offset: Offset(0, 6.0 + level * 4.0),
            spreadRadius: -2,
          ),
          // Faint brand glow so raised surfaces feel lit, not just dropped.
          BoxShadow(
            color: accent.withOpacity(isDark ? 0.12 : 0.06),
            blurRadius: 24.0 + level * 10,
            spreadRadius: -6,
          ),
        ];
      case StyleChoice.premium:
        return [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.6 : 0.18),
            blurRadius: 26.0 + level * 12,
            offset: Offset(0, 10.0 + level * 6.0),
            spreadRadius: -6,
          ),
          // Brand glow — the "lit" luxury feel on hero surfaces.
          BoxShadow(
            color: accent.withOpacity(isDark ? 0.18 : 0.10),
            blurRadius: 30.0 + level * 10,
            spreadRadius: -8,
          ),
        ];
      case StyleChoice.clean:
        break;
    }

    // clean (default): LAYERED enterprise shadows — a crisp key shadow that
    // defines the card edge plus a soft ambient that gives it lift. The old
    // single 5%-opacity blur read as "no shadow" on light surfaces, which is
    // most of why default cards looked flat.
    final base = isDark ? Colors.black : const Color(0xFF0B1220);
    switch (level) {
      case 1:
        return [
          BoxShadow(
            color: base.withOpacity(isDark ? 0.35 : 0.07),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: base.withOpacity(isDark ? 0.40 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
            spreadRadius: -4,
          ),
        ];
      case 2:
        return [
          BoxShadow(
            color: base.withOpacity(isDark ? 0.40 : 0.08),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
          BoxShadow(
            color: base.withOpacity(isDark ? 0.45 : 0.10),
            blurRadius: 28,
            offset: const Offset(0, 12),
            spreadRadius: -6,
          ),
        ];
      default:
        return [
          BoxShadow(
            color: base.withOpacity(isDark ? 0.45 : 0.10),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
          BoxShadow(
            color: base.withOpacity(isDark ? 0.55 : 0.14),
            blurRadius: 48,
            offset: const Offset(0, 24),
            spreadRadius: -10,
          ),
        ];
    }
  }

  // ==========================================================================
  // TYPOGRAPHY  (a real ramp with display sizes for hero moments)
  // ==========================================================================
  //
  // Two families per pairing: a DISPLAY face for headings/hero, a BODY face
  // for everything else. Sizes form a modular-ish scale with room at the top
  // (display-1 = 64) which the old system entirely lacked.

  // THE PAIRINGS, IN ONE TABLE — [display, body]. This was two parallel switch
  // statements, which is a contract kept in two places: `refined` and
  // `humanist` deliberately use ONE face for both, and nothing said so except
  // the two switches happening to agree. Node-level font resolution needs to
  // read another pairing's faces too, and a third copy was not an option.
  static const Map<FontPairing, List<String>> _pairingFaces = {
    FontPairing.editorial: ['Fraunces', 'IBMPlexSans'],
    FontPairing.geometric: ['Sora', 'Inter'],
    FontPairing.refined: ['Cormorant', 'Cormorant'],
    FontPairing.technical: ['SpaceGrotesk', 'Inter'],
    FontPairing.humanist: ['Nunito', 'Nunito'],
    FontPairing.bold: ['Anton', 'Inter'],
    FontPairing.elegant: ['PlayfairDisplay', 'Inter'],
    FontPairing.playful: ['Fredoka', 'Nunito'],
    FontPairing.classic: ['LibreBaskerville', 'Lato'],
    FontPairing.mono: ['JetBrainsMono', 'Inter'],
  };

  String get displayFamily =>
      nodeFont ??
      (headingFont == null ? null : resolveNodeFont(headingFont, display: true)) ??
      customFont ??
      _pairingFaces[font]![0];

  String get bodyFamily =>
      (bodyFont == null ? null : resolveNodeFont(bodyFont, display: false)) ?? customFont ?? _pairingFaces[font]![1];

  /// A node-level `font` prop resolved to a real family, or null to inherit.
  ///
  /// PER-TEXT FONTS. The page's theme sets the default face; a text node
  /// carrying `font` overrides it for those words alone, and nothing else on
  /// the page moves. The model setting it while generating and the host
  /// setting it in edit mode write the SAME prop, which is why there is one
  /// code path here rather than two.
  ///
  /// Usually this is an exact family ("Pacifico"). One of the ten pairing
  /// tokens is accepted too and resolves to that pairing's display or body
  /// face — a model that writes `"font": "editorial"` on a heading means
  /// Fraunces, and passing "editorial" to the loader would fetch nothing and
  /// silently fall back to the platform face.
  String? resolveNodeFont(dynamic v, {required bool display}) {
    if (v is! String) return null;
    final s = v.trim();
    if (s.isEmpty) return null;
    for (final e in _pairingFaces.entries) {
      if (e.key.name == s.toLowerCase()) return e.value[display ? 0 : 1];
    }
    return s;
  }

  // Map an internal pairing family token (or a raw, app-supplied Google Fonts
  // family name) to the exact name GoogleFonts.getFont expects. Curated pairing
  // families map to their Google display names; ANY OTHER string passes through
  // unchanged, so an app can ask for an arbitrary family — "Pacifico",
  // "Dancing Script", "Lobster" — and get it.
  static const Map<String, String> _curatedFamilies = {
    'Fraunces': 'Fraunces',
    'Sora': 'Sora',
    'Cormorant': 'Cormorant',
    'SpaceGrotesk': 'Space Grotesk',
    'Nunito': 'Nunito',
    'IBMPlexSans': 'IBM Plex Sans',
    'Inter': 'Inter',
    'Anton': 'Anton',
    'PlayfairDisplay': 'Playfair Display',
    'Fredoka': 'Fredoka',
    'LibreBaskerville': 'Libre Baskerville',
    'Lato': 'Lato',
    'JetBrainsMono': 'JetBrains Mono',
  };

  String? _gfName(String? fam) {
    if (fam == null || fam.isEmpty) return null;
    return _curatedFamilies[fam] ?? fam;
  }

  // Apply the real typeface to a base style. DYNAMIC GoogleFonts.getFont — this
  // pulls in the full Google Fonts catalog (~7MB compressed) on purpose, so an
  // app can use ANY family, including a cursive/display one a user asks for. The
  // host's preload-gate warms the chosen family before first paint so there's no
  // swap. An unknown/invalid family throws → we fall back to the platform font.
  TextStyle _googleize(TextStyle base) {
    final name = _gfName(base.fontFamily);
    if (name == null) return base;
    try {
      return GoogleFonts.getFont(name, textStyle: base);
    } catch (_) {
      return base;
    }
  }

  // Kick off (and return a Future that completes when ready) the load of THIS
  // theme's display + body families. Calling the static methods registers each
  // load with GoogleFonts; pendingFonts() then resolves once they're decoded.
  // The host gates first paint on this (with a timeout). Safe to ignore the
  // result — on timeout/offline the fallback renders and the real font swaps in.
  // NOTE: async/await (not `return GoogleFonts.pendingFonts()`) is deliberate.
  // pendingFonts() returns Future<List<void>>; returning it directly makes the
  // runtime future's type List<void> even though this is declared Future<void>,
  // which breaks `.timeout(onTimeout: () {})` at runtime (the void callback
  // isn't a subtype of () => FutureOr<List<void>>). Awaiting yields a true
  // Future<void>.
  Future<void> warmFonts() async {
    // Touch the chosen styles so their loads are registered as pending.
    _googleize(TextStyle(fontFamily: displayFamily));
    _googleize(TextStyle(fontFamily: bodyFamily));
    await GoogleFonts.pendingFonts();
  }

  /// WARM EVERY FACE THIS PAGE WILL DRAW, the moment its AST arrives.
  ///
  /// Called from the channel service's `_applyFullState`, which is the join —
  /// so the fetch overlaps the work between "the payload landed" and "the
  /// first heading paints" instead of starting when that heading builds.
  ///
  /// WARM EARLY RATHER THAN BLOCK LATE. `warmFonts` above is written as a gate
  /// ("the host gates first paint on this"), and that gate was never wired —
  /// which turns out to be the right outcome for the wrong reason. Gating
  /// first paint spends a blank frame on EVERY open to fix a swap that only
  /// happens on the FIRST open per family per device, because google_fonts
  /// caches to disk after that. Overlapping costs nothing and fixes most of it.
  ///
  /// What is left when the fetch loses the race is the old behaviour: the
  /// fallback face paints and the real one swaps in. That is also exactly what
  /// happens offline, which is why this is fire-and-forget and why nothing
  /// waits on the future.
  ///
  /// It matters more than it used to. The ten pairings are shared across every
  /// event a person opens, so they warm once and stay warm; a custom family on
  /// one event is always a cold fetch, met by each guest once — and the reflow
  /// is the visible half, because faces have different metrics and a heading
  /// that fit on one line can wrap when the real one lands.
  static Future<void> warmFontsFor(
    Map<String, dynamic>? theme,
    dynamic ast,
  ) async {
    try {
      final tok = DesignTokens.fromThemeBlock(theme, Brightness.light);
      for (final family in fontFamiliesFor(theme, ast)) {
        tok._googleize(TextStyle(fontFamily: family));
      }
      await GoogleFonts.pendingFonts();
    } catch (_) {
      // A page that cannot warm its fonts still renders in the fallback. This
      // is an optimisation; it may never be the reason anything fails.
    }
  }

  /// Every font family a page will ask for: the theme's two faces plus every
  /// per-node `font` in the tree.
  ///
  /// Split out of [warmFontsFor] so the WALK can be tested without the LOADER.
  /// Which families this finds is ours and worth pinning; whether google_fonts
  /// then succeeds in fetching them is not, and asserting through it means
  /// asserting on a network call that tests deliberately switch off.
  static Set<String> fontFamiliesFor(Map<String, dynamic>? theme, dynamic ast) {
    try {
      // Brightness is irrelevant to which FAMILY is chosen; the light tokens
      // resolve the same faces as the dark ones.
      final tok = DesignTokens.fromThemeBlock(theme, Brightness.light);
      final families = <String>{tok.displayFamily, tok.bodyFamily};
      _collectNodeFonts(ast, tok, families);
      return families;
    } catch (_) {
      return const <String>{};
    }
  }

  // Every per-node `font` in the tree, resolved to a real family. Node fonts
  // are the ones most likely to be uncommon — a host reaches for one precisely
  // because the theme's face is not it — so leaving them out would warm the
  // faces that were already warm and miss the ones that are not.
  static void _collectNodeFonts(dynamic node, DesignTokens tok, Set<String> out) {
    if (node is Map) {
      final f = node['font'];
      if (f is String && f.trim().isNotEmpty) {
        // display: true is the safe guess for a warm — a pairing token used on
        // body text warms that pairing's display face instead, which is one
        // extra family at worst and never a missing one.
        final fam = tok.resolveNodeFont(f, display: true);
        if (fam != null) out.add(fam);
        final body = tok.resolveNodeFont(f, display: false);
        if (body != null) out.add(body);
      }
      for (final v in node.values) {
        _collectNodeFonts(v, tok, out);
      }
    } else if (node is List) {
      for (final v in node) {
        _collectNodeFonts(v, tok, out);
      }
    }
  }

  // Display faces that set a brand in HEADINGS but render digits as blobs
  // (ultra-condensed, high-contrast serif, or bubbly rounded forms). Big
  // numbers switch to the body face at heavy weight instead.
  static const Set<String> _decorativeDisplay = {
    'Anton', 'Cormorant', 'PlayfairDisplay', 'Fredoka', 'LibreBaskerville',
  };

  /// The face BIG NUMBERS are drawn in – [statValueStyle]'s choice, on its
  /// own so the rule can be read (and tested) without the font loader.
  // HEADING FACES WHOSE FIGURES ARE MADE FOR DISPLAY (walk, Journeys 13 and
  // 16): the countdown and the stats were a heavy sans on a slab-serif page.
  // The rule below still keeps a wild-west slab or a script off the numbers;
  // a heading face on this list – slabs, text serifs and geometric sans with
  // even lining figures – carries them, so the numbers read as the page.
  static const Set<String> _numericHeadings = {
    'Arvo', 'RobotoSlab', 'ZillaSlab', 'Bitter', 'Fraunces', 'Lora', 'Merriweather', 'DMSerifDisplay',
    'SourceSerif4', 'Newsreader', 'Syne', 'Sora', 'SpaceGrotesk', 'Outfit', 'Manrope', 'Archivo', 'Inter',
    'PlusJakartaSans', 'DMSans', 'Poppins', 'Montserrat', 'WorkSans', 'IBMPlexSans', 'IBMPlexSerif',
  };

  String get numberFamily {
    final headingReadsAsNumbers = _numericHeadings.contains(displayFamily.replaceAll(' ', ''));
    var family = nodeFont ??
        (headingFont != null
            ? (headingReadsAsNumbers ? displayFamily : bodyFamily)
            : customFont == null && _decorativeDisplay.contains(displayFamily)
                ? bodyFamily
                : displayFamily);
    // Some pairings (refined) use the same decorative face for body AND
    // display, so the body-face fallback can land right back on a
    // digits-as-blobs family. Guarantee a numeric-safe neutral in that case.
    if (nodeFont == null && customFont == null && bodyFont == null && _decorativeDisplay.contains(family)) {
      family = 'Inter';
    }
    return family;
  }

  /// The style for BIG NUMBERS — stat values, scores, counters. Uses the
  /// display face only when it's numeric-friendly; decorative faces fall back
  /// to the body family at w800 so digits stay crisp and legible. Tabular
  /// LINING figures always — several serif faces (Cormorant, Libre
  /// Baskerville) default to old-style (text) figures, which render "0" as a
  /// lowercase-o-height blob in a stat tile; 'lnum' forces the cap-height
  /// digits wherever the face carries them. An explicit customFont is the
  /// owner's call and is kept — the figure features still apply to it.
  ///
  /// THE PAGE'S HEADING FONT DOES NOT REACH THE NUMBERS (LLM-CALLS-PLAN E).
  /// It is picked for words – often by the model, often a display face – and
  /// a countdown in a wild-west slab or a script is the blob this style
  /// exists to prevent, so big numbers take the (readable) body face – unless
  /// the heading face is one whose figures are made for display
  /// ([_numericHeadings], walk Journeys 13 and 16). A
  /// block's OWN font is different: somebody set it on that block, stat and
  /// all, and it is kept.
  TextStyle statValueStyle({Color? color, double size = 34}) {
    return _googleize(TextStyle(
      fontFamily: numberFamily,
      fontSize: size,
      fontWeight: FontWeight.w800,
      height: 1.08,
      letterSpacing: -0.5,
      fontFeatures: const [
        FontFeature.tabularFigures(),
        FontFeature('lnum', 1), // lining figures: full-height digits
      ],
      color: color ?? textStrong,
    ));
  }

  /// Heading / display role → size + weight + tracking + family (with typeface).
  ///
  /// `family` is a per-node override (see [resolveNodeFont]); null inherits the
  /// theme's face, which is what almost every caller wants and passes.
  TextStyle headingStyle(String role, {Color? color, String? family}) =>
      _googleize(_withFamily(_headingRaw(role, color: color), family));

  /// [base] in this event's HEADING face, every other metric kept – the door
  /// the platform's text roles use (widgets/text_roles.dart). Through the same
  /// loader as [headingStyle], so a w800 role loads the face's real heavy cut
  /// instead of thickening the regular one.
  TextStyle inHeadingFace(TextStyle base) => _googleize(base.copyWith(fontFamily: displayFamily));

  /// [base] in this event's BODY face (see [inHeadingFace]).
  TextStyle inBodyFace(TextStyle base) => _googleize(base.copyWith(fontFamily: bodyFamily));

  /// Body text size role: xs | sm | md | lg | xl (with typeface).
  TextStyle bodyStyle(String? size, {String? weight, Color? color, String? family}) =>
      _googleize(_withFamily(_bodyRaw(size, weight: weight, color: color), family));

  // Swap the face and leave every other metric alone. Applied BEFORE
  // _googleize so an override goes through the same loader, the same curated
  // name mapping and the same fall-back-on-failure as a theme face.
  TextStyle _withFamily(TextStyle base, String? family) =>
      (family == null || family.isEmpty) ? base : base.copyWith(fontFamily: family);

  /// roles: display1, display2, h1, h2, h3, h4, overline
  TextStyle _headingRaw(String role, {Color? color}) {
    final c = color ?? textStrong;
    switch (role) {
      // Tabular figures on the display roles: these are what stat values /
      // countdowns / scores render in, and proportional digits made numeric
      // UI look wobbly and cheap. No effect on letters.
      case 'display1':
        return TextStyle(
            fontFamily: displayFamily,
            fontSize: 64,
            fontWeight: FontWeight.w800,
            height: 1.02,
            letterSpacing: -1.5,
            fontFeatures: const [
              FontFeature.tabularFigures(),
              FontFeature('lnum', 1), // full-height digits even in old-style serifs
            ],
            color: c);
      case 'display2':
        return TextStyle(
            fontFamily: displayFamily,
            fontSize: 48,
            fontWeight: FontWeight.w800,
            height: 1.05,
            letterSpacing: -1.0,
            fontFeatures: const [
              FontFeature.tabularFigures(),
              FontFeature('lnum', 1), // full-height digits even in old-style serifs
            ],
            color: c);
      case 'h1':
        return TextStyle(
            fontFamily: displayFamily,
            fontSize: 34,
            fontWeight: FontWeight.w700,
            height: 1.12,
            letterSpacing: -0.5,
            fontFeatures: const [
              FontFeature.tabularFigures(),
              FontFeature('lnum', 1), // full-height digits even in old-style serifs
            ],
            color: c);
      case 'h2':
        return TextStyle(
            fontFamily: displayFamily,
            fontSize: 26,
            fontWeight: FontWeight.w700,
            height: 1.18,
            letterSpacing: -0.3,
            fontFeatures: const [
              FontFeature.tabularFigures(),
              FontFeature('lnum', 1), // full-height digits even in old-style serifs
            ],
            color: c);
      case 'h3':
        return TextStyle(
            fontFamily: displayFamily,
            fontSize: 20,
            fontWeight: FontWeight.w600,
            height: 1.25,
            color: c);
      case 'h4':
        return TextStyle(
            fontFamily: bodyFamily,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            height: 1.3,
            color: c);
      case 'overline':
        return TextStyle(
            fontFamily: bodyFamily,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            height: 1.4,
            letterSpacing: 1.2,
            color: color ?? textMuted);
      default:
        return headingStyle('h3', color: color);
    }
  }

  /// The small line above a title at a host's size step – "sm" | "md" (the
  /// default, absent) | "lg" | "xl" – the same four steps as a Text
  /// (journey 10: it was the one line of a top band nobody could size).
  TextStyle overlineStyle(String? size, {Color? color, String? family}) {
    final base = headingStyle('overline', color: color, family: family);
    final f = switch (size) { 'sm' => 0.92, 'lg' => 1.17, 'xl' => 1.42, _ => 1.0 };
    if (f == 1.0) return base;
    return base.copyWith(
      fontSize: (base.fontSize ?? 12) * f,
      letterSpacing: (base.letterSpacing ?? 1.2) * f,
    );
  }

  /// Map AST heading `level` (1–4) plus optional `display` flag to a role.
  String headingRoleFor(int level, {bool display = false}) {
    if (display) return level <= 1 ? 'display1' : 'display2';
    switch (level) {
      case 1:
        return 'h1';
      case 2:
        return 'h2';
      case 3:
        return 'h3';
      default:
        return 'h4';
    }
  }

  TextStyle _bodyRaw(String? size, {String? weight, Color? color}) {
    final fs = switch (size) {
      'xs' => 12.0,
      'sm' => 13.5,
      'lg' => 18.0,
      'xl' => 22.0,
      _ => 15.0,
    };
    final fw = switch (weight) {
      'medium' => FontWeight.w500,
      'semibold' => FontWeight.w600,
      'bold' => FontWeight.w700,
      _ => FontWeight.w400,
    };
    return TextStyle(
      fontFamily: bodyFamily,
      fontSize: fs,
      fontWeight: fw,
      height: 1.55,
      color: color ?? text,
    );
  }

  // ==========================================================================
  // PARSERS
  // ==========================================================================

  static Color _parseAccent(dynamic v) {
    if (v is String) {
      var h = v.replaceAll('#', '').trim();
      if (h.length == 6) h = 'FF$h';
      if (h.length == 8) {
        final n = int.tryParse(h, radix: 16);
        if (n != null) return Color(n);
      }
    }
    return const Color(0xFF2563EB);
  }

  static ThemeModeChoice _parseMode(dynamic v) => switch (v) {
        'light' => ThemeModeChoice.light,
        'dark' => ThemeModeChoice.dark,
        _ => ThemeModeChoice.auto,
      };

  static FontPairing _parseFont(dynamic v) => switch (v) {
        'editorial' => FontPairing.editorial,
        'refined' => FontPairing.refined,
        'technical' => FontPairing.technical,
        'humanist' => FontPairing.humanist,
        'bold' => FontPairing.bold,
        'elegant' => FontPairing.elegant,
        'playful' => FontPairing.playful,
        'classic' => FontPairing.classic,
        'mono' => FontPairing.mono,
        _ => FontPairing.geometric,
      };

  static Density _parseDensity(dynamic v) => switch (v) {
        'compact' => Density.compact,
        'spacious' => Density.spacious,
        _ => Density.comfortable,
      };

  static RadiusScale _parseRadius(dynamic v) => switch (v) {
        'sharp' => RadiusScale.sharp,
        'rounded' => RadiusScale.rounded,
        'pill' => RadiusScale.pill,
        _ => RadiusScale.soft,
      };

  static SurfaceFamily _parseSurface(dynamic v) => switch (v) {
        'paper' => SurfaceFamily.paper,
        'warm' => SurfaceFamily.warm,
        'ink' => SurfaceFamily.ink,
        _ => SurfaceFamily.slate,
      };

  static StyleChoice _parseStyle(dynamic v) => switch (v) {
        'soft' => StyleChoice.soft,
        'brutalist' => StyleChoice.brutalist,
        'minimal' => StyleChoice.minimal,
        'premium' => StyleChoice.premium,
        'terminal' => StyleChoice.terminal,
        _ => StyleChoice.clean,
      };
}

/// Provides the active [DesignTokens] down the widget tree so every renderer
/// node can read tokens without prop-drilling.
class TokenScope extends InheritedWidget {
  final DesignTokens tokens;

  const TokenScope({
    super.key,
    required this.tokens,
    required super.child,
  });

  static DesignTokens of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<TokenScope>();
    assert(scope != null, 'TokenScope.of() called with no TokenScope ancestor');
    return scope!.tokens;
  }

  @override
  bool updateShouldNotify(TokenScope oldWidget) => oldWidget.tokens != tokens;
}

/// Propagates whether the current subtree sits on a saturated/dark "accent"
/// surface. Text components read this to choose a contrasting (on-accent) color
/// automatically, so the same component is legible on white and on a colored
/// Band. A Band with an accent/dark background sets it true; a Card (which
/// paints its own light surface) resets it to false so text inside the card
/// stays dark. Defaults to false when no scope is present.
class SurfaceScope extends InheritedWidget {
  final bool onAccent;

  const SurfaceScope({
    super.key,
    required this.onAccent,
    required super.child,
  });

  static bool of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SurfaceScope>();
    return scope?.onAccent ?? false;
  }

  @override
  bool updateShouldNotify(SurfaceScope oldWidget) =>
      oldWidget.onAccent != onAccent;
}
