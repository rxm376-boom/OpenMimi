// lib/services/video_byte_source.dart
//
// Chunked byte access for video uploads, so NATIVE uploads stream from disk
// instead of holding a whole (possibly multi-hundred-MB) video in RAM — the
// OOM risk flagged in the video-upload audit. Web has no file paths, so it
// keeps the in-memory source.
//
// The tus uploader reads one chunk at a time through this interface; the
// legacy multipart fallback reads the whole range once.

import 'dart:typed_data';

import 'video_byte_source_stub.dart'
    if (dart.library.io) 'video_byte_source_io.dart' as impl;

abstract class VideoByteSource {
  int get length;

  /// Bytes [start, end) — end exclusive, caller guarantees bounds.
  Future<Uint8List> read(int start, int end);
}

/// In-memory source (web picks, or native fallback when no path exists).
class MemoryVideoSource implements VideoByteSource {
  final Uint8List bytes;
  MemoryVideoSource(this.bytes);

  @override
  int get length => bytes.length;

  @override
  Future<Uint8List> read(int start, int end) async =>
      Uint8List.sublistView(bytes, start, end);
}

/// File-backed source on native (reads each chunk from disk on demand);
/// null on web or when the file can't be opened.
Future<VideoByteSource?> fileVideoSource(String? path) =>
    impl.fileVideoSource(path);
