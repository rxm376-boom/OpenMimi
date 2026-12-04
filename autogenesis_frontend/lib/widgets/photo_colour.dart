// EVENT-PAGE-PLAN §2 – COLOURS FROM THE HOST'S PICTURE.
//
// A host who puts their own photo at the top of the event gets its colour
// OFFERED as the event's accent: one swatch, one tap, and the page, its
// buttons and its share card wear it. Offered, never applied by itself – the
// host may have chosen their colours on purpose, and a photo of a brown table
// should not quietly repaint a brand.
//
// Legibility is not this widget's job and cannot be broken by it: every text
// colour drawn on the accent is picked by measured contrast against whatever
// the accent is (DesignTokens.onAccent / inkOn, Motif.Palette.ink_on on the
// server), so any colour a photo produces stays readable.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import 'mimi_ui.dart';

/// The picture's most characteristic colour, or null when it has none worth
/// offering (a black-and-white photo, a picture that will not load).
///
/// Reads a 48px copy of the picture and votes: pixels are grouped by hue, a
/// group's weight is how many pixels it holds times how vivid they are, and
/// the winning group's average is the answer – nudged into a range that can
/// carry a button (never near-white, never near-black).
Future<Color?> photoAccent(String url) async {
  try {
    final provider = ResizeImage(CachedNetworkImageProvider(url), width: 48, height: 48, policy: ResizeImagePolicy.fit);
    final image = await _resolve(provider).timeout(const Duration(seconds: 8));
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    return accentFromPixels(data.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

Future<ui.Image> _resolve(ImageProvider provider) {
  final done = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!done.isCompleted) done.complete(info.image.clone());
      stream.removeListener(listener);
    },
    onError: (e, st) {
      if (!done.isCompleted) done.completeError(e, st);
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);
  return done.future;
}

/// The vote itself, over raw RGBA bytes – public so it can be tested without
/// a picture.
Color? accentFromPixels(List<int> rgba) {
  const buckets = 24; // 15° of hue each
  final weight = List<double>.filled(buckets, 0);
  final sumH = List<double>.filled(buckets, 0);
  final sumS = List<double>.filled(buckets, 0);
  final sumL = List<double>.filled(buckets, 0);
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 128) continue; // transparent
    final hsl = HSLColor.fromColor(Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]));
    // Greys, near-whites and near-blacks say nothing about the picture's colour.
    if (hsl.saturation < 0.25 || hsl.lightness < 0.12 || hsl.lightness > 0.9) continue;
    final b = (hsl.hue / (360 / buckets)).floor() % buckets;
    final w = hsl.saturation;
    weight[b] += w;
    sumH[b] += hsl.hue * w;
    sumS[b] += hsl.saturation * w;
    sumL[b] += hsl.lightness * w;
  }
  var best = -1;
  for (var b = 0; b < buckets; b++) {
    if (weight[b] > 0 && (best < 0 || weight[b] > weight[best])) best = b;
  }
  // Too little colour to be the picture's own: a few vivid pixels in a grey
  // photo are not its colour.
  final total = rgba.length / 4;
  if (best < 0 || weight[best] < total * 0.02) return null;
  final w = weight[best];
  return HSLColor.fromAHSL(
    1,
    sumH[best] / w,
    (sumS[best] / w).clamp(0.35, 0.85),
    (sumL[best] / w).clamp(0.32, 0.62),
  ).toColor();
}

String hexOf(Color c) {
  final r = (c.r * 255).round().clamp(0, 255);
  final g = (c.g * 255).round().clamp(0, 255);
  final b = (c.b * 255).round().clamp(0, 255);
  return '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();
}

/// The offer: the picture's colour as a swatch and "Use this colour", or –
/// once the event wears it – a quiet line saying so. Draws nothing for a
/// picture with no colour to offer.
class PhotoColourOffer extends StatefulWidget {
  const PhotoColourOffer({
    super.key,
    required this.url,
    required this.currentAccent,
    required this.onUse,
    this.buildId,
  });

  final String url;

  /// The event's accent now (`#RRGGBB`), to tell "offered" from "in use".
  final String? currentAccent;

  /// Stage the colour as the event's accent (the theme path the colour wells
  /// already use). Returns whether it took.
  final Future<bool> Function(String hex) onUse;

  final int? buildId;

  @override
  State<PhotoColourOffer> createState() => _PhotoColourOfferState();
}

class _PhotoColourOfferState extends State<PhotoColourOffer> {
  static final Map<String, Color?> _cache = {};
  Color? _colour;
  bool _read = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PhotoColourOffer old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _read = false;
      _colour = null;
      _load();
    }
  }

  Future<void> _load() async {
    final url = widget.url;
    final c = _cache.containsKey(url) ? _cache[url] : await photoAccent(url);
    _cache[url] = c;
    if (!mounted || url != widget.url) return;
    setState(() {
      _colour = c;
      _read = true;
    });
    if (c != null) {
      FunnelClient.instance.track('photo_colour_offered', buildId: widget.buildId);
    }
  }

  Future<void> _use() async {
    final c = _colour;
    if (c == null || _busy) return;
    setState(() => _busy = true);
    final ok = await widget.onUse(hexOf(c));
    if (!mounted) return;
    setState(() => _busy = false);
    FunnelClient.instance.track('photo_colour_applied', buildId: widget.buildId, props: {'ok': ok});
  }

  @override
  Widget build(BuildContext context) {
    final c = _colour;
    if (!_read || c == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final inUse = (widget.currentAccent ?? '').toUpperCase() == hexOf(c);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: c,
              shape: BoxShape.circle,
              border: Border.all(color: cs.outlineVariant),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              inUse ? "The event wears the picture's colour" : "The picture's colour",
              style: TextStyle(fontSize: MimiType.rowLine, color: cs.onSurfaceVariant),
            ),
          ),
          if (!inUse)
            TextButton(
              onPressed: _busy ? null : _use,
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('Use this colour'),
            ),
        ],
      ),
    );
  }
}
