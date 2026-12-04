import 'package:autogenesis_frontend/main.dart' as app;
import 'package:autogenesis_frontend/ui/auth_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a fresh install opens directly to sign-in', (tester) async {
    await app.main();
    await tester.pump();
    final email = find.text('Continue with Email');
    for (var attempt = 0; attempt < 60; attempt++) {
      if (email.evaluate().isNotEmpty) break;
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.byType(AuthScreen), findsOneWidget);
    expect(email, findsOneWidget);
  });
}
