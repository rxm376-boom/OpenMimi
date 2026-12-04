import 'package:autogenesis_frontend/ui/agent_connection_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final status in [401, 403, 500]) {
    test(
      'status $status never issues a guest code or succeeds at disconnect',
      () async {
        final access = AssistantAccess(
          client: MockClient(
            (_) async => http.Response(
              '{"ok":true,"code":"EXPIRED","expires_in":600,"assistants":[]}',
              status,
            ),
          ),
        );
        addTearDown(access.close);
        await expectLater(
          access.pair((token: 'expired', eventId: 1, shareToken: 'link')),
          throwsFormatException,
        );
        await expectLater(access.list('expired'), throwsFormatException);
        await expectLater(
          access.disconnect('expired', 'client'),
          throwsFormatException,
        );
      },
    );
  }
  test(
    'a successful response without an affirmative revocation is an error',
    () async {
      final access = AssistantAccess(
        client: MockClient((_) async => http.Response('{"ok":false}', 200)),
      );
      addTearDown(access.close);
      await expectLater(
        access.disconnect('account', 'client'),
        throwsFormatException,
      );
    },
  );

  test('a malformed pair response never goes to a guest', () async {
    final access = AssistantAccess(
      client: MockClient(
        (_) async => http.Response('{"access_token":"private"}', 200),
      ),
    );
    addTearDown(access.close);
    await expectLater(
      access.pair((token: 'registered', eventId: 1, shareToken: null)),
      throwsFormatException,
    );
  });
}
