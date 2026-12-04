import 'dart:typed_data';
import 'dart:ui' show Rect;

/// Handing a rendered image to the person, on whichever platform they are on.
///
/// Two verbs because they are two different acts: SAVE puts the file where
/// they keep files, SHARE opens the sheet that posts it. A story frame needs
/// both — some people post from the app, some save now and post tonight.
///
/// The stub is the honest answer for a platform with neither: false, and the
/// caller says the picture is at its link instead of pretending it landed
/// somewhere.
Future<bool> saveImageBytes(Uint8List bytes, String filename) async => false;

Future<bool> shareImageBytes(
  Uint8List bytes,
  String filename,
  String text,
  Rect? origin,
) async => false;
