// iOS / Android / desktop half of image_shrink.dart.
//
// Decoding is the engine's (native codecs, decoded straight to the target
// size, so a 12MP photo never exists in memory at full size). PNG is encoded
// by the engine too. The engine has no JPEG encoder, so JPEG is encoded by
// package:image in a background isolate — a 2048px frame, off the UI thread.
//
// ORIENTATION: the engine applies a JPEG's EXIF orientation when it decodes,
// and the re-encode drops the EXIF, so the upright pixels are what is kept.
// Only ONE target dimension is ever passed, so even if a decoder reported the
// unrotated size the aspect ratio cannot be distorted.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'image_shrink.dart' show fitWithin;

Future<Uint8List?> shrink(
  Uint8List bytes,
  String contentType,
  int maxEdge,
  int quality,
) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  var needed = false;

  // The buffer is disposed by instantiateImageCodecWithSize.
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) {
      final fit = fitWithin(w, h, maxEdge);
      if (fit == null) return const ui.TargetImageSize();
      needed = true;
      return w >= h
          ? ui.TargetImageSize(width: fit.$1)
          : ui.TargetImageSize(height: fit.$2);
    },
  );

  if (!needed) {
    codec.dispose();
    return null;
  }

  final frame = await codec.getNextFrame();
  codec.dispose();
  final image = frame.image;

  try {
    if (contentType == 'image/png') {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    }

    final raw = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (raw == null) return null;

    return compute(
      _encodeJpeg,
      _JpegJob(raw.buffer.asUint8List(), image.width, image.height, quality),
    );
  } finally {
    image.dispose();
  }
}

class _JpegJob {
  const _JpegJob(this.rgba, this.width, this.height, this.quality);
  final Uint8List rgba;
  final int width;
  final int height;
  final int quality;
}

Uint8List _encodeJpeg(_JpegJob job) {
  final frame = img.Image.fromBytes(
    width: job.width,
    height: job.height,
    bytes: job.rgba.buffer,
    bytesOffset: job.rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return img.encodeJpg(frame, quality: job.quality);
}

/// MEDIA-AUDIT U7 – a HEIC photo as a JPEG, at most [maxEdge] on its long
/// side. The engine decodes it with the platform's own decoder (iOS, Android
/// 9+); null or a throw where the platform cannot, and the caller says so.
Future<Uint8List?> heicToJpeg(Uint8List bytes, int maxEdge, int quality) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) {
      final fit = fitWithin(w, h, maxEdge);
      if (fit == null) return const ui.TargetImageSize();
      return w >= h ? ui.TargetImageSize(width: fit.$1) : ui.TargetImageSize(height: fit.$2);
    },
  );
  final frame = await codec.getNextFrame();
  codec.dispose();
  final image = frame.image;
  try {
    final raw = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (raw == null) return null;
    return compute(_encodeJpeg, _JpegJob(raw.buffer.asUint8List(), image.width, image.height, quality));
  } finally {
    image.dispose();
  }
}
