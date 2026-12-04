// A SECTION'S TITLE SIZE (owner, Sep 30 2026). A section's title was drawn at
// h3 with no way to change it – the step down that keeps the page title the
// only big heading was a lock rather than a default. Pinned: "title_size"
// moves it a step either way, absent stays h3, the style sheet offers it in
// words on a titled section only, and the Text and Heading size rows read in
// the same words (a Heading's "H1–H4" said nothing, and H1 is the biggest).

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pump(
  WidgetTester tester, {
  String? titleSize,
  String snapsTitle = 'Movie Snaps',
  bool editing = true,
  List<Map<String, dynamic>> extra = const [],
  void Function(String op, Map<String, dynamic>? props)? onOp,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1600);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  {
                    'type': 'Section',
                    'nid': 'room',
                    'title': 'The room',
                    if (titleSize != null) 'title_size': titleSize,
                    'children': [
                      {'type': 'Text', 'nid': 't1', 'content': 'Everyone who came'},
                      ...extra,
                    ],
                  },
                  {
                    'type': 'Section',
                    'nid': 'snaps',
                    'title': snapsTitle,
                    'children': [
                      {'type': 'Image', 'nid': 'i1', 'src': 'https://x.test/a.png', 'aspect': 'wide'},
                    ],
                  },
                ],
              },
            },
          },
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'tester',
              'is_owner': true,
              'is_host': true,
              'event': {'phase': 'before', 'lifecycle': 'dated'},
            },
          },
          tokens: _tok,
          editing: editing,
          onAction: (_, _) {},
          onNodeOp: (op, _, _, [props]) => onOp?.call(op, props),
        ),
      ),
    ),
  ));
  await tester.pump();
}

double? _size(WidgetTester tester, String words) =>
    (tester.renderObject(find.text(words).first) as RenderParagraph).text.style?.fontSize;

Future<void> _styleSnapsSection(WidgetTester tester) async {
  await tester.tap(find.byType(CachedNetworkImage).first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byTooltip('Style picture'), findsWidgets, reason: 'the picture is selected first');
  await tester.tap(find.text('Section').first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.byTooltip('Style section').first);
  await tester.pumpAndSettle();
}

void main() {
  group('the renderer', () {
    testWidgets('absent is h3, one step below the page title', (tester) async {
      await _pump(tester, editing: false);
      expect(_size(tester, 'The room'), _tok.headingStyle('h3').fontSize);
    });

    for (final (step, role) in [('sm', 'h4'), ('md', 'h3'), ('lg', 'h2'), ('xl', 'h1')]) {
      testWidgets('"$step" draws the title at $role', (tester) async {
        await _pump(tester, titleSize: step, editing: false);
        expect(_size(tester, 'The room'), _tok.headingStyle(role).fontSize);
      });
    }

    testWidgets('mirror: a value it does not know is the default, not a crash', (tester) async {
      await _pump(tester, titleSize: 'huge', editing: false);
      expect(_size(tester, 'The room'), _tok.headingStyle('h3').fontSize);
      expect(tester.takeException(), isNull);
    });
  });

  group('the style sheet', () {
    testWidgets('a titled section offers TITLE SIZE in words, and each tap writes it', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _pump(tester, onOp: (op, props) {
        if (op == 'set_style') ops.add(props);
      });
      await _styleSnapsSection(tester);

      expect(find.text('TITLE SIZE'), findsOneWidget);
      for (final words in ['Small', 'Medium', 'Large', 'Extra large']) {
        expect(find.text(words), findsOneWidget, reason: words);
      }
      // (Other rows keep their own "Default" chip; this one has none.)
      for (final token in ['sm', 'md', 'lg', 'xl']) {
        expect(find.text(token), findsNothing, reason: token);
      }

      await tester.ensureVisible(find.text('Large'));
      await tester.tap(find.text('Large'));
      await tester.pumpAndSettle();
      expect(ops.last?['title_size'], 'lg');

      // Medium is the default: tapping it clears the prop.
      await tester.tap(find.text('Medium'));
      await tester.pumpAndSettle();
      expect(ops.last?['title_size'], '');
      expect(tester.takeException(), isNull);
    });

    testWidgets('mirror: a section with no title has no title to size', (tester) async {
      await _pump(tester, snapsTitle: '');
      await _styleSnapsSection(tester);
      expect(find.text('SPACING'), findsOneWidget, reason: 'the sheet opened');
      expect(find.text('TITLE SIZE'), findsNothing);
    });

    testWidgets('a Heading\'s size is in the same words, biggest last', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _pump(
        tester,
        extra: const [
          {'type': 'Heading', 'nid': 'h1', 'content': 'Welcome in', 'level': 2},
        ],
        onOp: (op, props) {
          if (op == 'set_style') ops.add(props);
        },
      );
      await tester.tap(find.text('Welcome in'), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Style heading').first, warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('HEADING SIZE'), findsOneWidget);
      for (final gone in ['H1', 'H2', 'H3', 'H4']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      await tester.ensureVisible(find.text('Extra large'));
      await tester.tap(find.text('Extra large'));
      await tester.pumpAndSettle();
      expect(ops.last?['level'], '1');

      // Large is a Heading's default (level 2): tapping it clears the level.
      await tester.tap(find.text('Large'));
      await tester.pumpAndSettle();
      expect(ops.last?['level'], '');
    });
  });
}
