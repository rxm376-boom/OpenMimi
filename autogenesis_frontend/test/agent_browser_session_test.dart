import 'dart:convert';

import 'package:autogenesis_frontend/auth/agent_browser_session.dart';
import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/config.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const stored = FlutterSecureStorage();
  final endpoint = Uri.parse('${Config.apiBase}/auth/agent-session');
  const marker = '/agent/session';
  const bearer = 'mab_transient';

  setUp(() {
    AgentBrowserSession.isolated = false;
    AgentBrowserSession.current = null;
    FlutterSecureStorage.setMockInitialValues({
      'autogenesis_token': 'human-token',
      'autogenesis_user_id': '900',
      'autogenesis_email': 'previous@example.org',
    });
  });

  tearDown(() {
    AgentBrowserSession.isolated = false;
    AgentBrowserSession.current = null;
  });

  test(
    'a handoff is consumed from the fragment and scrubbed before redemption',
    () {
      final locations = <String>[];
      expect(
        AgentBrowserSession.takeHandle(
          Uri.parse('https://mimi.test/#agent_session=once'),
          locations.add,
        ),
        'once',
      );
      expect(locations, [marker]);
      expect(
        AgentBrowserSession.takeHandle(
          Uri.parse('https://mimi.test$marker'),
          locations.add,
        ),
        '',
      );
      expect(
        AgentBrowserSession.takeHandle(
          Uri.parse('https://mimi.test/?agent_session=exposed'),
          locations.add,
        ),
        isNull,
      );
      expect(
        AgentBrowserSession.takeHandle(
          Uri.parse('https://mimi.test/e/12'),
          locations.add,
        ),
        isNull,
      );
    },
  );

  test(
    'invalid redemption or refresh never restores the prior account',
    () async {
      await http.runWithClient(() async {
        for (final handle in ['expired', '']) {
          final state = AuthState();
          await state.initialize(agentHandle: handle);
          expect(state.isAgentSession, isTrue);
          expect(state.current, isNull);
          expect(await AuthService().loadPersisted(), isNull);
          expect(await stored.read(key: 'autogenesis_token'), 'human-token');
          state.dispose();
        }
      }, () => MockClient((req) async => http.Response('{}', 401)));
    },
  );

  test(
    'targeted redemption opens the consenting account and logout revokes only its bearer',
    () async {
      final methods = <String>[];
      await http.runWithClient(
        () async {
          final state = AuthState();
          await state.initialize(agentHandle: 'single-use');
          expect(state.current?.userId, 28);
          expect(AgentBrowserSession.current?.eventId, 114);
          expect(state.current?.token, bearer);
          expect(await AuthService().loadPersisted(), isNull);
          expect(state.socketToken(), throwsStateError);
          await state.logout();
          expect(state.isAuthenticated, isFalse);
          expect(AgentBrowserSession.current, isNull);
          expect(await stored.read(key: 'autogenesis_token'), 'human-token');
          expect(methods, ['POST', 'DELETE']);
          state.dispose();
        },
        () => MockClient((req) async {
          expect(req.url, endpoint);
          methods.add(req.method);
          if (req.method == 'POST') {
            expect(req.headers.containsKey('authorization'), false);
            expect(jsonDecode(req.body), {'token': 'single-use'});
            return http.Response(
              jsonEncode({
                'user_id': 28,
                'email': 'host@example.org',
                'token': bearer,
                'expires_in': 360,
                'app_path': '/e/114',
              }),
              200,
            );
          }
          expect(req.headers['authorization'], 'Bearer $bearer');
          return http.Response('', 204);
        }),
      );
    },
  );

  testWidgets('a companion signs out at its deadline', (tester) async {
    final state = AuthState();
    await http.runWithClient(
      () async {
        await state.initialize(agentHandle: 'short');
        expect(state.current?.userId, 9);
        await tester.pump(const Duration(seconds: 3));
        expect(state.current, isNull);
        expect(state.isAgentSession, isTrue);
        expect(await stored.read(key: 'autogenesis_token'), 'human-token');
      },
      () => MockClient(
        (request) async => http.Response(
          jsonEncode({
            'token': bearer,
            'user_id': 9,
            'email': 'host@example.org',
            'expires_in': 2,
            'app_path': '/',
          }),
          200,
        ),
      ),
    );
    state.dispose();
  });

  test(
    'transport loss checks revocation and keeps the session on a transient failure',
    () async {
      final state = AuthState();
      var checks = 0;
      await http.runWithClient(
        () async {
          await state.initialize(agentHandle: 'open');
          await state.checkAgentSession();
          expect(state.isAuthenticated, isTrue);
          await state.checkAgentSession();
          expect(state.isAuthenticated, isFalse);
          expect(checks, 2);
        },
        () => MockClient((req) async {
          if (req.method == 'POST')
            return http.Response(
              jsonEncode({
                'token': bearer,
                'user_id': 9,
                'email': 'host@example.org',
                'expires_in': 200,
                'app_path': '/',
              }),
              200,
            );
          expect(req.method, 'GET');
          expect(req.headers['authorization'], 'Bearer $bearer');
          checks++;
          return http.Response('', checks == 1 ? 503 : 401);
        }),
      );
      state.dispose();
    },
  );

  test(
    'the companion WebSocket uses the negotiated Phoenix protocol and a separate credential-free URL',
    () {
      expect(Uri.parse(Config.agentSocketUrl).path, '/agent-socket/websocket');
      expect(Uri.parse(Config.agentSocketUrl).query, isEmpty);
      final protocols = SocketClient.agentProtocols(bearer);
      expect(protocols.first, 'phoenix');
      final encoded = protocols.last.substring('base64url.bearer.phx.'.length);
      expect(encoded.contains('='), isFalse);
      expect(
        utf8.decode(base64Url.decode(base64Url.normalize(encoded))),
        bearer,
      );
    },
  );
}
