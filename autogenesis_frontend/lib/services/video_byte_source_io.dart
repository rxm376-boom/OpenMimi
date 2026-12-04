// NATIVE implementation: chunk reads straight off disk via RandomAccessFile —
// a 2GB source video never occupies more than one chunk (~8 MiB) of RAM.
// Open-per-read keeps the code trivially correct; a handful of opens per
// upload is noise next to the network time.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'video_byte_source.dart';

Future<VideoByteSource?> fileVideoSource(String? path) async {
  if (path == null || path.isEmpty) return null;
  try {
    final file = File(path);
    final len = await file.length();
    if (len <= 0) return null;
    return _FileVideoSource(file, len);
  } catch (e) {
    debugPrint('fileVideoSource: could not open $path: $e');
    return null;
  }
}

class _FileVideoSource implements VideoByteSource {
  final File _file;
  @override
  final int length;

  _FileVideoSource(this._file, this.length);

  @override
  Future<Uint8List> read(int start, int end) async {
    final raf = await _file.open();
    try {
      await raf.setPosition(start);
      return await raf.read(end - start);
    } finally {
      await raf.close();
    }
  }
}
