// WORDS STAY WHOLE AT ANY TEXT SIZE (RENDER-PLAN part 3).
//
// At iOS's largest text a single word can be wider than the line it sits on,
// and a Text breaks it wherever the line ends: "Communit / y", "Friendsgiv /
// ing", "Ra / ghunath / an-O'Co / nnell". Nothing overflows, so no test
// reports it; it was found by looking at renders.
//
// WordFit lowers the text size JUST enough for the widest word — split at
// spaces and after hyphens, which is where lines break — to fit the width, and
// leaves the text alone whenever it already fits. The text still wraps
// between words; only a word that could never fit changes size. Measured in
// the style the text actually DRAWS with (the ambient DefaultTextStyle merged
// with its own), because a bare style measures in the wrong face — the You
// sheet's name was sized wrongly twice before this was right.

import 'package:flutter/material.dart';

/// The width of the widest unbreakable piece of [text] at this device's text
/// size, in [style] merged over the ambient text style.
double widestWordWidth(BuildContext context, String text, TextStyle? style) {
  final drawn = DefaultTextStyle.of(context).style.merge(style);
  final scaler = MediaQuery.textScalerOf(context);
  var widest = 0.0;
  for (final word in text.split(RegExp(r'\s+|(?<=-)'))) {
    if (word.isEmpty) continue;
    final painter = TextPainter(
      text: TextSpan(text: word, style: drawn),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    if (painter.width > widest) widest = painter.width;
    painter.dispose();
  }
  return widest;
}

/// Wraps [child] — a Text showing [text] in [style] — so that its widest word
/// fits the width it is given.
///
/// Uses a LayoutBuilder, so it must not sit under an intrinsic-size query
/// (IntrinsicWidth / IntrinsicHeight). Where it does — the renderer marks
/// those places with `_IntrinsicScope` — pass [screenBound]: the limit is
/// then the screen's width less [gutter], which needs no layout pass, catches
/// the full-width case, and is safe anywhere.
class WordFit extends StatelessWidget {
  const WordFit({
    super.key,
    required this.text,
    required this.child,
    this.style,
    this.screenBound = false,
    this.gutter = 48,
  });

  final String text;
  final TextStyle? style;
  final Widget child;
  final bool screenBound;
  final double gutter;

  Widget _fitted(BuildContext context, double maxWidth) {
    if (!maxWidth.isFinite || maxWidth <= 0) return child;
    final widest = widestWordWidth(context, text, style);
    if (widest <= maxWidth) return child;
    final scale = MediaQuery.textScalerOf(context).scale(1) * maxWidth / widest * 0.98;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (screenBound) {
      return _fitted(context, MediaQuery.sizeOf(context).width - gutter);
    }
    return LayoutBuilder(builder: (context, c) => _fitted(context, c.maxWidth));
  }
}
