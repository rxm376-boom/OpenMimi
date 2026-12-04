// Runs before every test file (flutter_test's own hook).
//
// The Mimi star breathes and bobs on a loop (lib/widgets/mimi_star.dart), and
// a looping animation never lets `pumpAndSettle` settle – every test that
// draws the desk, the wait screen or Ask Mimi would time out. The star is held
// still here; test/mimi_star_test.dart turns it back on to test the motion.
import 'dart:async';

import 'package:autogenesis_frontend/widgets/mimi_star.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  MimiStar.ambientMotion = false;
  await testMain();
}
