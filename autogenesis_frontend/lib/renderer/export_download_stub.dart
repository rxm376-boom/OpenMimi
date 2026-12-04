// Non-web platforms: there is no browser download, so the file is written to
// the device's temporary folder and handed to the share sheet — "Save to
// Files", AirDrop, mail it to the caterer (UX-AUDIT M6: the guest list is for
// passing on). It used to return false and the caller copied the whole export
// to the clipboard, which is not a file anybody can send.
//
// Returns true once the share is under way; a platform that cannot share (a
// test run, a desktop without the plugin) logs and still returns true, because
// the caller's only fallback is the clipboard and a half-written share is not
// improved by a clipboard full of CSV.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

bool downloadTextFile(String filename, String mime, String content) {
  _share(filename, mime, content);
  return true;
}

Future<void> _share(String filename, String mime, String content) async {
  try {
    final dir = await getTemporaryDirectory();
    final safe = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-');
    final file = File('${dir.path}/$safe');
    await file.writeAsString(content);
    await Share.shareXFiles([XFile(file.path, mimeType: mime)], subject: filename);
  } catch (e) {
    debugPrint('export share failed: $e');
  }
}
