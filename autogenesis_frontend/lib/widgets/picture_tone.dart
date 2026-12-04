import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// HOW LIGHT A PICTURE IS, read the one way the platform reads it.
///
/// The opening screen chooses its pale or dimmed wash by it (EVENT-PAGE-PLAN
/// "The backdrop"), and a host's app reads the cover by it so the event page
/// can default to light or dark by its picture (COVER-PLAN §3). Always from a
/// picture already downloaded – [readLightness] resolves the same provider
/// the picture is drawn with, so it is the same download, never a second one.

/// A picture at least this light (0–1, the mean of its 8×8 shrink) is a
/// light picture; anything darker is dark. Most daylight photos sit below it,
/// so only a picture that is mostly bright (snow, a white table, a pale sky)
/// counts as light.
const double kLightPictureFrom = 0.6;

/// The mean lightness of [image], 0 (black) to 1 (white), read off an 8×8
/// shrink of it. null when the pixels cannot be read (a picture the web
/// browser will not let the page read).
Future<double?> pictureLightness(ui.Image image) async {
  const n = 8;
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Rect.fromLTWH(0, 0, n.toDouble(), n.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final small = await picture.toImage(n, n);
  picture.dispose();
  try {
    final data = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    var sum = 0.0;
    for (var i = 0; i < n * n; i++) {
      final r = data.getUint8(i * 4);
      final g = data.getUint8(i * 4 + 1);
      final b = data.getUint8(i * 4 + 2);
      sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    }
    return sum / (n * n);
  } finally {
    small.dispose();
  }
}

/// [provider]'s picture's lightness, once it has loaded; null when it will
/// not load or cannot be read. Always answers later, never inside the call,
/// so a caller may start it from a build.
Future<double?> readLightness(ImageProvider provider) => _readPicture(provider, pictureLightness);

/// [provider]'s picture read by [read], once it has loaded; null when it will
/// not load or cannot be read.
Future<T?> _readPicture<T>(ImageProvider provider, Future<T?> Function(ui.Image) read) {
  final done = Completer<T?>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      read(info.image)
          .catchError((Object _) => null)
          .then((v) {
            if (!done.isCompleted) done.complete(v);
          })
          .whenComplete(info.dispose);
    },
    onError: (Object _, StackTrace? _) {
      stream.removeListener(listener);
      scheduleMicrotask(() {
        if (!done.isCompleted) done.complete(null);
      });
    },
  );
  stream.addListener(listener);
  return done.future;
}

/// THE PHOTO'S OWN TWO COLOURS (Journey 17: no look kept the picture's mood),
/// for the "From your photo" look: the accent is the picture's strongest
/// colour, the second accent its strongest colour of another hue, each lifted
/// to a colour a button can wear. Read off a 12×12 shrink, by hue, each pixel
/// weighed by how vivid it is. null when the picture has no colour to speak
/// of (a grey street, a black-and-white portrait) or cannot be read.
Future<({String accent, String accent2})?> pictureAccents(ui.Image image) async {
  const n = 12;
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Rect.fromLTWH(0, 0, n.toDouble(), n.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final small = await picture.toImage(n, n);
  picture.dispose();
  try {
    final data = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    // The picture's own pixels, not a colour of the design.
    final pixels = [
      for (var i = 0; i < n * n; i++)
        Color.from(alpha: 1, red: data.getUint8(i * 4) / 255, green: data.getUint8(i * 4 + 1) / 255, blue: data.getUint8(i * 4 + 2) / 255),
    ];
    return accentsOf(pixels);
  } finally {
    small.dispose();
  }
}

/// The picking rule of [pictureAccents], on plain colours, so a test can
/// hold it without decoding a picture.
({String accent, String accent2})? accentsOf(List<Color> pixels) {
  const bins = 12;
  final weight = List<double>.filled(bins, 0);
  final members = List.generate(bins, (_) => <HSVColor>[]);
  for (final c in pixels) {
    final hsv = HSVColor.fromColor(c);
    // Greys and near-blacks say nothing about the picture's colour.
    if (hsv.saturation < 0.22 || hsv.value < 0.22) continue;
    final b = (hsv.hue / (360 / bins)).floor() % bins;
    weight[b] += hsv.saturation * hsv.value;
    members[b].add(hsv);
  }
  final order = List.generate(bins, (i) => i)..sort((a, b) => weight[b].compareTo(weight[a]));
  final first = order.first;
  if (weight[first] <= 0) return null;
  // The second hue at least two bins round the wheel, else a darker first.
  int? second;
  for (final b in order.skip(1)) {
    final apart = (b - first).abs();
    if (weight[b] > 0 && apart >= 2 && apart <= bins - 2) {
      second = b;
      break;
    }
  }
  HSVColor mean(List<HSVColor> cs) {
    // Hue by its vector mean, so reds either side of 0° do not average to cyan.
    var x = 0.0, y = 0.0, s = 0.0, v = 0.0;
    for (final c in cs) {
      final r = c.hue * math.pi / 180;
      x += math.cos(r);
      y += math.sin(r);
      s += c.saturation;
      v += c.value;
    }
    final hue = (math.atan2(y, x) * 180 / math.pi + 360) % 360;
    return HSVColor.fromAHSV(1, hue, s / cs.length, v / cs.length);
  }

  // Lifted to something a button can wear: vivid enough, never neon or mud.
  String wearable(HSVColor c) {
    final lifted = HSVColor.fromAHSV(1, c.hue, c.saturation.clamp(0.55, 0.9), c.value.clamp(0.55, 0.85)).toColor();
    final argb = lifted.toARGB32() & 0xFFFFFF;
    return '#${argb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  final a = mean(members[first]);
  final b = second != null ? mean(members[second]) : HSVColor.fromAHSV(1, a.hue, a.saturation, (a.value * 0.6).clamp(0.0, 1.0));
  return (accent: wearable(a), accent2: wearable(b));
}

/// [provider]'s picture's two colours ([pictureAccents]); null when none.
Future<({String accent, String accent2})?> readAccents(ImageProvider provider) => _readPicture(provider, pictureAccents);

/// "light" | "dark" for a lightness, or null for none.
String? toneOf(double? lightness) =>
    lightness == null ? null : (lightness >= kLightPictureFrom ? 'light' : 'dark');
