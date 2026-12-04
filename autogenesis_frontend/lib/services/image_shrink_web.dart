// Web half of image_shrink.dart.
//
// The browser does all of it: createImageBitmap decodes (applying the JPEG's
// EXIF orientation — the spec default, "from-image"), a canvas scales with
// high-quality smoothing, and toBlob encodes with the browser's own JPEG/PNG
// encoder. Nothing runs through Dart pixel by pixel, so a 12MP photo shrinks
// in a fraction of a second without freezing the page.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'image_shrink.dart' show fitWithin;

Future<Uint8List?> shrink(
  Uint8List bytes,
  String contentType,
  int maxEdge,
  int quality,
) async {
  final source = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: contentType));
  final bitmap = await web.window.createImageBitmap(source).toDart;

  try {
    final fit = fitWithin(bitmap.width, bitmap.height, maxEdge);
    if (fit == null) return null;

    final canvas = web.HTMLCanvasElement()
      ..width = fit.$1
      ..height = fit.$2;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
    if (ctx == null) return null;

    ctx
      ..imageSmoothingEnabled = true
      ..imageSmoothingQuality = 'high'
      ..drawImage(bitmap, 0, 0, fit.$1, fit.$2);

    final done = Completer<web.Blob?>();
    canvas.toBlob(
      ((web.Blob? blob) => done.complete(blob)).toJS,
      contentType,
      (quality / 100).toJS,
    );

    final out = await done.future;
    if (out == null) return null;
    final buffer = await out.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  } finally {
    bitmap.close();
  }
}

/// MEDIA-AUDIT U7 – a HEIC photo as a JPEG, at most [maxEdge] on its long
/// side. Safari decodes HEIC itself; Chrome and Firefox cannot, so the first
/// HEIC picked there loads a small converter (heic2any, from the same CDN
/// family the app already trusts) and every later one reuses it.
Future<Uint8List?> heicToJpeg(Uint8List bytes, int maxEdge, int quality) async {
  final heic = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: 'image/heic'));
  web.Blob? jpeg;
  try {
    // Safari: the browser reads it, and the shrink below re-encodes it.
    await web.window.createImageBitmap(heic).toDart.then((b) => b.close());
    jpeg = heic;
  } catch (_) {
    jpeg = await _heic2any(heic, quality);
  }
  if (jpeg == null) return null;
  final buffer = await jpeg.arrayBuffer().toDart;
  final decoded = buffer.toDart.asUint8List();
  // Always re-encoded as a JPEG at the upload size, whatever came back.
  return await _reencode(decoded, jpeg == heic ? 'image/heic' : 'image/jpeg', maxEdge, quality);
}

const _heic2anyUrl = 'https://cdn.jsdelivr.net/npm/heic2any@0.0.4/dist/heic2any.min.js';
Future<void>? _heic2anyLoading;

@JS('heic2any')
external JSFunction? get _heic2anyFn;

Future<web.Blob?> _heic2any(web.Blob heic, int quality) async {
  if (_heic2anyFn == null) {
    _heic2anyLoading ??= () {
      final done = Completer<void>();
      final script = web.HTMLScriptElement()
        ..src = _heic2anyUrl
        ..async = true;
      script.onload = ((web.Event _) => done.complete()).toJS;
      script.onerror = ((web.Event _) {
        _heic2anyLoading = null;
        done.completeError('heic2any did not load');
      }).toJS;
      web.document.head?.append(script);
      return done.future;
    }();
    await _heic2anyLoading;
  }
  final fn = _heic2anyFn;
  if (fn == null) return null;
  final options = JSObject()
    ..setProperty('blob'.toJS, heic)
    ..setProperty('toType'.toJS, 'image/jpeg'.toJS)
    ..setProperty('quality'.toJS, (quality / 100).toJS);
  final promise = fn.callAsFunction(null, options) as JSPromise<JSAny?>;
  final out = await promise.toDart;
  // One picture in, one blob out (a list only comes back for `multiple`).
  return out == null ? null : out as web.Blob;
}

Future<Uint8List?> _reencode(Uint8List bytes, String type, int maxEdge, int quality) async {
  final source = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: type));
  final bitmap = await web.window.createImageBitmap(source).toDart;
  try {
    final fit = fitWithin(bitmap.width, bitmap.height, maxEdge) ?? (bitmap.width, bitmap.height);
    final canvas = web.HTMLCanvasElement()
      ..width = fit.$1
      ..height = fit.$2;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
    if (ctx == null) return null;
    ctx
      ..imageSmoothingEnabled = true
      ..imageSmoothingQuality = 'high'
      ..drawImage(bitmap, 0, 0, fit.$1, fit.$2);
    final done = Completer<web.Blob?>();
    canvas.toBlob(((web.Blob? blob) => done.complete(blob)).toJS, 'image/jpeg', (quality / 100).toJS);
    final out = await done.future;
    if (out == null) return null;
    final buffer = await out.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  } finally {
    bitmap.close();
  }
}
