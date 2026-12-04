import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Native: write the bytes to a real file first.
///
/// share_plus needs a path on the mobile platforms, and a temp file is also
/// what makes "Save" mean anything here — the OS sheet is where a person picks
/// Photos, Files or an app, so both verbs go through the same file.
Future<File?> _write(Uint8List bytes, String filename) async {
  try {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$filename');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  } catch (_) {
    return null;
  }
}

Future<bool> saveImageBytes(Uint8List bytes, String filename) async {
  // There is no silent "save to camera roll" without another permission and
  // another package, and asking for photo-library access to hand somebody a
  // picture they already asked for is the wrong trade. The share sheet has
  // "Save Image" in it on every platform that has a camera roll.
  return shareImageBytes(bytes, filename, '', null);
}

Future<bool> shareImageBytes(
  Uint8List bytes,
  String filename,
  String text,
  Rect? origin,
) async {
  final file = await _write(bytes, filename);
  if (file == null) return false;
  try {
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'image/png')],
      text: text,
      sharePositionOrigin: origin,
    );
    return true;
  } catch (_) {
    return false;
  }
}
