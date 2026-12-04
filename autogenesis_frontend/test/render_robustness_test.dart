// Render-robustness / golden harness.
//
// GOAL: the renderer must NEVER throw on any *plausible* AST, on any device.
// A build LLM cannot prevent a renderer crash — so every crash we ship is our
// bug, not the model's. This suite renders:
//   1. every real template in $backendSourceRoot/priv/templates (all screens, as
//      both owner and guest), and
//   2. a set of adversarial-but-plausible synthetic ASTs (missing fields, empty
//      collections, aspect-less images, an open Modal with inputs, giant text),
// across a CROSS-DEVICE viewport matrix (native mobile, mobile at 1.5x text for
// accessibility, tablet, wide web). For each it asserts that NOTHING was thrown
// (framework errors, layout overflow, bad casts) and that no section fell back
// to the "hit a snag" error boundary.
//
// Run: `flutter test test/render_robustness_test.dart`
//
// RENDER-PLAN (Sep 14 2026): the text is drawn in REAL fonts
// (test/support/real_fonts.dart). Before that every glyph was a full-width
// block and this suite reported 60 failing templates, 47 of them phantoms.
// The matrix also gained the smallest phones (320), Android's largest font
// (2.0x), large text on EVERY screen rather than the first, and a dark pass.
//
// This is a regression net for the exact class of bugs we hit by hand this
// cycle: the aspect-less Image crash, the map-marker overflow, the inline-Modal
// / Overlay lifecycle errors, and the missing-Material TextField crash.

import 'support/backend_source.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

// ---------------------------------------------------------------------------
// Cross-device viewport matrix: (logical size, textScale).
// ---------------------------------------------------------------------------
class _Viewport {
  final String name;
  final Size size;
  final double textScale;
  const _Viewport(this.name, this.size, this.textScale);
}

const _viewports = <_Viewport>[
  // iPhone SE (1st gen) and the small Androids — the narrowest a page meets.
  _Viewport('small-phone', Size(320, 640), 1.0),
  _Viewport('mobile', Size(360, 740), 1.0),
  _Viewport('mobile-large-text', Size(360, 740), 1.5), // a11y / native large font
  // Android's largest font setting. The app does not clamp text scaling, so
  // every scale a device offers reaches the page.
  _Viewport('mobile-largest-text', Size(360, 740), 2.0),
  // iOS's largest accessibility size (RENDER-PLAN part 2). The owner ruled
  // text scaling is never capped, so this reaches the page too.
  _Viewport('ios-a11y-largest', Size(390, 844), 3.1),
  _Viewport('tablet', Size(768, 1024), 1.0),
  _Viewport('web-wide', Size(1280, 900), 1.0),
];

// A faithful $state/$local/$context bundle, mirroring miniapp_screen's
// mergedState. Derived keys are intentionally NOT precomputed — a robust
// renderer must tolerate a $state.<derived> that resolves to null/empty.
Map<String, dynamic> _mergedState(
  Map<String, dynamic> ast, {
  required bool owner,
  String? screen,
}) {
  final state =
      (ast['state'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  final local =
      (ast['local'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  if (screen != null) local[r'__screen__'] = screen;
  return <String, dynamic>{
    ...state,
    r'$state': {...state},
    r'$local': local,
    r'$context': <String, dynamic>{
      'caller_id': 'tester-1',
      'caller_name': 'Tester',
      'caller_avatar': '🙂',
      'is_owner': owner,
      'role': owner ? 'owner' : 'member',
      'public_url': 'https://example.com/app',
      'owner_name': 'Owner',
      'owner_avatar': '😀',
      'owner_icon': '🏫',
    },
  };
}

// Pump one AST at one viewport and return everything that went wrong.
Future<List<String>> _renderProblems(
  WidgetTester tester,
  Map<String, dynamic> ast, {
  required _Viewport vp,
  required bool owner,
  required bool editing,
  String? screen,
  Brightness brightness = Brightness.light,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = vp.size;
  addTearDown(tester.view.reset);

  // WHERE, not just WHAT (RENDER-PLAN). Flutter prints the full report —
  // including "the relevant error-causing widget was … ast_renderer.dart:N" —
  // for the FIRST error in a test only; every later one arrives as a bare
  // "A RenderFlex overflowed by 33 pixels". A failure that cannot say which
  // widget is a failure nobody can act on, so each error's source line is
  // captured here and printed with it.
  final origOnError = FlutterError.onError;
  final sources = <String>[];
  final summaries = <String>[];
  FlutterError.onError = (details) {
    final m = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(details.toString());
    sources.add(m?.group(0) ?? '');
    summaries.add('${details.exception}'.split('\n').first);
    origOnError?.call(details);
  };

  final theme = (ast['theme'] as Map?)?.cast<String, dynamic>();
  // A theme that is dark draws dark, as the event page does
  // (miniapp_screen: `astMode == 'dark'`); the dark pass below still forces
  // dark on a light one, the way "auto" does on a dark device.
  final tokens = DesignTokens.fromThemeBlock(
    theme,
    theme?['mode'] == 'dark' ? Brightness.dark : brightness,
  );

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', brightness: brightness),
      home: Builder(
        builder: (ctx) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(
            textScaler: TextScaler.linear(vp.textScale),
          ),
          child: Scaffold(
            // A scroll view gives unbounded HEIGHT (the real app scrolls), so
            // only genuine HORIZONTAL / cross-axis overflow — the cross-device
            // failure we care about — trips the overflow reporter.
            body: SingleChildScrollView(
              child: AstRenderer(
                ast: ast,
                state: _mergedState(ast, owner: owner, screen: screen),
                tokens: tokens,
                editing: editing,
                onAction: (_, __) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  // Let post-frame work run (Modal overlay insertion, entrance animations)
  // without pumpAndSettle, which would hang on looping shimmer animations.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));

  FlutterError.onError = origOnError;

  final problems = <String>[];
  Object? ex;
  var n = 0;
  while ((ex = tester.takeException()) != null) {
    final first = '$ex'.split('\n').first;
    final at = n < sources.length && sources[n].isNotEmpty ? ' (at ${sources[n]})' : '';
    problems.add('threw: $first$at');
    n++;
  }
  // "Multiple exceptions (7) were detected" is ONE takeException carrying
  // seven errors; name every one of them, not just the first.
  if (n > 0 && sources.length > n) {
    for (var i = 1; i < sources.length; i++) {
      final at = sources[i].isNotEmpty ? ' (at ${sources[i]})' : '';
      problems.add('also threw: ${summaries[i]}$at');
    }
  }
  if (find.textContaining('hit a snag').evaluate().isNotEmpty) {
    problems.add('rendered a "section hit a snag" error boundary');
  }
  problems.addAll(_illegibleText(tester));
  return problems;
}

// ILLEGIBLE, NOT OVERFLOWING (RENDER-PLAN). A shrink-to-fit guard never
// overflows — it scales the text down instead, and past a point that is just
// as broken: shift-board's "SPOTS OPEN" drew a few pixels tall on a 320px
// phone and every other check here passed. Any text drawn smaller than this
// on screen is reported, with what it said.
const double _minLegiblePx = 9;

List<String> _illegibleText(WidgetTester tester) {
  final out = <String>[];
  final root = tester.binding.renderViews.first;
  void visit(RenderObject o) {
    if (o is RenderParagraph && o.hasSize && o.size.width > 0 && o.size.height > 0) {
      final text = o.text.toPlainText().trim();
      final base = o.text.style?.fontSize ?? 14;
      final scaled = o.textScaler.scale(base);
      final onScreen = scaled * o.getTransformTo(null).getMaxScaleOnAxis();
      // An emoji or single glyph in an icon slot is sized on purpose.
      if (text.runes.length > 2 && onScreen < _minLegiblePx) {
        final shown = text.length > 40 ? '${text.substring(0, 40)}…' : text;
        out.add('text drawn ${onScreen.toStringAsFixed(1)}px tall, too small to read: "$shown"');
      }
    }
    o.visitChildren(visit);
  }

  root.visitChildren(visit);
  return out;
}

// ---------------------------------------------------------------------------
// Adversarial-but-plausible synthetic ASTs. A prompt could produce any of
// these; none should crash.
// ---------------------------------------------------------------------------
List<Map<String, dynamic>> _syntheticAsts() {
  Map<String, dynamic> app(String label, dynamic children, {Map? state}) => {
        'theme': {'accent': '#2563EB', 'style': 'soft', 'surface': 'paper'},
        'state': state ?? {},
        'local': {},
        'screens': {
          'ui': {
            'type': 'Page',
            'max_width': 900,
            'children': children is List ? children : [children],
          }
        },
        'initial_screen': 'ui',
        '__label': label,
      };

  return [
    // Image with NO aspect and no width — the crash we fixed (infinity.round()).
    app('image-no-aspect', {
      'type': 'Image',
      'src': 'https://example.com/x.jpg',
    }),
    // Long unbroken strings inside a Row — cross-device overflow bait.
    app('row-of-long-text', {
      'type': 'Flex',
      'direction': 'row',
      'children': [
        {'type': 'Text', 'content': 'Supercalifragilistic' * 6},
        {'type': 'Text', 'content': 'Antidisestablishment' * 6},
      ],
    }),
    // List over an EMPTY data source with no `empty` prop.
    app('empty-list-no-empty', {
      'type': 'List',
      'data_source': r'$state.nope',
      'iterator': 'x',
      'template': {'type': 'Text', 'content': r'$x.name'},
    }),
    // A grab-bag of data components with MISSING fields.
    app('missing-fields', [
      {'type': 'ListRow', 'title': r'$state.absent'},
      {'type': 'StatCard', 'title': 'X', 'value': r'$state.absent'},
      {'type': 'WeatherCard'},
      {'type': 'Scoreboard', 'data_source': r'$state.absent'},
      {'type': 'Map'},
      {'type': 'Chip', 'label': 'tap', 'action_id': 'noop', 'icon': 'plus'},
      {'type': 'SlotBoard', 'data_source': r'$state.absent'},
      {'type': 'PayButton', 'amount': r'$state.absent'},
    ]),
    // An OPEN modal containing text inputs — regression for the Overlay +
    // missing-Material + reactivity fixes.
    app(
      'open-modal-with-inputs',
      [
        {'type': 'Heading', 'content': 'Body'},
        {
          'type': 'Modal',
          'is_open': r'$local.open',
          'children': [
            {'type': 'Heading', 'content': 'Reserve'},
            {'type': 'TextInput', 'bind': r'$local.name', 'placeholder': 'Name'},
            {'type': 'Button', 'label': 'Go', 'action_id': 'noop'},
          ],
        },
      ],
      state: {},
    )
      ..['local'] = {'open': true},
    // Id-based modal (renderer-owned open state) + opens_modal trigger. Renders
    // closed; exercises the new props without throwing.
    app('id-modal-trigger', [
      {'type': 'Button', 'label': 'Open', 'opens_modal': 'sheet'},
      {
        'type': 'Modal',
        'id': 'sheet',
        'title': 'A Sheet',
        'children': [
          {'type': 'Text', 'content': 'Body'},
          {'type': 'Button', 'label': 'Done', 'closes_modal': 'sheet'},
        ],
      },
    ]),
    // RENDER-PLAN part 4: headings under an intrinsic-size query. WordFit
    // reads its real width everywhere else; inside these strips a
    // LayoutBuilder would assert, so this must render clean.
    app('heading-in-horizontal-strips', [
      {
        'type': 'Flex',
        'direction': 'row',
        'scroll': 'horizontal',
        'children': [
          {'type': 'Heading', 'level': 1, 'content': 'Extraordinarily'},
          {'type': 'EditInline', 'variant': 'display', 'value': 'Supercalifragilistic', 'action_id': 'noop'},
        ],
      },
      {
        'type': 'List',
        'direction': 'horizontal',
        'data_source': r'$state.rows',
        'iterator': 'r',
        'template': {'type': 'Heading', 'level': 2, 'content': r'$r.name'},
      },
    ], state: {
      'rows': [
        {'name': 'Neighbourhood'},
        {'name': 'Friendsgiving'},
      ],
    }),
    // A long word in a narrow column: measured at its real width, not the
    // screen's (drawn in device_look_render_test to look at).
    app('long-word-heading-in-grid', {
      'type': 'Grid',
      'columns': 2,
      'children': [
        {'type': 'Card', 'children': [{'type': 'Heading', 'level': 1, 'content': 'Friendsgiving'}]},
        {'type': 'Card', 'children': [{'type': 'Heading', 'level': 1, 'content': 'Housewarming'}]},
      ],
    }),
    // Deeply nested containers — no stack overflow / null crash.
    app('deep-nest', () {
      dynamic n = {'type': 'Text', 'content': 'deep'};
      for (var i = 0; i < 25; i++) {
        n = {
          'type': 'Card',
          'children': [n]
        };
      }
      return n;
    }()),
  ];
}

void main() {
  // Deterministic network images: return a 1x1 transparent PNG for any request
  // so image widgets never surface a network error into takeException().
  setUpAll(() async {
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDownAll(() => HttpOverrides.global = null);

  group('real templates never throw', () {
    final dir = Directory('$backendSourceRoot/priv/templates');
    final files = dir.existsSync()
        ? (dir.listSync().whereType<File>().where(
            (f) => f.path.endsWith('.json'))).toList()
        : <File>[];

    if (files.isEmpty) {
      test('templates directory found', () {
        fail('No templates found at ${dir.absolute.path} — '
            'run from the autogenesis_frontend/ package root.');
      });
    }

    // RENDER-PLAN part 4: templates carry `vibe`, which the SERVER expands
    // into a theme; until this, every template here drew in default tokens.
    // The fixture is the server's own expansion
    // (autogenesis/scripts/dump_template_themes.exs).
    final themes = (jsonDecode(File('test/support/template_themes.json').readAsStringSync())
            as Map)['templates'] as Map;

    for (final file in files) {
      final slug = file.uri.pathSegments.last.replaceAll('.json', '');
      final decoded = jsonDecode(file.readAsStringSync());
      final ast = (decoded['ast'] as Map?)?.cast<String, dynamic>();
      if (ast == null) continue;
      if (ast['theme'] == null && themes[slug] is Map) {
        ast['theme'] = Map<String, dynamic>.from(themes[slug] as Map);
      }
      final screens = (ast['screens'] as Map?)?.keys.map((e) => '$e').toList() ??
          <String>['ui'];

      testWidgets('$slug renders on every device/screen/role', (tester) async {
        final problems = <String>[];
        for (final screen in screens) {
          for (final vp in _viewports) {
            // Large text runs on EVERY screen (RENDER-PLAN): a page's second
            // screen is read at the same font size as its first.
            for (final owner in const [true, false]) {
              final p = await _renderProblems(
                tester,
                ast,
                vp: vp,
                owner: owner,
                editing: false,
                screen: screen,
              );
              for (final msg in p) {
                problems.add('[$slug · $screen · ${vp.name} · '
                    '${owner ? "owner" : "guest"}] $msg');
              }
            }
          }
        }
        // One owner+editing pass on the initial screen (edit affordances).
        final pe = await _renderProblems(
          tester,
          ast,
          vp: _viewports.first,
          owner: true,
          editing: true,
          screen: screens.first,
        );
        for (final msg in pe) {
          problems.add('[$slug · ${screens.first} · edit-mode] $msg');
        }

        // One dark pass per screen, as a guest on a phone (RENDER-PLAN): the
        // dark palette resolves different tokens, and nothing else draws it.
        for (final screen in screens) {
          final pd = await _renderProblems(
            tester,
            ast,
            vp: _viewports[1],
            owner: false,
            editing: false,
            screen: screen,
            brightness: Brightness.dark,
          );
          for (final msg in pd) {
            problems.add('[$slug · $screen · dark] $msg');
          }
        }

        expect(problems, isEmpty, reason: '\n${problems.join('\n')}');
      });
    }
  });

  group('adversarial ASTs never throw', () {
    for (final ast in _syntheticAsts()) {
      final label = ast['__label'] as String;
      testWidgets('$label renders on every device', (tester) async {
        final problems = <String>[];
        for (final vp in _viewports) {
          for (final owner in const [true, false]) {
            final p = await _renderProblems(
              tester,
              ast,
              vp: vp,
              owner: owner,
              editing: false,
            );
            for (final msg in p) {
              problems.add('[$label · ${vp.name} · '
                  '${owner ? "owner" : "guest"}] $msg');
            }
          }
        }
        expect(problems, isEmpty, reason: '\n${problems.join('\n')}');
      });
    }
  });
}
