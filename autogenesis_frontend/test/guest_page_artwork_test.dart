// A SHARED LINK OPENS THE SAME EVENT ITS HOST IS LOOKING AT (Sep 17 2026).
//
// GuestEventScreen - what every share link, every `/<handle>/<event>` and every
// resolved token lands a signed-out visitor on - drew `tokens.backdrop` and
// provided no MotifScope. So the guest got a flat brand-tinted page while the
// host got the composed ground, the hero band and the effect layer, for the one
// same event. Everything needed was already in the payload the guest received;
// it was simply never read.
//
// These tests hold the two screens to ONE answer. The strong one is
// `_composed`: it renders the authed page and the guest page over the same
// build and asserts the artwork each composed is equal, field by field. A test
// that only asked "does the guest draw a MotifScope" would pass on a scope full
// of nulls.

import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/services/user_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/guest_event_screen.dart';
import 'package:autogenesis_frontend/ui/miniapp_screen.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:autogenesis_frontend/widgets/page_artwork.dart';
import 'package:autogenesis_frontend/widgets/page_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

const _hero =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 720">'
    '<circle cx="600" cy="360" r="200" fill="accent"/></svg>';
const _background =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 1600">'
    '<rect width="800" height="1600" fill="surface"/></svg>';
const _effect =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400">'
    '<circle cx="200" cy="200" r="20" fill="accent2"/></svg>';
const _bandSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 720">'
    '<rect width="1200" height="720" fill="accent"/></svg>';
const _groundSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 1600">'
    '<rect width="800" height="1600" fill="accent"/></svg>';

/// The build payload as the serializer sends it, artwork and all. An ART
/// ground, so the band, the motif background and the effect are all in play at
/// once - the loudest case, and the one the guest saw none of.
Map<String, dynamic> _buildPayload({
  Map<String, dynamic>? ground,
  bool withMotif = true,
  String? cover,
}) =>
    {
      'id': 1,
      'title': 'Sunday potluck',
      'motif': withMotif
          ? {
              'id': 'arcs',
              'hero': _hero,
              'background': _background,
              'effect': _effect,
              'motion': {'effect': 'drift', 'seconds': 18},
              'display': {'text': '40th', 'color': '#222222'},
            }
          : null,
      'artwork': {
        'variant': 'band',
        'hero_height': 188,
        if (cover != null) 'cover_image': cover,
      },
      'ground': ground ??
          {'kind': 'art', 'svg': _groundSvg, 'band': _bandSvg, 'treatment': 'art'},
    };

Map<String, dynamic> _ast() => {
      'theme': {'accent': '#E11D74', 'surface': 'warm', 'mode': 'light'},
      'ui': {
        'type': 'Page',
        'children': [
          {'type': 'Heading', 'nid': 'h1', 'content': 'Sunday potluck'},
          {'type': 'Text', 'nid': 't1', 'content': 'Bring a dish and a friend.'},
        ],
      },
    };

class _Svc extends BuildChannelService {
  _Svc({Map<String, dynamic>? build, bool owner = false})
      : _page = _ast(),
        _buildMap = build ?? _buildPayload(),
        super(socketClient: SocketClient.guest('artwork'), buildId: 1) {
    isOwner = owner;
    role = owner ? 'owner' : 'guest';
  }

  final Map<String, dynamic> _page;
  final Map<String, dynamic> _buildMap;

  @override
  Map<String, dynamic>? get ast => _page;

  @override
  Map<String, dynamic>? get build => _buildMap;

  @override
  Map<String, dynamic> get state => const {};

  @override
  String? get appTitle => 'Sunday potluck';

  @override
  bool get identityMatters => false;
}

class _SignedIn extends AuthState {
  @override
  AuthResult? get current =>
      AuthResult(token: 't', userId: 7, email: 'sam@example.com');
}

Widget _guest(BuildChannelService svc) =>
    MaterialApp(home: GuestEventScreen(buildId: 1, channelForTest: svc));

/// The guest page PUSHED over another screen – a host previewing the guest
/// view – so back leads somewhere and the back button is drawn.
Widget _guestPushed(BuildChannelService svc) => MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => GuestEventScreen(buildId: 1, channelForTest: svc),
            )),
            child: const Text('open'),
          ),
        ),
      ),
    );

Widget _authed(BuildChannelService svc, UserChannelService user) =>
    ChangeNotifierProvider<AuthState>.value(
      value: _SignedIn(),
      child: MaterialApp(
        home: MiniappScreen(
          socketClient: SocketClient.guest('artwork'),
          userChannelSvc: user,
          buildId: 1,
          isOwner: false,
          channelForTest: svc,
        ),
      ),
    );

/// Everything one screen decided about the event's artwork, as plain values.
/// Compared between the two screens, so neither can quietly draw less.
Map<String, Object?> _composed(WidgetTester tester) {
  final scope = tester.widget<MotifScope>(find.byType(MotifScope).first);
  final grounds = tester.widgetList<PageGround>(find.byType(PageGround));
  expect(grounds, isNotEmpty, reason: 'the page draws its ground');
  return {
    'hero': scope.hero,
    'motif': scope.motif,
    'display': scope.display,
    'cover': scope.cover,
    'band': scope.band,
    'heroHeight': scope.heroHeight,
    'ground': grounds.first.ground,
    'background': tester
        .widgetList<MotifBackground>(find.byType(MotifBackground))
        .map((w) => w.svg)
        .toList(),
    'effect': tester
        .widgetList<MotifEffect>(find.byType(MotifEffect))
        .map((w) => w.svg)
        .toList(),
  };
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  // Mounting a screen arms the funnel's 10s flush timer; the framework's
  // pending-timer check runs before any tearDown, so cancel it here.
  FunnelClient.instance.detach();
}

void main() {
  setUpAll(() async {
    await loadRealFonts();
  });

  testWidgets('a link guest gets the event artwork at all', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_guest(_Svc()));
    await _settle(tester);

    final scope = tester.widget<MotifScope>(find.byType(MotifScope).first);
    expect(scope.hero, _hero, reason: 'the hero band reaches the renderer');
    expect(scope.band, _bandSvg, reason: 'the art ground brings its band');
    expect(scope.display, isNotNull, reason: "the event's own word is drawn");
    expect(scope.motif, isNotNull);

    final ground =
        tester.widget<PageGround>(find.byType(PageGround).first).ground;
    expect(ground, isNotNull, reason: 'the ground the server chose is drawn');
    expect(ground!['kind'], 'art');

    expect(find.byType(MotifBackground), findsWidgets);
    expect(find.byType(MotifEffect), findsWidgets);
  });

  testWidgets('and composes exactly what the authed page composes',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_guest(_Svc()));
    await _settle(tester);
    final asGuest = _composed(tester);

    await tester.pumpWidget(_authed(_Svc(), FakeUserChannel()));
    await _settle(tester);
    final asHost = _composed(tester);

    expect(asGuest, asHost,
        reason: 'one event, one look - whoever opened the link');
  });

  testWidgets('a photo ground stands the motif texture down on both',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    Map<String, dynamic> photo() => _buildPayload(
          ground: {
            'kind': 'image',
            'url': 'https://x.test/a.jpg',
            'treatment': 'vivid',
            'blur': true,
          },
        );

    await tester.pumpWidget(_guest(_Svc(build: photo())));
    await _settle(tester);
    expect(find.byType(MotifBackground), findsNothing,
        reason: 'two full-bleed grounds stacked is nobody’s intent');
    final asGuest = _composed(tester);

    await tester.pumpWidget(_authed(_Svc(build: photo()), FakeUserChannel()));
    await _settle(tester);
    expect(_composed(tester), asGuest);
  });

  testWidgets('an event with no artwork still draws a page, and no band',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final flat = _buildPayload(withMotif: false)..['ground'] = null;
    await tester.pumpWidget(_guest(_Svc(build: flat)));
    await _settle(tester);

    final scope = tester.widget<MotifScope>(find.byType(MotifScope).first);
    expect(scope.hero, isNull);
    expect(scope.band, isNull);
    expect(tester.widget<PageGround>(find.byType(PageGround).first).ground,
        isNull, reason: 'a flat page is a flat page, not a failure');
    expect(find.text('Sunday potluck'), findsWidgets);
  });

  group('the chrome gets out of the artwork’s way', () {
    testWidgets('an event that opens on art floats a bare back button',
        (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_guestPushed(_Svc()));
      await tester.tap(find.text('open'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(PageChromeButton), findsOneWidget,
          reason: 'the button that stays legible over somebody’s photo');
      expect(find.byType(AppBar), findsNothing,
          reason: 'an opaque bar would cut a flat strip out of the band');

      // The band grew by exactly the inset the chrome floats in, so none of
      // the art it had is spent behind the button.
      final art = tester.widget<PageArtwork>(find.byType(PageArtwork));
      final scope = tester.widget<MotifScope>(find.byType(MotifScope).first);
      expect(art.heroInset, greaterThan(0));
      expect(scope.heroHeight, 188 + art.heroInset);
    });

    // Walk, Sep 22: opened from the link, the event is the first screen and
    // "back" only replaced it with the marketing page – so no arrow at all,
    // and still no flat bar over the art.
    testWidgets('opened from the link, the art has no chrome over it at all',
        (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_guest(_Svc()));
      await _settle(tester);

      expect(find.byType(PageChromeButton), findsNothing);
      expect(find.byType(AppBar), findsNothing);
    });

    testWidgets('an event with no artwork keeps its bar', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      final flat = _buildPayload(withMotif: false)..['ground'] = null;
      await tester.pumpWidget(_guest(_Svc(build: flat)));
      await _settle(tester);

      final art = tester.widget<PageArtwork>(find.byType(PageArtwork));
      expect(art.heroInset, 0,
          reason: 'nothing to run under the status bar');
    });
  });
}
