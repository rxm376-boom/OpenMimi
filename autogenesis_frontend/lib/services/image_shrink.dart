/// SHRINK A PHOTO BEFORE IT IS UPLOADED (Sep 2026).
///
/// A phone photo is 3–5MB at 12MP, and every upload in the app sent it whole:
/// slow for a guest adding pictures on a mobile connection, and every later
/// view downloaded all of it. Viewed on any screen, a 2048px long edge is
/// indistinguishable, and it is roughly a tenth of the bytes.
///
/// Called through [UserChannelService.prepareUploadBytes] BEFORE every upload
/// asks for its link (Sep 17 2026: the link is signed for the exact byte
/// length, so the bytes cannot change after the presign), and before the
/// pickers' size caps — so a photo that is too big as taken but fine once
/// shrunk is accepted instead of refused.
///
/// What it never does:
///   * CHANGE THE FORMAT. The presigned PUT signs the content type (and the
///     length) and the key carries the extension, so a PNG stays a PNG and
///     a JPEG a JPEG. WebP and GIF are never re-encoded (no encoder here, and
///     a GIF may be animated).
///   * ENLARGE, or re-encode something small: under 1MB, or already within
///     2048px, the original pixels go up.
///   * FAIL AN UPLOAD. Anything that goes wrong returns the original, and a
///     result that is not actually smaller is discarded.
///
/// What it ALWAYS does (UX-AUDIT-4 L2, Sep 19 2026): drop the metadata –
/// the place the photo was taken above all – from whatever goes up, resized
/// or not ([stripImageMetadata]). A photo under 1MB, one already within
/// 2048px, a WebP, and a re-encode that came out no smaller all used to go up
/// exactly as taken, GPS included. The server strips every picture again
/// (Autogenesis.ImageMeta), because an old app, or any other door, may not.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'image_shrink_io.dart'
    if (dart.library.js_interop) 'image_shrink_web.dart' as impl;

/// The long edge an uploaded photo is shrunk to.
const int kUploadMaxEdge = 2048;

/// JPEG quality (0–100) for a shrunk photo.
const int kUploadJpegQuality = 85;

/// Below this, re-encoding costs quality for too little saving.
const int kShrinkMinBytes = 1000000;

/// What every image door says when a HEIC photo cannot be read here.
const kHeicUnreadable =
    "That iPhone photo couldn't be read here – save it as a JPEG, or add it from the Mimi app.";

/// A picked HEIC photo as `(bytes, name)` ready to upload as `image/jpeg`, or
/// null when this device cannot read it ([kHeicUnreadable]).
Future<(Uint8List, String)?> uploadableHeic(Uint8List bytes, String name) async {
  final jpg = await heicToJpeg(bytes);
  if (jpg == null) return null;
  final base = name.replaceAll(RegExp(r'\.(heic|heif)$', caseSensitive: false), '');
  return (jpg, '${base.isEmpty ? 'photo' : base}.jpg');
}

/// Is this an iPhone HEIC/HEIF photo, by its extension?
bool isHeicExt(String ext) {
  final e = ext.toLowerCase();
  return e == 'heic' || e == 'heif';
}

/// MEDIA-AUDIT U7 (Sep 28 2026) – AN IPHONE PHOTO, MADE UPLOADABLE.
///
/// iPhones save photos as HEIC, and every image door took PNG, JPEG, WebP and
/// GIF only, so a HEIC file picked from a Mac, a Files folder or a camera roll
/// that hands over the original was refused. It is turned into a JPEG here, on
/// the device, before the upload link is asked for: shrunk to the upload size,
/// without its metadata. A device reads HEIC with its own decoder (iOS, Android
/// 9+, Safari); a browser that cannot (Chrome, Firefox) converts it with a
/// small converter fetched only the first time one is picked.
///
/// Null when this device cannot read the file – the caller says so.
///
/// Callers go through [uploadableHeic], which also renames the file: the
/// server checks the extension against the type the link is signed for.
Future<Uint8List?> heicToJpeg(Uint8List bytes) async {
  try {
    final out = await impl.heicToJpeg(bytes, kUploadMaxEdge, kUploadJpegQuality);
    if (out == null || out.isEmpty) return null;
    return stripImageMetadata(out);
  } catch (e) {
    debugPrint('heicToJpeg: could not read it ($e)');
    return null;
  }
}

/// The photo as it should be uploaded — smaller when that is possible and
/// worth it, and never with its metadata.
Future<Uint8List> shrinkImageForUpload(Uint8List bytes, String contentType) async {
  return stripImageMetadata(await _shrinkOrKeep(bytes, contentType));
}

Future<Uint8List> _shrinkOrKeep(Uint8List bytes, String contentType) async {
  if (contentType != 'image/jpeg' && contentType != 'image/png') return bytes;
  if (bytes.length <= kShrinkMinBytes) return bytes;

  try {
    final out = await impl.shrink(bytes, contentType, kUploadMaxEdge, kUploadJpegQuality);
    if (out == null || out.isEmpty || out.length >= bytes.length) return bytes;
    return out;
  } catch (e) {
    debugPrint('shrinkImageForUpload: kept the original ($e)');
    return bytes;
  }
}

/// [bytes] without the metadata a camera writes into a picture – the GPS
/// block first of all – and WITHOUT RE-ENCODING: whole segments and chunks
/// are dropped, every pixel byte is left as it was, so it costs no quality
/// and the result is never bigger than it needs to be. The twin of the
/// server's Autogenesis.ImageMeta; the two must drop the same things.
///
///   * JPEG – APP1 (EXIF, XMP), APP13 (IPTC), COM, the APP2 multi-picture
///     index and FlashPix, and anything after the image's end (a gain map,
///     a motion photo's video). The colour profile, JFIF and Adobe stay.
///   * PNG – eXIf, tEXt, zTXt, iTXt and tIME, and anything after IEND.
///   * WebP – the EXIF and XMP chunks, with the VP8X flags put right.
///   * GIF, and anything this cannot read – unchanged.
///
/// ORIENTATION IS KEPT: a photo stored sideways keeps a one-tag EXIF block
/// saying so, or it would arrive on its side. The format is sniffed from the
/// bytes, never taken on trust, and a file that does not parse comes back
/// exactly as given – an upload is never broken to make it private.
Uint8List stripImageMetadata(Uint8List bytes) {
  try {
    if (bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      return _stripJpeg(bytes) ?? bytes;
    }
    if (bytes.length > 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return _stripPng(bytes) ?? bytes;
    }
    if (bytes.length > 12 && _ascii(bytes, 0, 4) == 'RIFF' && _ascii(bytes, 8, 4) == 'WEBP') {
      return _stripWebp(bytes) ?? bytes;
    }
  } catch (e) {
    debugPrint('stripImageMetadata: kept the original ($e)');
  }
  return bytes;
}

String _ascii(Uint8List b, int at, int n) =>
    at + n <= b.length ? String.fromCharCodes(b.sublist(at, at + n)) : '';

bool _startsWith(Uint8List b, int at, String s) {
  if (at + s.length > b.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (b[at + i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

int _be16(Uint8List b, int at) => (b[at] << 8) | b[at + 1];

// ── JPEG ──────────────────────────────────────────────────────────────────

Uint8List? _stripJpeg(Uint8List b) {
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var exifDone = false;
  var p = 2;

  while (true) {
    if (p + 1 >= b.length || b[p] != 0xFF) return null;
    final m = b[p + 1];
    if (m == 0xFF) {
      p += 1; // fill byte
      continue;
    }
    if (m == 0xDA) break; // the first scan: image data from here
    if ((m >= 0xD0 && m <= 0xD7) || m == 0x01) {
      out.add([0xFF, m]);
      p += 2;
      continue;
    }
    if (p + 4 > b.length) return null;
    final len = _be16(b, p + 2);
    if (len < 2 || p + 2 + len > b.length) return null;
    final dataAt = p + 4;
    final dataLen = len - 2;
    final segEnd = p + 2 + len;

    var keep = true;
    if (m == 0xE1) {
      keep = false;
      if (!exifDone && _startsWith(b, dataAt, 'Exif\x00\x00')) {
        exifDone = true;
        final o = _exifOrientation(Uint8List.sublistView(b, dataAt + 6, dataAt + dataLen));
        if (o != null && o >= 2 && o <= 8) {
          final tiff = _orientationTiff(o);
          out
            ..add([0xFF, 0xE1, ((tiff.length + 8) >> 8) & 0xFF, (tiff.length + 8) & 0xFF])
            ..add(const [0x45, 0x78, 0x69, 0x66, 0, 0]) // "Exif\0\0"
            ..add(tiff);
        }
      }
    } else if (m == 0xE2) {
      keep = !(_startsWith(b, dataAt, 'MPF\x00') || _startsWith(b, dataAt, 'FPXR\x00'));
    } else if (m == 0xED || m == 0xFE) {
      keep = false;
    }
    if (keep) out.add(Uint8List.sublistView(b, p, segEnd));
    p = segEnd;
  }

  final end = _jpegEoi(b, p);
  out.add(Uint8List.sublistView(b, p, end ?? b.length));
  final result = out.takeBytes();
  return result.length == b.length && listEquals(result, b) ? null : result;
}

/// The end of the image: the first EOI after the first scan. In a scan a
/// 0xFF is followed by 0x00 or a restart marker; any other marker is a
/// segment between scans and is stepped over by its length.
int? _jpegEoi(Uint8List b, int from) {
  var i = from;
  while (i + 1 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final m = b[i + 1];
    if (m == 0xD9) return i + 2;
    if (m == 0x00 || m == 0xFF || (m >= 0xD0 && m <= 0xD7)) {
      i++;
      continue;
    }
    if (i + 4 > b.length) return null;
    final len = _be16(b, i + 2);
    if (len < 2 || i + 2 + len > b.length) return null;
    i += 2 + len;
  }
  return null;
}

// ── PNG ───────────────────────────────────────────────────────────────────

const _pngDrop = {'tEXt', 'zTXt', 'iTXt', 'tIME'};

Uint8List? _stripPng(Uint8List b) {
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 8));
  var exifDone = false;
  var p = 8;

  while (true) {
    if (p + 12 > b.length) return null;
    final len = (b[p] << 24) | (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];
    final type = _ascii(b, p + 4, 4);
    final end = p + 12 + len;
    if (len < 0 || end > b.length) return null;

    if (type == 'eXIf') {
      final o = exifDone ? null : _exifOrientation(Uint8List.sublistView(b, p + 8, p + 8 + len));
      exifDone = true;
      if (o != null && o >= 2 && o <= 8) out.add(_pngChunk('eXIf', _orientationTiff(o)));
    } else if (!_pngDrop.contains(type)) {
      out.add(Uint8List.sublistView(b, p, end));
    }
    p = end;
    if (type == 'IEND') break;
  }

  final result = out.takeBytes();
  return result.length == b.length && listEquals(result, b) ? null : result;
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = Uint8List.fromList(type.codeUnits);
  final crc = _crc32([...typeBytes, ...data]);
  final n = data.length;
  return Uint8List.fromList([
    (n >> 24) & 0xFF, (n >> 16) & 0xFF, (n >> 8) & 0xFF, n & 0xFF,
    ...typeBytes,
    ...data,
    (crc >> 24) & 0xFF, (crc >> 16) & 0xFF, (crc >> 8) & 0xFF, crc & 0xFF,
  ]);
}

List<int>? _crcTable;

int _crc32(List<int> data) {
  final table = _crcTable ??= List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

// ── WebP ──────────────────────────────────────────────────────────────────

Uint8List? _stripWebp(Uint8List b) {
  final chunks = <(String, Uint8List)>[];
  int? orientation;
  var dropped = false;
  var p = 12;

  while (p < b.length) {
    if (p + 8 > b.length) return null;
    final fourcc = _ascii(b, p, 4);
    final size = b[p + 4] | (b[p + 5] << 8) | (b[p + 6] << 16) | (b[p + 7] << 24);
    if (size < 0 || p + 8 + size > b.length) return null;
    final data = Uint8List.sublistView(b, p + 8, p + 8 + size);
    p += 8 + size + ((size.isOdd && p + 8 + size < b.length) ? 1 : 0);

    if (fourcc == 'EXIF') {
      orientation ??= _exifOrientation(data);
      dropped = true;
    } else if (fourcc == 'XMP ') {
      dropped = true;
    } else {
      chunks.add((fourcc, data));
    }
  }

  final vp8x = chunks.indexWhere((c) => c.$1 == 'VP8X');
  final flagsDirty = vp8x >= 0 && chunks[vp8x].$2.isNotEmpty && (chunks[vp8x].$2[0] & 0x0C) != 0;
  if (!dropped && !flagsDirty) return null;

  final o = orientation;
  final keepExif = o != null && o >= 2 && o <= 8 && vp8x >= 0;
  if (vp8x >= 0 && chunks[vp8x].$2.isNotEmpty) {
    final data = Uint8List.fromList(chunks[vp8x].$2);
    data[0] = (data[0] & ~0x0C & 0xFF) | (keepExif ? 0x08 : 0);
    chunks[vp8x] = ('VP8X', data);
  }
  if (keepExif) chunks.add(('EXIF', _orientationTiff(o)));

  final body = BytesBuilder(copy: false);
  for (final (fourcc, data) in chunks) {
    final n = data.length;
    body
      ..add(fourcc.codeUnits)
      ..add([n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF, (n >> 24) & 0xFF])
      ..add(data);
    if (n.isOdd) body.addByte(0);
  }
  final bodyBytes = body.takeBytes();
  final riff = bodyBytes.length + 4;
  return Uint8List.fromList([
    ...'RIFF'.codeUnits,
    riff & 0xFF, (riff >> 8) & 0xFF, (riff >> 16) & 0xFF, (riff >> 24) & 0xFF,
    ...'WEBP'.codeUnits,
    ...bodyBytes,
  ]);
}

// ── EXIF ──────────────────────────────────────────────────────────────────

/// An EXIF block holding exactly one tag, Orientation – big-endian TIFF,
/// byte for byte what the server writes.
Uint8List _orientationTiff(int o) => Uint8List.fromList([
      0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8, // "MM", 42, IFD0 at 8
      0, 1, // one entry
      0x01, 0x12, 0, 3, 0, 0, 0, 1, (o >> 8) & 0xFF, o & 0xFF, 0, 0, // Orientation, SHORT, 1
      0, 0, 0, 0, // no next IFD
    ]);

/// The orientation (1..8) an EXIF block records – TIFF bytes, with or
/// without the "Exif\0\0" prefix – or null.
int? _exifOrientation(Uint8List tiff) {
  var t = tiff;
  if (_startsWith(t, 0, 'Exif\x00\x00')) t = Uint8List.sublistView(t, 6);
  if (t.length < 8) return null;
  final little = t[0] == 0x49 && t[1] == 0x49;
  final big = t[0] == 0x4D && t[1] == 0x4D;
  if (!little && !big) return null;
  int u16(int at) => little ? t[at] | (t[at + 1] << 8) : (t[at] << 8) | t[at + 1];
  int u32(int at) => little
      ? t[at] | (t[at + 1] << 8) | (t[at + 2] << 16) | (t[at + 3] << 24)
      : (t[at] << 24) | (t[at + 1] << 16) | (t[at + 2] << 8) | t[at + 3];

  final ifd = u32(4);
  if (ifd < 8 || ifd + 2 > t.length) return null;
  final n = u16(ifd);
  for (var i = 0; i < n; i++) {
    final at = ifd + 2 + 12 * i;
    if (at + 12 > t.length) break;
    if (u16(at) == 0x0112) return u16(at + 8);
  }
  return null;
}

/// The size [width] x [height] shrinks to so its long edge is [maxEdge], or
/// null when it already fits. Aspect kept; never below 1px.
(int, int)? fitWithin(int width, int height, int maxEdge) {
  if (width <= 0 || height <= 0) return null;
  final long = width > height ? width : height;
  if (long <= maxEdge) return null;
  final scale = maxEdge / long;
  int dim(int v) {
    final r = (v * scale).round();
    return r < 1 ? 1 : r;
  }

  return (dim(width), dim(height));
}
