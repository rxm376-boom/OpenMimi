// Journey 10 (Oct 1 2026): an event's accent was used as it stands on light
// and dark pages alike. On a dark page a wine accent drew the artwork's "30",
// its sparkles and the big display title all but invisible, and where a check
// existed (accent words) it turned the words plain white, losing the event's
// colour. Now every accent that sits on the page's ground is moved by
// lightness alone until it reads – lighter on a dark page, deeper on a light
// one – keeping its hue.
//
// Every template's look and every vibe, in light AND dark, plus a spread of
// hand-picked accents a host could choose.

import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _ratio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Color _hex(String h) => Color(0xFF000000 | int.parse(h.replaceFirst('#', ''), radix: 16));

List<Map<String, dynamic>> _themes() {
  final d = jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map;
  final out = <Map<String, dynamic>>[];
  for (final group in ['templates', 'vibes']) {
    final m = d[group];
    if (m is Map) {
      for (final v in m.values) {
        if (v is Map) out.add(Map<String, dynamic>.from(v));
      }
    }
  }
  // Accents a host can pick by hand (the swatches and the wheel's extremes),
  // on every surface family.
  for (final a in ['#6B1030', '#1E3A8A', '#111827', '#FDE68A', '#A7F3D0', '#FFFFFF', '#7C3AED', '#B45309']) {
    for (final s in ['paper', 'slate', 'warm', 'ink']) {
      out.add({'accent': a, 'surface': s});
    }
  }
  return out;
}

void main() {
  final themes = _themes();

  test('the fixture has the looks', () => expect(themes.length, greaterThan(40)));

  for (final brightness in Brightness.values) {
    test('accent words read on every look (${brightness.name})', () {
      for (final th in themes) {
        final t = DesignTokens.fromThemeBlock(th, brightness);
        expect(_ratio(t.accentInk, t.surfaceInset), greaterThanOrEqualTo(2.99), reason: '$th');
        for (final c in t.inkGradient.colors) {
          expect(_ratio(c, t.surfaceInset), greaterThanOrEqualTo(2.99), reason: 'display title $th');
        }
        expect(_ratio(t.artInk(t.accent), t.bg), greaterThanOrEqualTo(2.99), reason: 'artwork words $th');
      }
    });

    test('the artwork shows on every page ground (${brightness.name})', () {
      for (final th in themes) {
        final t = DesignTokens.fromThemeBlock(th, brightness);
        final roles = MotifPaint.rolesFor(t);
        expect(_ratio(_hex(roles['accent']!), t.bg), greaterThanOrEqualTo(1.99), reason: '$th');
        expect(_ratio(_hex(roles['accent2']!), t.bg), greaterThanOrEqualTo(1.99), reason: '$th');
      }
    });
  }

  test('a wine accent on a dark page keeps its colour – lifted, not white', () {
    final t = DesignTokens.fromThemeBlock(const {'accent': '#6B1030', 'surface': 'ink'}, Brightness.dark);
    final wine = HSLColor.fromColor(t.accent);
    for (final c in [t.accentInk, t.artAccent, t.artInk(t.accent)]) {
      final h = HSLColor.fromColor(c);
      expect((h.hue - wine.hue).abs(), lessThan(2), reason: 'same hue');
      expect(h.lightness, greaterThan(wine.lightness), reason: 'lifted');
      expect(c, isNot(t.textStrong), reason: 'not the plain text colour');
    }
  });

  test('an accent that already reads is left exactly as picked', () {
    final t = DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light);
    expect(t.accentInk, t.accent);
    expect(t.artAccent, t.accent);
  });
}
