// CREATE-PLAN §16 — THE PICTURE PICKER, the app half. Drawn in real fonts at
// 390 wide, at iOS's 3.1x and at a desktop width, failing on any exception or
// overflow. It pins: the grid opens on the event's first word (the provider's
// page only when the event has none – the walk, Sep 23 2026); the
// event's own chips search; GIFs carries GIPHY's mark; a tap sends the signed
// id (never a URL) and closes as picked; Upload hands back to the caller; a
// failed search says why and offers Try again.
//
// RENDER-AND-LOOK: `RENDER=1 flutter test test/picture_picker_test.dart
// --update-goldens` draws test/goldens/picture_picker_*.png.

import 'dart:io';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/picture_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

class _Device {
  const _Device(this.name, this.size, this.textScale);
  final String name;
  final Size size;
  final double textScale;
}

const _devices = [
  _Device('device', Size(390, 844), 1.0),
  _Device('device-a11y-largest', Size(390, 844), 3.1),
  _Device('desktop', Size(1280, 900), 1.0),
];

/// The two picker calls and the cover write, recorded exactly as the real
/// methods are called.
class _PickerSvc extends BuildChannelService {
  _PickerSvc() : super(socketClient: SocketClient.guest('picker'), buildId: 11);

  final searches = <String>[];
  final picks = <String>[];
  String? failWith;
  List<String> moods = const ['potluck', 'dinner party', 'cozy'];

  @override
  Future<List<String>> pictureMoods() async => moods;

  @override
  Future<({List<Map<String, dynamic>> results, bool more, String? error})> searchPictures({
    required String tab,
    String query = '',
    int page = 0,
  }) async {
    searches.add('$tab|$query|$page');
    if (failWith != null) return (results: const <Map<String, dynamic>>[], more: false, error: failWith);
    if (tab != 'photos' && tab != 'gifs' && query.isEmpty) {
      return (results: const <Map<String, dynamic>>[], more: false, error: null);
    }
    return (
      results: [
        for (var i = 0; i < 8; i++)
          {
            'id': 'signed-$tab-$page-$i',
            'thumb': 'https://example.test/$tab/$i.jpg',
            'credit': tab == 'photos' ? 'Photographer $i' : '',
            'provider': tab == 'photos' ? 'pexels' : (tab == 'gifs' ? 'giphy' : 'catalog'),
          },
      ],
      more: page == 0,
      error: null,
    );
  }

  @override
  Future<String?> setCoverImage({String? url, String? query, String? kind, String? pick}) async {
    picks.add('url=$url pick=$pick');
    return null;
  }
}

Future<List<String>> _pump(WidgetTester tester, _Device d, Widget home) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = d.size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(d.textScale)),
        child: nav!,
      ),
      home: home,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _drain(tester);
}

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

/// The funnel's flush timer outlives a test unless it is detached first.
Future<void> _done(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  FunnelClient.instance.detach();
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// A button that opens the picker the way the artwork section does, and shows
/// what it ended with.
class _Opener extends StatefulWidget {
  const _Opener(this.svc);
  final _PickerSvc svc;
  @override
  State<_Opener> createState() => _OpenerState();
}

class _OpenerState extends State<_Opener> {
  String _ended = 'open';
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('ended: $_ended'),
              TextButton(
                onPressed: () async {
                  final r = await showPicturePicker(context, svc: widget.svc, door: 'test');
                  setState(() => _ended = '$r');
                },
                child: const Text('Find a picture'),
              ),
            ],
          ),
        ),
      );
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  for (final d in _devices) {
    testWidgets('picture picker · opens on photos, chips search, GIFs carry the mark · ${d.name}', (tester) async {
      final svc = _PickerSvc();
      final p = await _pump(tester, d, PicturePicker(svc: svc));
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.text('Find a picture'), findsOneWidget);
      // In words, or – where the toolbar is crowded (the largest text) – as
      // its icon, named "Upload" (WALK-LOG journey 6).
      expect(
        find.byWidgetPredicate((w) => (w is Text && w.data == 'Upload') || (w is Tooltip && w.message == 'Upload')),
        findsOneWidget,
      );
      expect(svc.searches.first, 'photos|potluck|0', reason: "the grid opens on the event's own first word");
      expect(find.text('Photographer 0'), findsOneWidget, reason: 'the photographer is credited on their photo');
      if (Platform.environment['RENDER'] == '1') {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/picture_picker_${d.name}.png'));
      }

      await _tap(tester, find.text('dinner party'));
      expect(svc.searches.last, 'photos|dinner party|0');

      await _tap(tester, find.text('GIFs'));
      expect(svc.searches.last, 'gifs|dinner party|0');
      expect(find.text('Powered by GIPHY'), findsOneWidget);

      // The grid builds lazily: scroll to its end before looking for the link.
      await tester.dragUntilVisible(find.text('Show more'), find.byType(CustomScrollView), const Offset(0, -300));
      await _tap(tester, find.text('Show more'));
      expect(svc.searches.last, 'gifs|dinner party|1');

      await _tap(tester, find.text('Named'));
      expect(find.text('Album'), findsOneWidget);
      expect(_drain(tester), isEmpty);
      await _done(tester);
    });
  }

  testWidgets('picture picker · an event with no words opens on the curated page, never blank', (tester) async {
    final svc = _PickerSvc()..moods = const [];
    final p = await _pump(tester, _devices.first, PicturePicker(svc: svc));
    expect(p, isEmpty, reason: p.join('\n'));
    expect(svc.searches.single, 'photos||0');
    expect(find.text('Photographer 0'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('picture picker · a tap sends the signed id and closes as picked', (tester) async {
    final svc = _PickerSvc();
    await _pump(tester, _devices.first, _Opener(svc));
    await _tap(tester, find.text('Find a picture'));
    await tester.pump(const Duration(milliseconds: 300));
    await _tap(tester, find.text('Photographer 2'));
    expect(svc.picks, ['url=null pick=signed-photos-0-2']);
    expect(find.text('ended: PicturePickerResult.picked'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('picture picker · Upload hands back to the caller', (tester) async {
    final svc = _PickerSvc();
    await _pump(tester, _devices.first, _Opener(svc));
    await _tap(tester, find.text('Find a picture'));
    await tester.pump(const Duration(milliseconds: 300));
    // A device's top row is icons only (owner, Sep 27 2026): Upload is its
    // icon, named by its tooltip.
    await _tap(tester, find.byTooltip('Upload'));
    expect(svc.picks, isEmpty);
    expect(find.text('ended: PicturePickerResult.upload'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('picture picker · a failed search says why and offers Try again', (tester) async {
    final svc = _PickerSvc()..failWith = 'That is a lot of searching – give it a few minutes.';
    await _pump(tester, _devices.first, PicturePicker(svc: svc));
    expect(find.text('That is a lot of searching – give it a few minutes.'), findsOneWidget);
    svc.failWith = null;
    await _tap(tester, find.text('Try again'));
    expect(find.text('Photographer 0'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('picture picker · a named thing asks for its name first', (tester) async {
    final svc = _PickerSvc();
    await _pump(tester, _devices.first, PicturePicker(svc: svc));
    await _tap(tester, find.text('Named'));
    expect(find.textContaining('Type the name and pick what it is'), findsOneWidget);
    await _done(tester);
  });
}
