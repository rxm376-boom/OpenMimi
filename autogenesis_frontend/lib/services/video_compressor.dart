// Platform-split entry point. On native (dart.library.io) the real compressor
// is used; on web the stub (which returns null, so we upload the original).
// This conditional import keeps the native-only `video_compress` package + its
// dart:io usage OUT of the web build entirely.
import 'video_compressor_stub.dart'
    if (dart.library.io) 'video_compressor_io.dart';

/// Compress a picked video on-device when it's worth it. Returns the PATH of
/// the compressed file, or `null` to signal "use the original" (web, small
/// files, or on any failure — compression must never block or fail an
/// upload). Returning a path instead of bytes keeps the video OUT of RAM:
/// the uploader streams chunks from disk. Silent by design: no user-facing
/// quality choice; it targets a resolution/bitrate that's imperceptible for
/// normal viewing while cutting upload time and stored bytes.
Future<String?> maybeCompressVideo(String? path, int originalBytes) =>
    compressVideoImpl(path, originalBytes);
