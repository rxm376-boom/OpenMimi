import 'package:flutter/material.dart';
import 'design_tokens.dart';

/// ============================================================================
/// VARIANTS
/// ============================================================================
///
/// Thin mapping from AST enum strings → resolved visual values, all sourced
/// from [DesignTokens]. There are NO hardcoded colors or pixel constants here
/// anymore; every value derives from the active theme. This is what lets a
/// single AST render as ESPN-red-dense or CNN-serif-editorial purely by
/// swapping the build's theme block.
///
/// Components call these with the tokens they read from TokenScope.of(context).
/// ============================================================================

class Variants {
  // ==========================================================================
  // CARD
  // ==========================================================================
  //
  // variant: surface | elevated | outlined | ghost | accent | inset
  // tone:    only meaningful for `accent` (which status color it tints toward)

  static BoxDecoration cardDecoration(
    DesignTokens t,
    String? variant,
    String? tone,
  ) {
    final br = t.brFor('card');
    switch (variant) {
      case 'elevated':
        // Hairline + shadow: the shadow gives lift, the hairline keeps the
        // edge crisp where the shadow fades (top edge especially).
        return BoxDecoration(
          color: t.surface,
          borderRadius: br,
          border: Border.all(color: t.hairline),
          boxShadow: t.elevation(2),
        );
      case 'outlined':
        return BoxDecoration(
          color: t.surface,
          borderRadius: br,
          border: Border.all(color: t.border),
        );
      case 'ghost':
        return BoxDecoration(
          color: Colors.transparent,
          borderRadius: br,
        );
      case 'inset':
        return BoxDecoration(
          color: t.surfaceInset,
          borderRadius: br,
        );
      case 'accent':
        final c = t.toneColor(tone ?? 'accent');
        return BoxDecoration(
          color: t.toneSoft(tone ?? 'accent'),
          borderRadius: br,
          border: Border(left: BorderSide(color: c, width: 3)),
        );
      case 'gradient':
        return BoxDecoration(
          gradient: t.accentGradient,
          borderRadius: br,
          boxShadow: t.elevation(2),
        );
      case 'tile':
        // Premium "action tile" — a raised surface with a faint brand wash and a
        // hairline accent edge (the Create/Join hero-tile look). The style glow
        // from elevation() makes it read as lit. For big tap targets: pair with
        // an icon + heading child.
        return BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                t.accent.withOpacity(t.isDark ? 0.10 : 0.05),
                t.surface,
              ),
              t.surface,
            ],
          ),
          borderRadius: br,
          border: Border.all(
            color: t.accent.withOpacity(t.isDark ? 0.30 : 0.18),
          ),
          boxShadow: t.elevation(2),
        );
      case 'bordered':
        return BoxDecoration(
          color: t.surface,
          borderRadius: br,
          border: Border.all(color: t.borderStrong, width: 1.5),
        );
      case 'glass':
        return BoxDecoration(
          color: t.surface.withOpacity(0.55),
          borderRadius: br,
          border: Border.all(color: t.hairline),
          boxShadow: t.elevation(1),
        );
      case 'surface':
      default:
        return BoxDecoration(
          color: t.surface,
          borderRadius: br,
          border: Border.all(color: t.hairline),
          boxShadow: t.elevation(1),
        );
    }
  }

  // ==========================================================================
  // BUTTON
  // ==========================================================================
  //
  // variant: primary | secondary | subtle | ghost | outlined | danger
  // size:    sm | md | lg | xl

  // [ownAccent]: the node carries its own Edit-Mode accent — on the neutral
  // variants (ghost/outlined/secondary) the label (and outline) paint in the
  // picked color, which is otherwise invisible there. Filled variants ignore
  // it: their fill already takes the accent and onAccent guarantees contrast.
  static _BtnColors buttonColors(DesignTokens t, String? variant,
      {bool ownAccent = false}) {
    switch (variant) {
      case 'secondary':
        return _BtnColors(
            bg: t.surfaceInset, fg: ownAccent ? t.accentInk : t.textStrong);
      case 'subtle':
        return _BtnColors(bg: t.accentSoft, fg: t.toneText('accent'));
      case 'ghost':
        return _BtnColors(
            bg: Colors.transparent, fg: ownAccent ? t.accentInk : t.text);
      case 'outlined':
        return _BtnColors(
            bg: Colors.transparent,
            fg: ownAccent ? t.accentInk : t.textStrong,
            border: ownAccent ? t.accentInk : t.border);
      case 'danger':
        return _BtnColors(bg: t.toneColor('danger'), fg: t.onTone('danger'));
      case 'gradient':
        return _BtnColors(
            bg: t.accent, fg: t.onAccent, gradient: t.accentGradient);
      case 'dashed':
        // "Add / create new" affordance — a dashed accent outline that reads as
        // an empty, fillable slot (New card, + Add expense) rather than a solid
        // CTA. The dashed stroke itself is painted in _button (Flutter has no
        // native dashed border).
        return _BtnColors(bg: Colors.transparent, fg: t.accentInk, dashed: true);
      case 'primary':
      default:
        return _BtnColors(bg: t.accent, fg: t.onAccent);
    }
  }

  // Disabled buttons get a REAL disabled treatment, not an opacity fade.
  // Fading a filled accent button (the old Opacity(0.45) wrapper) produced a
  // washed brand tint with near-invisible white text — on a light warm accent
  // it read as broken, not as "fill the form first". A neutral inset fill with
  // muted (but still _legible-clamped) text is unambiguous in both modes.
  // Transparent variants keep their transparency and just mute the label.
  static _BtnColors disabledButtonColors(DesignTokens t, String? variant) {
    switch (variant) {
      case 'ghost':
      case 'dashed':
        return _BtnColors(bg: Colors.transparent, fg: t.textFaint);
      case 'outlined':
        return _BtnColors(
            bg: Colors.transparent, fg: t.textFaint, border: t.hairline);
      default:
        return _BtnColors(bg: t.surfaceInset, fg: t.textFaint);
    }
  }

  static EdgeInsets buttonPadding(DesignTokens t, String? size) {
    switch (size) {
      case 'sm':
        return EdgeInsets.symmetric(
            horizontal: t.space('snug'), vertical: t.space('tight') * 0.85);
      case 'lg':
        return EdgeInsets.symmetric(
            horizontal: t.space('relaxed'), vertical: t.space('snug'));
      case 'xl':
        return EdgeInsets.symmetric(
            horizontal: t.space('loose'), vertical: t.space('normal'));
      default:
        return EdgeInsets.symmetric(
            horizontal: t.space('normal'), vertical: t.space('snug') * 0.85);
    }
  }

  static double buttonTextSize(String? size) {
    switch (size) {
      case 'sm':
        return 13;
      case 'lg':
        return 16.5;
      case 'xl':
        return 18.5;
      default:
        return 14.5;
    }
  }

  // ==========================================================================
  // INPUTS
  // ==========================================================================
  //
  // variant: outline | filled | underline

  static InputDecoration inputDecoration(
    DesignTokens t, {
    String? variant,
    String? size,
    String? placeholder,
    String? helperText,
    String? errorText,
    Widget? prefixIcon,
  }) {
    final br = t.brFor('control');
    final pad = _inputPadding(t, size);
    final hint = TextStyle(color: t.textFaint, fontFamily: t.bodyFamily);

    switch (variant) {
      case 'filled':
        return InputDecoration(
          isDense: true,
          filled: true,
          fillColor: t.surfaceInset,
          hintText: placeholder,
          hintStyle: hint,
          helperText: helperText,
          errorText: errorText,
          prefixIcon: prefixIcon,
          contentPadding: pad,
          border: OutlineInputBorder(
              borderRadius: br, borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(
              borderRadius: br, borderSide: BorderSide.none),
          focusedBorder: OutlineInputBorder(
              borderRadius: br,
              borderSide: BorderSide(color: t.accent, width: 1.5)),
        );
      case 'underline':
        return InputDecoration(
          isDense: true,
          hintText: placeholder,
          hintStyle: hint,
          helperText: helperText,
          errorText: errorText,
          prefixIcon: prefixIcon,
          contentPadding: pad,
          enabledBorder:
              UnderlineInputBorder(borderSide: BorderSide(color: t.border)),
          focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: t.accent, width: 1.5)),
        );
      case 'outline':
      default:
        return InputDecoration(
          isDense: true,
          hintText: placeholder,
          hintStyle: hint,
          helperText: helperText,
          errorText: errorText,
          prefixIcon: prefixIcon,
          contentPadding: pad,
          enabledBorder:
              OutlineInputBorder(borderRadius: br, borderSide: BorderSide(color: t.border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: br,
              borderSide: BorderSide(color: t.accent, width: 1.5)),
        );
    }
  }

  static EdgeInsets _inputPadding(DesignTokens t, String? size) {
    switch (size) {
      case 'sm':
        return EdgeInsets.symmetric(
            horizontal: t.space('snug'), vertical: t.space('tight'));
      case 'lg':
        return EdgeInsets.symmetric(
            horizontal: t.space('normal'), vertical: t.space('normal'));
      default:
        return EdgeInsets.symmetric(
            horizontal: t.space('snug'), vertical: t.space('snug'));
    }
  }

  // ==========================================================================
  // BADGE / ALERT
  // ==========================================================================
  //
  // Badge variant: soft | solid | outlined
  // Alert variant: soft | solid | outlined

  static BoxDecoration badgeDecoration(
      DesignTokens t, String? variant, String? tone) {
    final br = BorderRadius.circular(t.radiusFor('pill'));
    switch (variant) {
      case 'solid':
        return BoxDecoration(color: t.toneColor(tone), borderRadius: br);
      case 'outlined':
        return BoxDecoration(
          color: Colors.transparent,
          border: Border.all(color: t.toneColor(tone)),
          borderRadius: br,
        );
      default:
        // Soft badges get a faint toned edge — without it a soft chip on a
        // same-value surface read as a smudge rather than a badge.
        return BoxDecoration(
          color: t.toneSoft(tone),
          border: Border.all(color: t.toneColor(tone).withOpacity(0.28)),
          borderRadius: br,
        );
    }
  }

  static Color badgeTextColor(DesignTokens t, String? variant, String? tone) {
    if (variant == 'solid') return t.onTone(tone);
    return t.toneText(tone);
  }

  static BoxDecoration alertDecoration(
      DesignTokens t, String? variant, String? tone) {
    final br = t.brFor('card');
    switch (variant) {
      case 'solid':
        return BoxDecoration(color: t.toneColor(tone), borderRadius: br);
      case 'outlined':
        return BoxDecoration(
          color: t.surface,
          border: Border.all(color: t.toneColor(tone)),
          borderRadius: br,
        );
      default:
        final c = t.toneColor(tone);
        return BoxDecoration(
          color: t.toneSoft(tone),
          borderRadius: br,
          border: Border(left: BorderSide(color: c, width: 3)),
        );
    }
  }

  static Color alertTextColor(DesignTokens t, String? variant, String? tone) {
    if (variant == 'solid') return t.onTone(tone);
    return t.toneText(tone);
  }

  // ==========================================================================
  // ALIGNMENT
  // ==========================================================================

  static TextAlign textAlign(String? align) {
    switch (align) {
      case 'center':
        return TextAlign.center;
      // "right" is what the component table declares (left | center | right);
      // "end" is kept for pages written before it. "right" used to fall
      // through to left.
      case 'right':
      case 'end':
        return TextAlign.right;
      default:
        return TextAlign.left;
    }
  }

  static MainAxisAlignment justify(String? value) {
    switch (value) {
      case 'center':
        return MainAxisAlignment.center;
      case 'end':
        return MainAxisAlignment.end;
      case 'between':
        return MainAxisAlignment.spaceBetween;
      case 'around':
        return MainAxisAlignment.spaceAround;
      case 'evenly':
        return MainAxisAlignment.spaceEvenly;
      default:
        return MainAxisAlignment.start;
    }
  }

  static CrossAxisAlignment crossAlign(String? value) {
    switch (value) {
      case 'start':
        return CrossAxisAlignment.start;
      case 'end':
        return CrossAxisAlignment.end;
      case 'stretch':
        return CrossAxisAlignment.stretch;
      case 'center':
      default:
        return CrossAxisAlignment.center;
    }
  }

  // ==========================================================================
  // MEDIA
  // ==========================================================================

  static BorderRadius imageRadius(DesignTokens t, String? value) {
    switch (value) {
      case 'none':
        return BorderRadius.zero;
      case 'small':
        return BorderRadius.circular(t.radiusFor('control'));
      case 'large':
        return BorderRadius.circular(t.radiusFor('surface'));
      case 'full':
        return BorderRadius.circular(999);
      default:
        return t.brFor('card');
    }
  }

  static BoxFit imageFit(String? value) {
    switch (value) {
      case 'contain':
        return BoxFit.contain;
      case 'fill':
        return BoxFit.fill;
      default:
        return BoxFit.cover;
    }
  }

  static double iconSize(String? size) {
    switch (size) {
      case 'sm':
        return 16;
      case 'lg':
        return 32;
      case 'xl':
        return 48;
      default:
        return 22;
    }
  }

  static double avatarSize(String? size) {
    switch (size) {
      case 'sm':
        return 32;
      case 'lg':
        return 56;
      case 'xl':
        return 80;
      default:
        return 44;
    }
  }

  static double progressHeight(String? size) {
    switch (size) {
      case 'sm':
        return 6;
      case 'lg':
        return 14;
      default:
        return 9;
    }
  }

  static double spinnerSize(String? size) {
    switch (size) {
      case 'sm':
        return 16;
      case 'lg':
        return 44;
      default:
        return 28;
    }
  }

  static double modalMaxWidth(String? size) {
    switch (size) {
      case 'sm':
        return 380;
      case 'lg':
        return 680;
      case 'xl':
        return 920;
      default:
        return 520;
    }
  }
}

class _BtnColors {
  final Color bg;
  final Color fg;
  final Color? border;
  final Gradient? gradient;
  final bool dashed;
  const _BtnColors(
      {required this.bg,
      required this.fg,
      this.border,
      this.gradient,
      this.dashed = false});
}