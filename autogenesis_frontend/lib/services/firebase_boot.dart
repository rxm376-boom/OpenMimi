import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../firebase_options.dart';

/// Starts Firebase on the first push operation. Drawing the app does not
/// depend on push setup finishing.
///
/// Never throws: a Firebase hiccup costs push, never the app.
class FirebaseBoot {
  FirebaseBoot._();

  static Future<bool>? _ready;

  /// Start Firebase (once) and answer whether it is usable.
  static Future<bool> ensure() => _ready ??= _init();

  static Future<bool> _init() async {
    if (DefaultFirebaseOptions.currentPlatform.appId.isEmpty) return false;
    try {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
      return true;
    } catch (e) {
      debugPrint('Firebase init skipped/failed: $e');
      return false;
    }
  }
}
