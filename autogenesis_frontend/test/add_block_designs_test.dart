// READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026): a palette entry
// that comes in several looks opens a picker in the add sheet, and the look
// the host picks is the template id sent down the insert path. An entry with
// no looks inserts on tap as it always did, and the Mimi action opens its
// customization prompt.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/drag_drop.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/add_block_dock.dart';
import 'package:autogenesis_frontend/widgets/add_block_sheet.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/saved_sections_panel.dart';

import 'support/real_fonts.dart';

const _templates = <Map<String, dynamic>>[
  {
    'id': 'hero',
    'label': 'Big header',
    'icon': 'wallpaper',
    'group': 'Layout',
    'tier': 'instant',
    'designs': [
      {'id': 'hero', 'label': 'Colour banner', 'hint': 'Your title on a block of colour'},
      {'id': 'hero.photo', 'label': 'Photo on top', 'hint': 'A wide photo with the title underneath'},
      {'id': 'hero.type', 'label': 'Just the words', 'hint': 'Big, bold type and nothing else'},
    ],
  },
  {'id': 'text', 'label': 'Text', 'icon': 'notes', 'group': 'Text', 'tier': 'instant'},
  {
    'id': 'seating',
    'label': 'Seating plan',
    'icon': 'event_seat',
    'group': 'Event',
    'tier': 'instant',
    'prompt_stub': 'Add a seating plan ',
  },
];

class _PaletteService extends BuildChannelService {
  _PaletteService() : super(socketClient: SocketClient.guest('palette'), buildId: 1);

  @override
  Future<List<Map<String, dynamic>>> listInsertTemplates() async => [_templates.last];
}

void main() {
  setUpAll(loadRealFonts);

  late List<String> inserted;
  late List<String> mimi;

  Future<void> pump(WidgetTester tester, {double width = 375, double scale = 1.0}) async {
    inserted = [];
    mimi = [];
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AddBlockPalette(
                templates: _templates,
                onInsert: inserted.add,
                onMimi: (t) => mimi.add('${t['id']}'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a part with looks opens the picker, and the pick is what gets inserted', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Big header'));
    await tester.pumpAndSettle();

    // Nothing was inserted by opening the picker.
    expect(inserted, isEmpty);
    // The picker is titled with the part, and names every look.
    expect(find.text('Big header'), findsOneWidget);
    expect(find.text('Colour banner'), findsOneWidget);
    expect(find.text('Photo on top'), findsOneWidget);
    expect(find.text('Just the words'), findsOneWidget);
    expect(find.text('A wide photo with the title underneath'), findsOneWidget);

    await tester.tap(find.text('Photo on top'));
    await tester.pumpAndSettle();
    expect(inserted, ['hero.photo']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Back returns to the catalog without inserting', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Big header'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(inserted, isEmpty);
    expect(find.text('Add to your event'), findsOneWidget);
    expect(find.text('Photo on top'), findsNothing);
  });

  testWidgets('an interactive starter inserts by hand and has a separate Mimi action', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Text'));
    await tester.pumpAndSettle();
    expect(inserted, ['text']);

    await tester.tap(find.text('Seating plan'));
    await tester.pumpAndSettle();
    expect(mimi, isEmpty);
    expect(inserted, ['text', 'seating']);

    await tester.tap(find.byTooltip('Customize Seating plan with Mimi'));
    await tester.pumpAndSettle();
    expect(mimi, ['seating']);
    expect(inserted, ['text', 'seating']);
  });

  testWidgets('the picker fits a device and a large text size without overflow', (tester) async {
    await pump(tester, width: 320, scale: 1.6);
    await tester.tap(find.text('Big header'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the phone dock offers tap, drag, Mimi and saved sections at large text size', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    final tokens = DesignTokens.fromThemeBlock(null, Brightness.dark);
    final svc = _PaletteService();
    addTearDown(svc.dispose);
    inserted = [];
    mimi = [];
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: 1.6,
        maxScaleFactor: 1.6,
        child: Scaffold(body: Builder(builder: (context) => Align(
          alignment: Alignment.bottomCenter,
          child: AddBlockDock(
            tokens: tokens,
            svc: svc,
            onTapInsert: inserted.add,
            onMimi: (t) => mimi.add('${t['id']}'),
            onClose: () {},
            onSavedSections: () => showEventPanel(
              context: context,
              tokens: tokens,
              builder: (_) => SavedSectionsPanel(load: () async => [], install: (_, _, _) async {}),
            ),
          ),
        ))),
      ),
    ));
    await tester.pumpAndSettle();
    final seat = find.text('Seating plan');
    expect(find.ancestor(of: seat, matching: find.byType(LongPressDraggable<PaletteDragPayload>)), findsOneWidget);
    await tester.tap(seat);
    await tester.tap(find.byTooltip('Customize Seating plan with Mimi'));
    expect(inserted, ['seating']);
    expect(mimi, ['seating']);
    await tester.tap(find.byTooltip('Saved sections'));
    await tester.pumpAndSettle();
    expect(find.text('Saved sections'), findsOneWidget);
    expect(find.textContaining('Open More actions'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('malformed looks are dropped, and one look is no picker', () {
    expect(
      AddBlockPalette.designsOf({
        'designs': [
          {'id': 'a', 'label': 'A'},
          {'id': '', 'label': 'No id'},
          {'id': 'b'},
          'junk',
        ],
      }).map((d) => d['id']),
      ['a'],
    );
    expect(AddBlockPalette.designsOf({'designs': 'nope'}), isEmpty);
    expect(AddBlockPalette.designsOf({}), isEmpty);
  });
}
