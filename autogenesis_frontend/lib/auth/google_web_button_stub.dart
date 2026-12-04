import 'package:flutter/widgets.dart';

/// Native builds never render Google's own button — `authenticate()` drives
/// the native sheet from our UI instead. See federated_sign_in.dart.
Widget googleWebButton() => const SizedBox.shrink();
