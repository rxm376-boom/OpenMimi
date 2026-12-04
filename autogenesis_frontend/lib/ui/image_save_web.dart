import 'dart:convert' show base64Encode;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:web/web.dart' as web;
import 'package:share_plus/share_plus.dart';

/// Web: a data URL and a hidden anchor — the same interop `export_download_web`
/// already uses, so there is one way this product hands somebody a file.
///
/// A data URL rather than a Blob on purpose: it needs no js_interop conversion
/// and no object-URL lifetime to get wrong, and a poster is a few hundred KB.
Future<bool> saveImageBytes(Uint8List bytes, String filename) async {
  try {
    final anchor = web.HTMLAnchorElement()
      ..href = 'data:image/png;base64,${base64Encode(bytes)}'
      ..download = filename;
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    return true;
  } catch (_) {
    return false;
  }
}

/// The browser share sheet where one exists (mobile Safari, Chrome on Android);
/// share_plus falls back on its own where it does not.
Future<bool> shareImageBytes(
  Uint8List bytes,
  String filename,
  String text,
  Rect? origin,
) async {
  try {
    await Share.shareXFiles(
      [XFile.fromData(bytes, name: filename, mimeType: 'image/png')],
      text: text,
      sharePositionOrigin: origin,
    );
    return true;
  } catch (_) {
    return false;
  }
}
