import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'open_external_url.dart';

/// A device: straight into the photo library.
///
/// This reverses `image_save_io`'s call for the poster ("the share sheet has
/// Save Image in it"), and on purpose. A poster is one image somebody is about
/// to post; a night's photographs are what the library is FOR, and Android's
/// share sheet has no "save to gallery" at all. The library asks for add-only
/// access once, the first time, which is the trade a person expects to make.
bool get _hasLibrary {
  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
    case TargetPlatform.android:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      return true;
    default:
      return false;
  }
}

bool get keepsToLibrary => _hasLibrary;

Future<String?> keepMediaFile(
  String url, {
  required String kind,
  required String name,
  String? album,
}) async {
  File? file;
  try {
    file = await _download(url, name);
    if (file == null) return "Couldn't download that one – check your connection.";

    if (_hasLibrary) {
      try {
        if (!await Gal.hasAccess(toAlbum: album != null)) {
          if (!await Gal.requestAccess(toAlbum: album != null)) {
            return 'Allow Mimi to add to your photos in Settings to save them.';
          }
        }
        if (kind == 'video') {
          await Gal.putVideo(file.path, album: album);
        } else {
          await Gal.putImage(file.path, album: album);
        }
        return null;
      } on GalException catch (e) {
        if (e.type == GalExceptionType.accessDenied) {
          return 'Allow Mimi to add to your photos in Settings to save them.';
        }
        if (e.type == GalExceptionType.notEnoughSpace) {
          return "There isn't enough space on this device.";
        }
        // A format the library will not take (a WebP on an older OS): the
        // share sheet still gets it somewhere.
      }
    }

    await Share.shareXFiles([XFile(file.path)]);
    return null;
  } catch (_) {
    return "Couldn't save that one.";
  } finally {
    // The library has its own copy now; a share sheet has read the file by
    // the time it returns.
    try {
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {}
  }
}

/// Streamed to disk rather than held in memory: a clip can be 200 MB.
Future<File?> _download(String url, String name) async {
  final client = http.Client();
  try {
    final resp = await client.send(http.Request('GET', Uri.parse(url)));
    if (resp.statusCode >= 300) return null;
    final dir = await getTemporaryDirectory();
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}-$safe');
    final sink = file.openWrite();
    await resp.stream.pipe(sink);
    return file;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// A device never needs the zip (it saves one by one), but a desktop without
/// a library can still take the link.
Future<bool> openDownload(String url, {String? name}) => openExternalUrl(url);
