import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const keychain = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(keychain, null));

  test('startup tolerates temporary Keychain failure', () async {
    final operations = <String>[];
    messenger.setMockMethodCallHandler(keychain, (call) async {
      operations.add(call.method);
      throw PlatformException(code: 'unavailable');
    });
    final auth = AuthState();
    addTearDown(auth.dispose);
    await auth.initialize();
    expect(auth.isInitializing, isFalse);
    expect(auth.isAuthenticated, isFalse);
    expect(operations, isNotEmpty);
    expect(operations, everyElement('read'));
  });

  test('startup tolerates an invalid persisted user ID', () async {
    messenger.setMockMethodCallHandler(keychain, (call) async {
      return switch (call.arguments['key']) {
        'autogenesis_token' => 'saved-token',
        'autogenesis_user_id' => 'invalid',
        'autogenesis_email' => 'mimi@example.com',
        _ => null,
      };
    });
    final auth = AuthState();
    addTearDown(auth.dispose);
    await auth.initialize();
    expect(auth.isInitializing, isFalse);
    expect(auth.isAuthenticated, isFalse);
  });
}
