import 'dart:convert';

import 'package:autogenesis_frontend/ui/agent_draft_preview.dart';
import 'package:autogenesis_frontend/ui/blank_event_form.dart';
import 'package:autogenesis_frontend/widgets/publish_page_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('a host can name an event and submit without an agent', (
    tester,
  ) async {
    String? title;
    await tester.pumpWidget(
      MaterialApp(
        home: BlankEventForm(
          onCreate: (name) async {
            title = name;
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '  Eastside supper  ');
    await tester.pump();
    await tester.tap(find.text('Create event'));
    await tester.pumpAndSettle();
    expect(title, 'Eastside supper');
  });

  testWidgets('a manual creation error keeps the title available for retry', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: BlankEventForm(
          onCreate: (name) async {
            expect(name, 'Sunday supper');
            if (++attempts == 1) throw Exception('Could not reach Mimi.');
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Sunday supper');
    await tester.pump();
    await tester.tap(find.text('Create event'));
    await tester.pumpAndSettle();
    expect(find.text('Could not reach Mimi.'), findsOneWidget);
    expect(find.text('Sunday supper'), findsOneWidget);
    await tester.tap(find.text('Create event'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
  });

  testWidgets(
    'the host can recover a stale preview without contacting an agent',
    (tester) async {
      var reviewedCurrent = false;
      Future<http.Response> server(http.Request req) async {
        expect(req.headers['authorization'], 'Bearer session');
        if (req.method == 'POST') {
          expect(req.url.pathSegments.last, 'get_draft');
          final args = jsonDecode(req.body)['arguments'];
          expect(args, {'draft_id': 8, 'view': 'outline', 'limit': 1});
          return http.Response('{"revision":3}', 200);
        }
        if (req.url.queryParameters['revision'] == '2')
          return http.Response('{}', 409);
        expect(req.url.queryParameters['revision'], '3');
        reviewedCurrent = true;
        return http.Response(
          jsonEncode({
            'revision': 3,
            'read_only': true,
            'mode': 'host',
            'title': 'Latest event',
            'document': {
              'initial_screen': 'home',
              'screens': {
                'home': {'type': 'Text', 'text': 'Ready'},
              },
            },
          }),
          200,
        );
      }

      await http.runWithClient(() async {
        await tester.pumpWidget(
          const MaterialApp(
            home: AgentDraftPreview(id: '8', revision: '2', token: 'session'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review latest revision'));
        await tester.pumpAndSettle();
        expect(reviewedCurrent, true);
        expect(find.text('Latest event'), findsOneWidget);
        expect(find.text('Publish changes'), findsOneWidget);
        expect(find.text('Edit page definition'), findsNothing);
      }, () => MockClient(server));
    },
  );

  testWidgets(
    'a host confirms the exact impact before publishing a reviewed draft',
    (tester) async {
      final operations = <String>[];
      int? eventId;
      Future<http.Response> server(http.Request req) async {
        expect(req.headers['authorization'], 'Bearer session');
        final args = jsonDecode(req.body)['arguments'];
        final name = req.url.pathSegments.last;
        operations.add(name);
        final result = switch (name) {
          'validate_draft' => {
            'valid': true,
            'title': 'Supper',
            'revision': 2,
            'diagnostics': [],
            'impacts': [
              {
                'id': 'stored',
                'source': 'old_signups',
                'records': 2,
                'surface': 'internal',
              },
            ],
          },
          'publish_draft' => {'event_id': 14},
          _ => throw StateError(name),
        };
        if (name == 'publish_draft') {
          expect(args['base_revision'], 2);
          expect(args['confirmed_impacts'], ['stored']);
        }
        return http.Response(jsonEncode(result), 200);
      }

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PublishPageButton(
                token: 'session',
                id: 8,
                revision: 2,
                onPublished: (id) => eventId = id,
              ),
            ),
          ),
        );
        await tester.ensureVisible(find.text('Publish changes'));
        await tester.tap(find.text('Publish changes'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Publish'),
              )
              .onPressed,
          isNull,
        );
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Publish'));
        await tester.pumpAndSettle();
        expect(operations, ['validate_draft', 'publish_draft']);
        expect(eventId, 14);
      }, () => MockClient(server));
    },
  );
}
