// NATIVE (iOS/Android): transcode the picked video with the platform's hardware
// codecs via `video_compress`, before it uploads. Targets a balanced quality
// that's imperceptible for normal viewing but far smaller than a raw 4K/HEVC
// phone clip — so uploads finish in seconds instead of minutes, and stored bytes
// (your Cloudflare bill) shrink too. Fully defensive: any hiccup returns null so
// the caller falls back to the original and the upload still proceeds.
//
// Returns the compressed file's PATH (not bytes) — the uploader streams
// chunks from disk, so the video never sits whole in memory.

import 'package:flutter/foundation.dart';
import 'package:video_compress/video_compress.dart';

Future<String?> compressVideoImpl(String? path, int originalBytes) async {
  if (path == null) return null;
  // Small clips are already upload-friendly — don't spend time re-encoding them.
  if (originalBytes < 25 * 1000 * 1000) return null;

  try {
    final info = await VideoCompress.compressVideo(
      path,
      // Balanced preset: meaningfully smaller, no visible quality drop for
      // typical viewing. (Tunable to a fixed resolution cap if ever needed.)
      quality: VideoQuality.MediumQuality,
      includeAudio: true,
      deleteOrigin: false,
    );

    final file = info?.file;
    if (file == null) return null;

    // Only use the compressed version if it actually got smaller.
    final compressedLength = await file.length();
    return compressedLength < originalBytes ? file.path : null;
  } catch (e) {
    debugPrint('video compress failed, using original: $e');
    return null;
  }
}
