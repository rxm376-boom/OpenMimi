// Journey 10 (Oct 1 2026) – making a page beautiful by hand.
//
// Pinned here: the event's name (an EditInline drawn as a heading) and the
// small line above it (an Overline) take a size from the block's style sheet,
// in words, as a Text and a Heading already did; the sheet and the toolbar
// call blocks by plain names ("Style title", never "Style edit inline"); the
// line above a title draws at its size; and a block added in edit mode shows
// its starting words, not "Tap to edit".

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pump(
  WidgetTester tester,
  Map<String, dynamic> block, {
  bool editing = true,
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
                    'nid': 's1',
                    'children': [block],
                  },
                ],
              },
            },
          },
          state: {
            r'$state': {'name': "Sofia's 30th", 'line': 'A long candlelit table'},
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

Future<void> _openStyle(WidgetTester tester, String words, String tooltip) async {
  await tester.tap(find.text(words).first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byTooltip(tooltip), findsWidgets, reason: 'the block is selected and named "$tooltip"');
  await tester.tap(find.byTooltip(tooltip).first, warnIfMissed: false);
  await tester.pumpAndSettle();
}

Future<void> _tapChip(WidgetTester tester, String words) async {
  await tester.ensureVisible(find.text(words).last);
  await tester.tap(find.text(words).last);
  await tester.pumpAndSettle();
}

void main() {
  group('the event\'s name', () {
    final title = {'type': 'EditInline', 'nid': 'n1', 'value': r'$state.name', 'variant': 'display'};

    testWidgets('its sheet is "Style title" and offers five sizes in words', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _pump(tester, title, onOp: (op, props) {
        if (op == 'set_style') ops.add(props);
      });
      await _openStyle(tester, "Sofia's 30th", 'Style title');

      expect(find.text('Style title'), findsOneWidget);
      expect(find.text('SIZE'), findsOneWidget);
      for (final words in ['Small', 'Medium', 'Large', 'Extra large', 'Huge']) {
        expect(find.text(words), findsWidgets, reason: words);
      }

      await _tapChip(tester, 'Huge');
      expect(ops.last?['variant'], 'display2');
      await _tapChip(tester, 'Extra large');
      expect(ops.last?['variant'], 'h1');
      expect(tester.takeException(), isNull);
    });

    test('"display" and "heading" – what templates carry – read as Extra large and Large', () {
      expect(titleStepOf('display'), 'h1');
      expect(titleStepOf('heading'), 'h2');
      expect(titleStepOf('h3'), 'h3');
    });

    testWidgets('a template\'s "display" name draws at Extra large, not a section\'s size', (tester) async {
      await _pump(tester, title, editing: false);
      final drawn = (tester.renderObject(find.text("Sofia's 30th")) as RenderParagraph).text.style?.fontSize;
      expect(drawn, _tok.headingStyle('h1').fontSize);
    });

    testWidgets('a plain editable line sizes as text', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _pump(tester, {'type': 'EditInline', 'nid': 'n2', 'value': r'$state.line'}, onOp: (op, props) {
        if (op == 'set_style') ops.add(props);
      });
      await _openStyle(tester, 'A long candlelit table', 'Style text');
      expect(find.text('TEXT SIZE'), findsOneWidget);
      await _tapChip(tester, 'Large');
      expect(ops.last?['size'], 'lg');
    });
  });

  group('the line above it', () {
    final overline = {'type': 'Overline', 'nid': 'o1', 'content': "It's their birthday"};

    testWidgets('takes the four type steps from its sheet', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _pump(tester, overline, onOp: (op, props) {
        if (op == 'set_style') ops.add(props);
      });
      await _openStyle(tester, "IT'S THEIR BIRTHDAY", 'Style small heading');
      expect(find.text('SIZE'), findsOneWidget);
      await _tapChip(tester, 'Extra large');
      expect(ops.last?['size'], 'xl');
    });

    testWidgets('draws at its size, smallest to largest', (tester) async {
      double sizeAt(String? step) => _tok.overlineStyle(step).fontSize!;
      expect(sizeAt(null), _tok.headingStyle('overline').fontSize);
      expect(sizeAt('sm') < sizeAt('md'), isTrue);
      expect(sizeAt('md') < sizeAt('lg'), isTrue);
      expect(sizeAt('lg') < sizeAt('xl'), isTrue);

      await _pump(tester, {...overline, 'size': 'xl'}, editing: false);
      final drawn = (tester.renderObject(find.text("IT'S THEIR BIRTHDAY")) as RenderParagraph).text.style?.fontSize;
      expect(drawn, sizeAt('xl'));
    });
  });

  test('blocks are called by what they are', () {
    expect(blockNameFor({'type': 'EditInline', 'variant': 'display'}), 'Title');
    expect(blockNameFor({'type': 'EditInline'}), 'Text');
    expect(blockNameFor({'type': 'Band', '__masthead': true}), 'Top banner');
    expect(blockNameFor({'type': 'Band'}), 'Banner');
    expect(blockNameFor({'type': 'Heading'}), 'Heading');
  });

  test('a block added in edit mode brings its words; what the event has stays', () {
    final svc = BuildChannelService(socketClient: SocketClient.guest('seeds'), buildId: 1);
    Map<String, dynamic> tree(Map<String, dynamic> state) => {
          'initial_screen': 'home',
          'screens': {
            'home': {'type': 'Page', 'children': const []},
          },
          'state': state,
        };
    svc.adoptDraftTreeForTest(tree({'_c1': 'Hi'}));
    svc.adoptDraftTreeForTest(tree({'_c1': 'Old words', '_c9': 'Headline'}));
    expect(svc.state['_c9'], 'Headline', reason: 'the new block\'s words arrive');
    expect(svc.state['_c1'], 'Hi', reason: 'a key the event already holds is never overwritten');
  });
}
