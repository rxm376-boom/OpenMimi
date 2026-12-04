// THE SEAM BETWEEN THE EVENT PAGE AND THE HOUSE (DESIGN-SYSTEM.md, "The
// event page", Sep 30 2026). An event screen shows the page and the host
// tools side by side; these pin the pieces the two now share – one set of
// status colours, one rule for the accent as ink, one yes/no switch, a
// confirm that is red only when the server says the tap destroys – and the
// card lift that tells a light event's cards from their white frame.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/house_palette.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart';

DesignTokens _tok(String accent, [Brightness b = Brightness.light]) =>
    DesignTokens.fromThemeBlock({'accent': accent}, b);

Future<void> _page(WidgetTester tester, List<Map<String, dynamic>> children, DesignTokens tokens) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'ui': {'type': 'Page', 'children': children},
          },
          state: const {r'$state': <String, dynamic>{}, r'$local': <String, dynamic>{'on': true}},
          tokens: tokens,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  test('the page and the house draw one set of status colours, in both looks', () {
    for (final b in Brightness.values) {
      final t = _tok('#2563EB', b);
      final h = b == Brightness.dark ? HousePalette.darkLook : HousePalette.light;
      expect(t.toneColor('success'), h.good, reason: '$b');
      expect(t.toneColor('warning'), h.headsUp, reason: '$b');
      expect(t.toneColor('danger'), h.danger, reason: '$b');
    }
  });

  // Journey 10 (Oct 1 2026): an accent that doesn't read is moved by
  // lightness until it does – it keeps its hue – rather than turning into the
  // plain text colour, which took the event's colour off every accent word.
  test('the accent is ink as it stands while it reads, else deepened until it does', () {
    final blue = _tok('#2563EB');
    expect(blue.accentReads, isTrue);
    expect(blue.accentInk, blue.accent);

    final butter = _tok('#FDE68A');
    expect(butter.accentReads, isFalse);
    expect(butter.accentInk, isNot(butter.textStrong));
    final hue = HSLColor.fromColor(butter.accent).hue;
    expect((HSLColor.fromColor(butter.accentInk).hue - hue).abs(), lessThan(2), reason: 'the same yellow, deeper');
    expect(HSLColor.fromColor(butter.accentInk).lightness, lessThan(HSLColor.fromColor(butter.accent).lightness));

    for (final t in [blue, butter, _tok('#1E3A8A', Brightness.dark)]) {
      expect(eventPanelInk(t), t.inkOrText(t.accentStrong));
    }

    // A tone as ink: the accent tone is moved like the accent; the status
    // tones always read and are never changed.
    expect(butter.toneInk('accent'), butter.accentInk);
    for (final t in [blue, butter, _tok('#FDE68A', Brightness.dark)]) {
      for (final tone in ['success', 'warning', 'danger']) {
        expect(t.toneInk(tone), t.toneColor(tone), reason: '$tone on ${t.brightness}');
      }
    }
  });

  test('a light event lifts its cards off the white frame; a dark one steps them', () {
    final light = _tok('#2563EB');
    expect(eventPanelCardColor(light), light.surface, reason: 'both white: the step cannot be a colour');
    expect(eventPanelCardDecoration(light).boxShadow, isNotEmpty);
    expect(HousePalette.fromEvent(light).cardShadow, isNotEmpty);

    final dark = _tok('#2563EB', Brightness.dark);
    expect(eventPanelCardColor(dark), isNot(dark.surface));
    expect(eventPanelCardDecoration(dark).boxShadow, isEmpty);
  });

  testWidgets("the page's Toggle is the platform's one switch, in the event's colours", (tester) async {
    final t = _tok('#2563EB');
    await _page(tester, [
      {'type': 'Toggle', 'bind': r'$local.on', 'label': 'Remind me'},
    ], t);
    expect(tester.takeException(), isNull);
    final toggle = tester.widget<MimiToggle>(find.byType(MimiToggle));
    expect(toggle.tokens, same(t));
    final sw = tester.widget<Switch>(find.byType(Switch));
    expect(sw.activeTrackColor, t.accent);
    expect(sw.inactiveTrackColor, t.surfaceInset);
  });

  testWidgets("the page's checkbox and radio wear the platform's one look, and so does every theme", (tester) async {
    final t = _tok('#2563EB');
    await _page(tester, [
      {'type': 'Checkbox', 'bind': r'$local.on', 'label': 'Bringing a dish'},
      {
        'type': 'RadioGroup',
        'bind': r'$local.pick',
        'options': [
          {'value': 'a', 'label': 'Friday'},
        ],
      },
    ], t);
    expect(tester.takeException(), isNull);
    const on = {WidgetState.selected};
    final box = tester.widget<Checkbox>(find.byType(Checkbox));
    expect(box.fillColor!.resolve(on), t.accent);
    expect(box.checkColor, t.onAccent);
    final radio = tester.widget<Radio<String>>(find.byType(Radio<String>));
    expect(radio.fillColor!.resolve({}), t.textFaint);

    for (final theme in [eventPanelTheme(t), houseTheme(HousePalette.light), houseTheme(HousePalette.darkLook)]) {
      expect(theme.checkboxTheme.fillColor, isNotNull);
      expect(theme.radioTheme.fillColor, isNotNull);
    }
    expect(houseTheme(HousePalette.light).checkboxTheme.fillColor!.resolve(on), HousePalette.light.sky);
  });

  testWidgets('a link in a pale accent is drawn in the accent deepened, and keeps its underline', (tester) async {
    final t = _tok('#FDE68A');
    await _page(tester, [
      {'type': 'Link', 'label': 'See the menu', 'action_id': 'go'},
    ], t);
    final style = tester.widget<Text>(find.text('See the menu')).style!;
    expect(style.color, t.accentInk);
    expect(style.color, isNot(t.textStrong));
    expect(style.decoration, TextDecoration.underline);
  });

  testWidgets('a confirm is the accent unless the tree says it destroys', (tester) async {
    final t = _tok('#2563EB');
    Future<Color?> confirmFill(Map<String, dynamic> button) async {
      await _page(tester, [button], t);
      await tester.tap(find.text(button['label'] as String));
      await tester.pumpAndSettle();
      final fill = tester.widget<FilledButton>(find.byType(FilledButton)).style!.backgroundColor!.resolve({});
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      return fill;
    }

    expect(
      await confirmFill({'type': 'Button', 'label': 'Crown it', 'action_id': 'crown', 'confirm': 'Crown the winner?'}),
      t.accent,
    );
    expect(
      await confirmFill({
        'type': 'Button',
        'label': 'Remove it',
        'action_id': 'drop',
        'confirm': {'message': 'Take this off?', 'tone': 'danger'},
      }),
      t.toneColor('danger'),
    );
  });
}
