import 'dart:convert';
import 'package:autogenesis_frontend/config.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';

import 'package:autogenesis_frontend/services/return_to.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/ui/agent_connection_screen.dart';
import 'package:autogenesis_frontend/ui/agent_draft_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/real_fonts.dart';

void main() {
  test(
    'email sign-in resumes a single revision review using only approved local routing fields',
    () async {
      SharedPreferences.setMockInitialValues({});
      final path = AgentReviewReturn.location('12', {
        'revision': '3',
        'surface': 'external',
        'mode': 'going',
        'token': 'ignore',
      });
      expect(
        path.toString(),
        '/agent/drafts/12/preview?revision=3&surface=external&mode=going',
      );
      expect(
        AgentReviewReturn.location('../redirect', {'revision': '3'}),
        isNull,
      );
      await AgentReviewReturn.remember(path!);
      expect(await AgentReviewReturn.take(), path.toString());
      expect(await AgentReviewReturn.take(), isNull);
    },
  );

  test(
    'connection grants use the signed-in or guest identity; only the pairing code leaves Mimi',
    () async {
      final requests = <http.Request>[];
      final access = AssistantAccess(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            switch (request.url.pathSegments.last) {
              'pair' => '{"code":"FROST123","expires_in":600}',
              'disconnect' => '{"ok":true}',
              _ =>
                '{"assistants":[{"client_id":"agent","name":"Pat’s agent","scopes":["events:read"]}]}',
            },
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(access.close);
      final rows = await access.list('account-token');
      expect(rows.single['client_id'], 'agent');
      final pass = await access.pair((
        token: 'guest-token',
        eventId: 42,
        shareToken: 'event-link',
      ));
      expect(pass.code, 'FROST123');
      expect(pass.validFor, const Duration(minutes: 10));
      await access.list('guest-token', eventId: 42);
      await access.disconnect('guest-token', 'agent', eventId: 42);
      expect(requests.first.headers['Authorization'], 'Bearer account-token');
      expect(requests[1].headers['Authorization'], 'Bearer guest-token');
      expect(jsonDecode(requests[1].body), {
        'event_id': 42,
        'share_token': 'event-link',
      });
      expect(requests[2].url.queryParameters['event_id'], '42');
      expect(jsonDecode(requests.last.body), {
        'event_id': 42,
        'client_id': 'agent',
      });
    },
  );

  testWidgets('a visitor can copy the endpoint without signing in', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          copied = call.arguments['text'] as String;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: AgentConnectionScreen()));
    await tester.tap(find.text('Copy setup prompt'));
    await tester.pump();
    expect(copied, contains(Config.mcpUrl));
    expect(copied, contains('during client registration and the first authorization'));
    expect(copied, contains('create_draft, edit_draft and publish_draft'));
    expect(find.text('Setup prompt copied.'), findsOneWidget);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy server address'));
    await tester.pump();
    expect(Uri.parse(copied!).path, '/mcp');
    expect(find.text('Mimi server address copied.'), findsOneWidget);
  });

  testWidgets('guest setup uses the open event’s accent and shows its guest code row', (tester) async {
    final tokens = DesignTokens.fromThemeBlock({'accent': '#874423'}, Brightness.light);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () => showAgentConnection(context, tokens: tokens, guest: (token: 'guest', eventId: 1, shareToken: null)),
      child: const Text('Connect'),
    )))));
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Copy setup prompt'));
    expect(button.style!.backgroundColor!.resolve({}), eventPanelPrimaryStyle(tokens).backgroundColor!.resolve({}));
    expect(find.text('Get guest code'), findsOneWidget);
    expect(find.byType(EventPanelPage), findsOneWidget);
  });

  testWidgets(
    'a revision renders themed sections and can inspect Memories without mounting an event',
    (tester) async {
      await loadRealFonts();
      standInGoogleFonts();
      final draft = {
        'title': 'Neighborhood supper',
        'revision': 4,
        'facts': {'lifecycle': 'dated', 'lifecycle_param': '2027-08-15'},
        'document': {
          'theme': {'accent': '#4F46E5'},
          'initial_screen': 'supper',
          'screens': {
            'supper': {
              'type': 'Page',
              'children': [
                {
                  'type': 'Section',
                  'treatment': 'accent',
                  'title': 'Community table',
                  'children': [
                    {'type': 'Text', 'content': r'$context.event.date'},
                    {'type': 'MemberPicker', 'placeholder': 'Choose a cook'},
                  ],
                },
                {'type': 'Fab', 'label': 'Add pickup', 'action_id': 'add_ride'},
              ],
            },
            'after': {
              'type': 'Page',
              'children': [
                {'type': 'Heading', 'content': 'Supper photos'},
              ],
            },
          },
        },
      };
      await tester.pumpWidget(
        MaterialApp(home: AgentDraftCanvas(draft: draft)),
      );
      await tester.pump();
      expect(find.text('Community table'), findsOneWidget);
      expect(find.text('Choose a cook'), findsOneWidget);
      expect(find.text('Add pickup'), findsOneWidget);
      final fab = tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );
      final ink = fab.foregroundColor!.computeLuminance();
      final fill = fab.backgroundColor!.computeLuminance();
      final contrast = ink > fill
          ? (ink + 0.05) / (fill + 0.05)
          : (fill + 0.05) / (ink + 0.05);
      expect(contrast, greaterThanOrEqualTo(4.5));
      await tester.tap(find.text('Add pickup'), warnIfMissed: false);
      await tester.pump();
      expect(find.text('Community table'), findsOneWidget);
      expect(find.text('2027-08-15'), findsOneWidget);
      final section = tester.getSemantics(find.text('Community table'));
      expect(section.getSemanticsData().headingLevel, 2);
      await tester.tap(find.text('Memories').last);
      await tester.pumpAndSettle();
      expect(find.text('Supper photos'), findsOneWidget);
      expect(find.text('Add pickup'), findsNothing);
      expect(find.text('Community table'), findsNothing);
    },
  );
  for (final mode in ['new', 'going']) {
    testWidgets(
      'the $mode guest sees the projected event, participant and publication gates',
      (tester) async {
        await loadRealFonts();
        standInGoogleFonts();
        final draft = {
          'title': 'Dinner',
          'revision': 8,
          'mode': mode,
          'facts': {'location': 'Hidden host address'},
          'context': {
            'is_host': false,
            'is_owner': false,
            'event': {'location': mode == 'going' ? 'Kitchen' : 'After RSVP'},
          },
          'state': {'invite': 'Public invitation'},
          'rsvp': {
            'mine': mode == 'going' ? {'status': 'going'} : null,
          },
          'document': {
            'initial_screen': 'home',
            'state': {'invite': 'Private host seed'},
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  {'type': 'Text', 'content': r'$context.event.location'},
                  {'type': 'Text', 'content': r'$state.invite'},
                  {
                    'type': 'Text',
                    'content': 'Host settings',
                    'visible_when': r'$context.is_owner',
                  },
                  {
                    'type': 'Text',
                    'content': 'See you there',
                    'visible_when': r'$rsvp.mine.status',
                  },
                ],
              },
            },
          },
        };
        await tester.pumpWidget(
          MaterialApp(home: AgentDraftCanvas(draft: draft)),
        );
        expect(
          find.text(mode == 'going' ? 'Kitchen' : 'After RSVP'),
          findsOneWidget,
        );
        expect(find.text('Public invitation'), findsOneWidget);
        expect(find.text('Private host seed'), findsNothing);
        expect(find.text('Hidden host address'), findsNothing);
        expect(find.text('Host settings'), findsNothing);
        expect(
          find.text('See you there'),
          mode == 'going' ? findsOneWidget : findsNothing,
        );
      },
    );
  }
}
