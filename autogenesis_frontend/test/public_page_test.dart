// THE PUBLIC PAGE, THE APP HALF (PUBLIC-PAGE-PLAN, Sep 18 2026).
//
// Drawn in real fonts at 390 wide at 1x and at iOS's 3.1x. Each test fails on
// any exception or overflow and proves it reached its state by finding that
// state's own words.
//
//   * "Your public page" in Profile settings: the switch (Sep 27 2026 – off
//     until the host turns it on), then the link, the events on it, and the
//     door to the website embed; off, only the switch and what it is for.
//   * The website sheet: the code, Copy / Send, and a builder's steps.

import 'dart:io';

import 'package:autogenesis_frontend/ui/public_page_customize_screen.dart';
import 'package:autogenesis_frontend/widgets/public_page_card.dart';
import 'package:autogenesis_frontend/widgets/website_embed_sheet.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart' show MimiToggle;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

const _scales = [1.0, 3.1];

const _code = '<iframe src="https://api.mimi.example/embed/host/joesdiner" title="Events by Joe\'s Diner" '
    'loading="lazy" style="width:100%;max-width:960px;min-height:480px;border:0;display:block;margin:0 auto" '
    'data-mimi-embed></iframe><script async src="https://api.mimi.example/embed.js"></script>';

Future<List<String>> _pump(WidgetTester tester, Widget home, double scale) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: home,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _errors(tester);
}

List<String> _errors(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });

  for (final scale in _scales) {
    testWidgets('your public page · ${scale}x', (tester) async {
      final svc = FakeUserChannel()
        ..publicPageReply = {
          'has_page': true,
          'handle': 'joesdiner',
          'url': 'https://mimi.example/joesdiner',
          'embed_code': _code,
          'embed_preview': 'https://api.mimi.example/embed/host/joesdiner',
          'events': [
            {'id': 1, 'title': 'Trivia night – every Thursday, with prizes for the winning table', 'icon': '🧠'},
            {'id': 2, 'title': 'Wine tasting', 'icon': ''},
          ],
        };

      final p = await _pump(tester, Scaffold(body: SingleChildScrollView(child: PublicPageCard(svc: svc))), scale);
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.text('Your public page'), findsOneWidget);
      expect(find.text('mimi.example/joesdiner'), findsOneWidget);
      expect(find.textContaining('2 events on it'), findsOneWidget);
      expect(find.textContaining('Trivia night'), findsOneWidget);
      expect(find.text('Put your events on your website'), findsOneWidget);

      // The door opens the website sheet with the all-events code.
      await tester.ensureVisible(find.text('Put your events on your website'));
      await tester.tap(find.text('Put your events on your website'));
      await tester.pumpAndSettle();
      final e = _errors(tester);
      expect(e, isEmpty, reason: e.join('\n'));
      expect(find.text('Your events on your website'), findsOneWidget);
      expect(find.textContaining('updates itself whenever you add an event'), findsOneWidget);
      expect(find.text(_code), findsOneWidget);
    });

    testWidgets('switching the page off keeps everything, and Undo puts it back · ${scale}x', (tester) async {
      final svc = FakeUserChannel()
        ..publicPageReply = {
          'has_page': true,
          'url': 'https://mimi.example/joesdiner',
          'embed_code': _code,
          'events': [
            {'id': 1, 'title': 'Trivia night', 'icon': '🧠'},
          ],
        };

      final p = await _pump(tester, Scaffold(body: SingleChildScrollView(child: PublicPageCard(svc: svc))), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      final sw = find.byKey(const ValueKey('public-page-switch'));
      expect(tester.widget<MimiToggle>(sw).value, isTrue);

      await tester.tap(sw);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(svc.publicPageCalls.last, {'enabled': false});
      expect(tester.widget<MimiToggle>(sw).value, isFalse);
      expect(find.text('mimi.example/joesdiner'), findsNothing);
      expect(find.text('Put your events on your website'), findsNothing);
      expect(find.text('Your public page is off – everything on it is kept.'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(svc.publicPageCalls.last, {'enabled': true});
      expect(tester.widget<MimiToggle>(sw).value, isTrue);
      expect(find.text('mimi.example/joesdiner'), findsOneWidget);
      expect(find.textContaining('1 event on it'), findsOneWidget);

      // The capped snackbar keeps its own clock; let it run out.
      await tester.pump(const Duration(seconds: 6));
      final e = _errors(tester);
      expect(e, isEmpty, reason: e.join('\n'));
    });

    testWidgets('customize: every change is one save · ${scale}x', (tester) async {
      final page = {
        'has_page': true,
        'url': 'https://mimi.example/joesdiner',
        'embed_preview': 'https://api.mimi.example/embed/host/joesdiner',
        'events': [
          {'id': 7, 'title': 'Trivia night', 'icon': '', 'pinned': true},
          {'id': 8, 'title': 'Wine tasting with the vineyard down the road', 'icon': '', 'pinned': false},
        ],
        'settings': {
          'theme': <String, dynamic>{},
          'words': <String, dynamic>{},
          'layout': {'style': 'cards', 'pictures': true, 'count': null, 'background': 'card', 'memories': true},
          'pins': [7],
        },
        'word_defaults': {'tagline': '', 'events_title': 'Coming up', 'memories_title': 'Memories', 'button': 'RSVP', 'empty': 'Nothing coming up right now.'},
      };
      final svc = FakeUserChannel()..publicPageReply = page;

      final p = await _pump(tester, PublicPageCustomizeScreen(svc: svc, page: page, showPreview: false), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      // The screen is a lazy list: scroll each section in before touching it.
      final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
      Future<void> reach(Finder f) async {
        // From the top every time, so a section above the last one is found.
        await tester.drag(list, const Offset(0, 5000));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(f, 200, scrollable: list);
        await tester.pump();
      }

      for (final t in ['Preview', 'Look', 'Words', 'Order', 'Layout']) {
        await reach(find.text(t));
        expect(find.text(t), findsWidgets, reason: t);
      }
      await tester.drag(list, const Offset(0, 5000));
      await tester.pumpAndSettle();

      // Pin the second event.
      final pin = find.byTooltip('Pin to the top');
      await reach(pin);
      await tester.tap(pin);
      await tester.pump();
      expect(svc.publicPageCalls.last, {
        'pin': {'id': 8, 'on': true}
      });

      // A colour is a partial theme.
      // One row that opens the looks (UX-AUDIT-13 X2).
      await reach(find.byKey(const ValueKey('public-start-look')));
      await tester.tap(find.byKey(const ValueKey('public-start-look')));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Mimi's look").last);
      await tester.pumpAndSettle();
      expect(svc.publicPageCalls.last, {'theme': 'mimi'});

      // The list layout.
      await reach(find.text('List'));
      await tester.tap(find.text('List'));
      await tester.pump();
      expect(svc.publicPageCalls.last, {
        'layout': {'style': 'list'}
      });

      // A word saves once the host stops typing.
      final button = find.widgetWithText(TextField, 'The button');
      await reach(button);
      await tester.enterText(button, 'Book a table');
      await tester.pump(const Duration(milliseconds: 800));
      expect(svc.publicPageCalls.last, {
        'words': {'button': 'Book a table'}
      });

      final e = _errors(tester);
      expect(e, isEmpty, reason: e.join('\n'));
    });

    // Off is where every host starts (Sep 27 2026): the switch and what the
    // page is for, nothing else – and switching it on is the whole setup.
    testWidgets('off: the switch and who it is for; on, the link · ${scale}x', (tester) async {
      final svc = FakeUserChannel()..publicPageReply = {'has_page': false, 'url': '', 'events': []};
      final p = await _pump(tester, Scaffold(body: SingleChildScrollView(child: PublicPageCard(svc: svc))), scale);
      expect(p, isEmpty, reason: p.join('\n'));

      final sw = find.byKey(const ValueKey('public-page-switch'));
      expect(tester.widget<MimiToggle>(sw).value, isFalse);
      expect(find.textContaining('For businesses and clubs'), findsOneWidget);
      expect(find.textContaining('your profile inside Mimi stays as it is'), findsOneWidget);
      expect(find.text('Put your events on your website'), findsNothing);
      expect(find.text('Customize'), findsNothing);

      await tester.tap(sw);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(svc.publicPageCalls.last, {'enabled': true});
      expect(find.text('mimi.example/joesdiner'), findsOneWidget);
      expect(find.textContaining('Nothing on it yet'), findsOneWidget);
      // Switching ON offers no Undo – there is nothing a slip could break.
      expect(find.text('Undo'), findsNothing);

      final e = _errors(tester);
      expect(e, isEmpty, reason: e.join('\n'));
    });

    testWidgets('the website sheet, one event, a builder picked · ${scale}x', (tester) async {
      final p = await _pump(
        tester,
        const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: WebsiteEmbedBody(kind: 'one', code: _code, public: false),
          ),
        ),
        scale,
      );
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.textContaining('a series always shows its next round'), findsOneWidget);
      expect(find.textContaining("the website will say it isn't public"), findsOneWidget);
      expect(find.text('Copy code'), findsOneWidget);
      expect(find.text('Send to whoever runs my website'), findsOneWidget);

      // The builder is one value row that opens the list (UX-AUDIT-13 X2).
      Future<void> pick(String id) async {
        await tester.ensureVisible(find.byKey(const ValueKey('embed-builder')));
        await tester.tap(find.byKey(const ValueKey('embed-builder')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(ValueKey('embed-builder-$id')));
        await tester.tap(find.byKey(ValueKey('embed-builder-$id')));
        await tester.pumpAndSettle();
      }

      await pick('wix');
      final e = _errors(tester);
      expect(e, isEmpty, reason: e.join('\n'));
      expect(find.text('In the Editor, click Add (+), then Embed, then HTML iframe.'), findsOneWidget);
      expect(find.textContaining('add a link to the event instead'), findsOneWidget);

      // A builder whose cheapest plan refuses code says which plan it needs.
      await pick('squarespace');
      expect(find.textContaining('Needs the Core plan or higher'), findsOneWidget);
    });
  }
}
