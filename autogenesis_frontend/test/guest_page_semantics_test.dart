// A SCREEN READER ON THE GUEST PAGE (UX-AUDIT-4 M6).
//
// A blind guest opening an invitation used to find one hidden "Enable
// accessibility" button, and behind it pictures that read as nothing. These
// tests walk the guest page the way a screen reader does — the semantics
// tree, not the pixels — on the smallest width the product supports (320)
// at iOS's largest text (3.1x), and hold the nodes a guest needs to a label:
//
//   * the host's cover picture is spoken as the event's title;
//   * a page Image's words are DERIVED, first answer wins: its alt, its image
//     search query, its list row's title, the words of the section it sits
//     in – and with none of those it is left out (decoration), never
//     announced as a bare "image" (the builder model is taught nothing new);
//   * the drawn artwork (motif, band, ground) is not in the tree at all;
//   * every tap target on the page has a label (Flutter's own guideline);
//   * the photos in the drop are "Photo, <day>. <caption>" with their tap.
//
// A test that only asked "is there a Semantics widget" would pass on a tree
// of empty labels, so each assertion names the exact words.

import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/services/accessibility.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/guest_event_screen.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/media_page.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

const _hero =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 720">'
    '<circle cx="600" cy="360" r="200" fill="accent"/></svg>';
const _background =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 1600">'
    '<rect width="800" height="1600" fill="surface"/></svg>';

const _title = 'Sunday potluck';
const _alt = 'The lake house from the jetty';

Map<String, dynamic> _buildPayload() => {
      'id': 1,
      'title': _title,
      'motif': {
        'id': 'arcs',
        'hero': _hero,
        'background': _background,
      },
      'artwork': {
        'variant': 'band',
        'hero_height': 188,
        'cover_image': 'https://x.test/cover.jpg',
      },
    };

Map<String, dynamic> _ast() => {
      'theme': {'accent': '#E11D74', 'surface': 'warm', 'mode': 'light'},
      'ui': {
        'type': 'Page',
        'children': [
          {'type': 'Heading', 'nid': 'h1', 'level': 1, 'content': _title},
          {'type': 'Text', 'nid': 't1', 'content': 'Bring a dish and a friend.'},
          // A picture that means something: described.
          {
            'type': 'Image',
            'nid': 'i1',
            'src': 'https://x.test/lake.jpg',
            'alt': _alt,
            'aspect': 'wide',
          },
          // No alt: named by the words of the page it sits on (its heading).
          {
            'type': 'Image',
            'nid': 'i2',
            'src': 'https://x.test/texture.jpg',
            'aspect': 'wide',
          },
          {
            'type': 'Button',
            'nid': 'b1',
            'label': 'See the menu',
            'action_id': 'noop',
          },
        ],
      },
      'actions': {
        'noop': {'type': 'navigate', 'to': 'home'},
      },
    };

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('a11y'), buildId: 1) {
    isOwner = false;
    role = 'guest';
  }

  final Map<String, dynamic> _page = _ast();
  final Map<String, dynamic> _buildMap = _buildPayload();

  @override
  Map<String, dynamic>? get ast => _page;

  @override
  Map<String, dynamic>? get build => _buildMap;

  @override
  Map<String, dynamic> get state => const {};

  @override
  String? get appTitle => _title;

  @override
  bool get identityMatters => false;

  /// What opening the chat does in the app: the page hears a change and
  /// rebuilds while the sheet is up.
  void poke() => notifyListeners();
}

/// The device the guest is most likely to have trouble on: the narrowest
/// width we support, at the largest text iOS offers. Text is scaled in
/// `MaterialApp.builder`, never around `home`, so pushed routes scale too.
Widget _app(Widget home, {double scale = 3.1}) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    );

void _device(WidgetTester tester, {double width = 320, double height = 700}) {
  tester.view.physicalSize = Size(width * 2, height * 2);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  FunnelClient.instance.detach();
}

/// Every node in the tree, depth first — what a screen reader's swipe walks.
List<SemanticsNode> _walk(WidgetTester tester) {
  final out = <SemanticsNode>[];
  void visit(SemanticsNode n) {
    out.add(n);
    n.visitChildren((c) {
      visit(c);
      return true;
    });
  }

  visit(tester.binding.renderViews.first.owner!.semanticsOwner!
      .rootSemanticsNode!);
  return out;
}

bool _isImage(SemanticsNode n) =>
    n.getSemanticsData().flagsCollection.isImage;

/// What a screen reader says for a node: its label, or — for an IconButton —
/// its tooltip, which Flutter hands the reader in place of a label.
List<String> _spoken(WidgetTester tester) => [
      for (final n in _walk(tester))
        for (final s in [n.label, n.tooltip])
          if (s.trim().isNotEmpty) s,
    ];

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDownAll(() => HttpOverrides.global = null);

  group('the guest page, read aloud, at 320 and 3.1x', () {
    testWidgets('the pictures say what they are, and only the pictures',
        (tester) async {
      _device(tester);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
          _app(GuestEventScreen(buildId: 1, channelForTest: _Svc())));
      await _settle(tester);
      expect(tester.takeException(), isNull,
          reason: 'the page draws at 320 and 3.1x');

      final images = _walk(tester).where(_isImage).toList();
      final labels = images.map((n) => n.label).toList();

      // In reading order: the cover (the event's title), the described
      // picture (its alt), the undescribed one (the heading it sits under).
      // The drawn motif and the band are decoration and are not here at all.
      expect(labels, [_title, _alt, _title], reason: 'got $labels');
      expect(labels.where((l) => l.trim().isEmpty), isEmpty,
          reason: 'no picture is ever a bare "image"');

      // The reader's order: the cover comes before the words, the words
      // before the described picture.
      final all = _walk(tester).map((n) => n.label).toList();
      final cover = all.indexOf(_title);
      final lake = all.indexOf(_alt);
      expect(cover, greaterThanOrEqualTo(0));
      expect(lake, greaterThan(cover));

      handle.dispose();
    });

    testWidgets('every control has a name', (tester) async {
      _device(tester);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
          _app(GuestEventScreen(buildId: 1, channelForTest: _Svc())));
      await _settle(tester);

      expect(tester.takeException(), isNull,
          reason: 'the bar under the page holds at 320 and 3.1x');
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

      // The controls a guest needs, by the words they hear.
      final spoken = _spoken(tester);
      // Opened from the link, the event is the first screen: there is
      // nothing to go back to, so there is no arrow (walk, Sep 22).
      expect(spoken, isNot(contains('Back')));
      expect(spoken, contains('Chat'));
      expect(spoken, contains('See the menu'));
      expect(spoken, contains('Make your own'));
      // The brand is the "Made with Mimi" link (walk, Sep 22): the bar no
      // longer leads with a sparkled "Mimi" a guest could read as the
      // host's assistant.
      expect(spoken, contains('Made with Mimi'));
      expect(spoken, isNot(contains('Mimi')));
      expect(spoken.where((s) => s.contains('✨')), isEmpty);

      handle.dispose();
    });

    // Walk, Sep 23: with the chat open on top, the page asked "can the
    // navigator pop?" – yes, the chat – and drew an arrow that could pop the
    // event itself once the chat had gone.
    testWidgets('opened from the link, a sheet on top does not bring Back', (tester) async {
      // Wide, where the page keeps its top bar – the arrow showed there.
      _device(tester, width: 1000, height: 800);
      final handle = tester.ensureSemantics();

      final svc = _Svc();
      await tester.pumpWidget(
          _app(GuestEventScreen(buildId: 1, channelForTest: svc)));
      await _settle(tester);

      // The real door: the bar's Chat, which updates the page as it opens.
      await tester.tap(find.byTooltip('Chat'));
      await tester.pump();
      svc.poke();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(BackButton), findsNothing);
      expect(_spoken(tester), isNot(contains('Back')));
      handle.dispose();
    });

    testWidgets('opened from inside the app, the page keeps its Back', (tester) async {
      _device(tester);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(_app(Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => GuestEventScreen(buildId: 1, channelForTest: _Svc()),
            )),
            child: const Text('open'),
          ),
        ),
      )));
      await tester.tap(find.text('open'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(_spoken(tester), contains('Back'));
      handle.dispose();
    });

    testWidgets('the words on the page are readable against it',
        (tester) async {
      // Contrast is measured on the drawn pixels, so this one runs at 1x
      // where the whole page is on screen at once.
      _device(tester, width: 390, height: 844);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(_app(
          GuestEventScreen(buildId: 1, channelForTest: _Svc()),
          scale: 1));
      await _settle(tester);

      // KNOWN, and pinned rather than hidden (Sep 19 2026). The first run of
      // this test found two, neither in this pass's scope:
      //   * "See the menu" – the page's accent (#E11D74) as text on its
      //     tinted surface measures 4.31:1, under WCAG's 4.5. A theme-token
      //     question: the platform picks the ink it draws accent text in.
      //   * "Made with Mimi" – 12px in the Material default grey measures
      //     2.16:1. The colour is #49454F on #FEF7FF (about 9:1), so this is
      //     very likely the guideline sampling a thin 12px glyph's
      //     anti-aliasing; unconfirmed until it is looked at on a device.
      // Any OTHER text that fails fails this test; either of these getting
      // fixed does too, so the list is kept honest.
      //
      // BOTH CLEARED (walk, Sep 23 2026). "See the menu" measures clean once
      // it is scrolled into view – its 4.31 was taken with the guest bar over
      // part of it. "Made with Mimi" is the bar's brand BUTTON now, in the
      // same grey, and measures clean; the 2.16 was the plain 12px Text.
      const known = <String>{};
      // Measured where they are SEEN: a word scrolled under the bar is not
      // measured at all, and would drop out of the list for the wrong reason.
      await tester.ensureVisible(find.text('See the menu'));
      await tester.pump();
      final result = await textContrastGuideline.evaluate(tester);
      final failing = RegExp(r'label: "([^"]*)"')
          .allMatches(result.reason ?? '')
          .map((m) => m.group(1)!)
          .toSet();
      expect(failing, known,
          reason: 'contrast failures changed:\n${result.reason}');

      handle.dispose();
    });
  });

  group("a page picture's words, first answer wins", () {
    /// The labels of every picture a page draws, in reading order.
    Future<List<String>> pictures(
      WidgetTester tester,
      List<Map<String, dynamic>> children, {
      Map<String, dynamic> data = const {},
    }) async {
      await tester.pumpWidget(_app(
        Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: {
                'ui': {'type': 'Page', 'children': children},
              },
              state: {...data, r'$state': data},
              tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
              onAction: (_, _) {},
            ),
          ),
        ),
        scale: 1,
      ));
      await _settle(tester);
      // Rows fade in; a row still at opacity 0 is (rightly) not read yet.
      await tester.pump(const Duration(seconds: 1));
      return _walk(tester).where(_isImage).map((n) => n.label).toList();
    }

    Map<String, dynamic> img([Map<String, dynamic> extra = const {}]) =>
        {'type': 'Image', 'src': 'https://x.test/p.jpg', ...extra};

    testWidgets('1. an explicit alt – the page, or the host – beats everything',
        (tester) async {
      final handle = tester.ensureSemantics();
      expect(
        await pictures(tester, [
          {'type': 'Heading', 'content': 'Menu'},
          img({'alt': 'Ana blowing out the candles', 'query': 'birthday cake'}),
        ]),
        ['Ana blowing out the candles'],
      );
      handle.dispose();
    });

    testWidgets('2. then the image search it was found by', (tester) async {
      final handle = tester.ensureSemantics();
      expect(
        await pictures(tester, [
          {'type': 'Heading', 'content': 'Menu'},
          img({'query': 'sourdough loaf'}),
        ]),
        ['sourdough loaf'],
      );
      handle.dispose();
    });

    testWidgets("3. then the list row's own title", (tester) async {
      final handle = tester.ensureSemantics();
      expect(
        await pictures(
          tester,
          [
            {'type': 'Heading', 'content': 'Who is bringing what'},
            {
              'type': 'List',
              'data_source': r'$state.dishes',
              'template': img({'src': r'$item.photo', 'aspect': 'square'}),
            },
          ],
          data: {
            'dishes': [
              {'id': 'a', 'title': 'Lemon tart', 'photo': 'https://x.test/a.jpg'},
              {'id': 'b', 'name': 'Focaccia', 'photo': 'https://x.test/b.jpg'},
            ],
          },
        ),
        ['Lemon tart', 'Focaccia'],
      );
      handle.dispose();
    });

    testWidgets('4. then the words of the section it sits in',
        (tester) async {
      final handle = tester.ensureSemantics();
      expect(
        await pictures(tester, [
          {
            'type': 'Section',
            'title': 'The venue',
            'children': [
              // Through a Card with no words of its own.
              {
                'type': 'Card',
                'children': [img()],
              },
            ],
          },
          {
            'type': 'Section',
            'children': [
              {'type': 'Text', 'content': 'Parking is behind the barn.'},
              img(),
            ],
          },
        ]),
        ['The venue', 'Parking is behind the barn.'],
      );
      handle.dispose();
    });

    testWidgets('5. with no words anywhere, it is decoration', (tester) async {
      final handle = tester.ensureSemantics();
      expect(await pictures(tester, [img()]), isEmpty,
          reason: 'left out, never a bare "image"');
      handle.dispose();
    });
  });

  group('photos in the drop', () {
    Map<String, dynamic> drop() => {
          'on': true,
          'can_add': true,
          'can_moderate': false,
          'gated': true,
          'items': [
            {
              'id': 'p1',
              'url': 'https://x.test/1.jpg',
              'kind': 'image',
              'caption': 'Cake on the terrace',
              'stamped': '2025-09-13T18:00:00Z',
            },
            {
              'id': 'p2',
              'url': 'https://x.test/2.jpg',
              'kind': 'image',
              'stamped': '2025-09-13T19:00:00Z',
              'mine': true,
              'pending': true,
            },
            {
              'id': 'v1',
              'url': 'https://x.test/3.mp4',
              'kind': 'video',
              'stamped': '2025-09-14T10:00:00Z',
            },
          ],
        };

    testWidgets('each tile is one sentence with its tap', (tester) async {
      _device(tester);
      final handle = tester.ensureSemantics();
      final opened = <int>[];

      await tester.pumpWidget(_app(
        Scaffold(
          body: SingleChildScrollView(
            child: MemoryDrop(
              data: drop(),
              tokens: DesignTokens.fromThemeBlock(const {}, Brightness.light),
              onAdd: () {},
              onRemove: (_) {},
              onOpen: opened.add,
            ),
          ),
        ),
      ));
      await _settle(tester);
      expect(tester.takeException(), isNull);

      final cake = find.bySemanticsLabel(
          'Photo, Saturday 13 September 2025. Cake on the terrace');
      expect(cake, findsOneWidget);
      expect(
        find.bySemanticsLabel(
            'Photo, Saturday 13 September 2025. Waiting for the host'),
        findsOneWidget,
        reason: 'what is drawn on the tile is said with it',
      );
      expect(find.bySemanticsLabel('Video, Sunday 14 September 2025'),
          findsOneWidget);

      // The tap survives the label: a screen reader's double-tap opens it.
      final node = tester.getSemantics(cake);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      tester.semantics.tap(find.semantics.byLabel(
          'Photo, Saturday 13 September 2025. Cake on the terrace'));
      await tester.pump();
      expect(opened, [0]);

      // "Add" alone says nothing heard; the button says what it adds.
      expect(find.bySemanticsLabel('Add photos or videos'), findsOneWidget);

      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });

  group('the viewer', () {
    testWidgets('a photo is named once – the caption is read under it',
        (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(
        const Scaffold(
          body: MediaPage(item: {
            'url': 'https://x.test/1.jpg',
            'kind': 'image',
            'caption': 'Cake on the terrace',
            'stamped': '2025-09-13T18:00:00Z',
          }),
        ),
        scale: 1,
      ));
      await _settle(tester);

      expect(find.bySemanticsLabel('Photo, Saturday 13 September 2025'),
          findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Cake')), findsNothing,
          reason: 'the viewer writes the caption under the picture');
      handle.dispose();
    });

    testWidgets('a clip is named, and its play control stays its own button',
        (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(
        const Scaffold(
          body: MediaPage(item: {
            'url': 'https://x.test/3.mp4',
            'kind': 'video',
            'poster': 'https://x.test/3.jpg',
            'stamped': '2025-09-14T10:00:00Z',
          }),
        ),
        scale: 1,
      ));
      await _settle(tester);

      expect(find.bySemanticsLabel('Video, Sunday 14 September 2025'),
          findsOneWidget);
      final play = tester.getSemantics(find.bySemanticsLabel('Play video'));
      expect(play.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });
  });

  group('the sentence', () {
    final now = DateTime(2025, 12, 1);

    test('what, when, and the caption', () {
      expect(
        mediaSemanticLabel({
          'kind': 'image',
          'caption': ' Cake ',
          'on': '2025-09-13T18:00:00Z',
        }, now: now),
        'Photo, Saturday 13 September. Cake',
      );
    });

    test('a year only when it is not this one', () {
      expect(
        mediaSemanticLabel({'kind': 'video', 'at': '2024-06-01'}, now: now),
        'Video, Saturday 1 June 2024',
      );
    });

    test('no date, no caption: still a word, never nothing', () {
      expect(mediaSemanticLabel(const {}, now: now), 'Photo');
      expect(mediaSemanticLabel({'at': 'last Tuesday'}, now: now), 'Photo');
    });

    test('the caption can be left to the text beside it', () {
      expect(
        mediaSemanticLabel({'caption': 'Cake'}, caption: false, now: now),
        'Photo',
      );
    });

    // Owner, Sep 19 2026: photos show who added them (an avatar that opens
    // their card), so the sentence says it too – and only when the server sent
    // the adder, which is exactly when the avatar is drawn.
    test('a picture says who added it, when the row carries them', () {
      expect(
        mediaSemanticLabel({'by': {'key': '42', 'name': 'Ana'}}, now: now),
        'Photo by Ana',
      );
    });

    test('no adder on the row, no name', () {
      expect(mediaSemanticLabel({'mine': true, 'name': 'Ana'}, now: now), 'Photo');
      expect(mediaSemanticLabel({'by': 42}, now: now), 'Photo');
    });
  });

  test('the layer is only forced on the web', () {
    EventAccessibility.ensureOn();
    expect(EventAccessibility.forced, isFalse,
        reason: 'native platforms answer the device screen reader already');
  });
}
