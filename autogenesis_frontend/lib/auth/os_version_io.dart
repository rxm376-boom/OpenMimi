// Native (dart:io) implementation of the OS-version probe. Answers the
// attribution question the platform name alone can't: WHICH iOS/Android
// version was the user on when an auth attempt failed?
import 'dart:io' show Platform;

String osVersion() {
  try {
    // e.g. "Version 17.5.1 (Build 21F90)" on iOS, "5.15.0-1053-azure" on
    // Linux. Server-side truncation (64 chars) handles the long ones.
    return Platform.operatingSystemVersion;
  } catch (_) {
    return 'unknown';
  }
}
