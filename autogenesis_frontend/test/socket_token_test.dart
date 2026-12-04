import 'dart:convert';

import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// fetchSocketToken's outcomes. The one that matters: a failed fetch must NOT
// come back as null, because null is what makes the caller send the 180-day
// session token in the websocket URL.
void main() {
  Future<String?> fetchWith(MockClient client) =>
      http.runWithClient(() => AuthService().fetchSocketToken('session-token'), () => client);

  test('200 with a token returns the handshake token', () async {
    final client = MockClient((_) async => http.Response(jsonEncode({'socket_token': 'hs'}), 200));
    expect(await fetchWith(client), 'hs');
  });

  test('404 (server without the endpoint) returns null – the only session-token fallback', () async {
    final client = MockClient((_) async => http.Response('', 404));
    expect(await fetchWith(client), isNull);
  });

  test('401 and 403 are a revoked session', () async {
    for (final code in [401, 403]) {
      final client = MockClient((_) async => http.Response('', code));
      await expectLater(fetchWith(client), throwsA(isA<SessionRevokedException>()));
    }
  });

  test('an unreachable server is unavailable, never a fallback', () async {
    final client = MockClient((_) async => throw http.ClientException('Failed to fetch'));
    await expectLater(fetchWith(client), throwsA(isA<SocketTokenUnavailableException>()));
  });

  test('a server error is unavailable, never a fallback', () async {
    final client = MockClient((_) async => http.Response('', 500));
    await expectLater(fetchWith(client), throwsA(isA<SocketTokenUnavailableException>()));
  });

  test('200 without a token is unavailable, never a fallback', () async {
    final client = MockClient((_) async => http.Response(jsonEncode({}), 200));
    await expectLater(fetchWith(client), throwsA(isA<SocketTokenUnavailableException>()));
  });
}
