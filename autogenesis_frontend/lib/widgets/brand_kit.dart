// BRAND (owner, Sep 22 2026) — a host's logo and colours, the app half.
//
// The server keeps ONE map on the account (`Autogenesis.Brand`): the logo, a
// version of it for dark backgrounds, up to two colours, and whether new events
// start in them. This file is everything the app does with it:
//
//   * READING COLOURS OUT OF A PICTURE — exact ones. `photo_colour.dart` reads
//     ONE colour from an event's cover and nudges it into a range that can
//     carry a button; a brand navy nudged lighter is not the brand, and the
//     renderer already keeps every text colour readable on any accent
//     (DesignTokens.onAccent), so nothing here nudges.
//   * THE COLOUR-PAIR PICKER — a prompt, like the colour wheel beside it: the
//     colours found in the picture, a main and a second slot, any colour.
//   * LOGO UPLOAD — the original file, never resized on the device (a resize
//     re-encodes, and a re-encoded PNG can lose the see-through background a
//     logo depends on).
//   * THE BRAND CARD in Profile settings, and the "From a picture" / "Your
//     brand" doors the look controls use (theme_token_controls.dart).

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image_picker/image_picker.dart';

import '../adaptive_modal.dart';
import '../services/funnel_client.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';
import 'photo_colour.dart' show hexOf;
import 'wheel_color_picker.dart';
import 'house_palette.dart';
import '../services/host_scope.dart';

// ── reading colours ───────────────────────────────────────────────────────────

/// The side of the square a picture is read at. Big enough that a thin
/// wordmark keeps its own colour instead of blurring into its background.
const _readSize = 160;

/// How close two colours must be (RGB distance) to count as one.
const _sameColour = 36.0;

double _dist(int r1, int g1, int b1, int r2, int g2, int b2) {
  final dr = (r1 - r2).toDouble(), dg = (g1 - g2).toDouble(), db = (b1 - b2).toDouble();
  return math.sqrt(dr * dr + dg * dg + db * db);
}

/// Up to [max] colours a picture is MADE of, most characteristic first, as
/// the exact colours it contains — for a logo, its brand colours.
///
/// Public so it can be tested without a picture. [rgba] is raw RGBA,
/// [width] × [height] pixels.
///
///   1. PAPER GOES FIRST. When most of the picture's edge is one colour AND
///      that colour is white or a light grey, it is the paper the logo was
///      drawn on, and every pixel close to it is set aside. A COLOURED edge is
///      kept (owner, Sep 24 2026 – WALK-LOG journey 7): a navy badge with
///      gold letters is a navy-and-gold brand, and it offered gold, a second
///      gold and three blends, never the navy. Offering a colour the host
///      removes in one tap is the safe side; a colour never offered cannot be
///      picked. See-through pixels are always set aside.
///   2. What remains is counted in small buckets and merged greedily from the
///      commonest down, so a flat colour and its anti-aliased edge become one.
///      Each group keeps the colour of its commonest bucket, which on a flat
///      logo IS the exact colour.
///   3. Groups are ranked by size, weighted toward colour over grey (a black
///      wordmark still ranks when it is most of the logo), and anything under
///      1.5% of the picture, or near-white, is dropped.
List<Color> brandPaletteFromPixels(List<int> rgba, int width, int height, {int max = 5}) {
  final n = width * height;
  if (n <= 0 || rgba.length < n * 4) return const [];

  int bin(int i) => ((rgba[i] >> 3) << 10) | ((rgba[i + 1] >> 3) << 5) | (rgba[i + 2] >> 3);

  // 1. The edge's commonest colour, when it is most of the edge.
  final edge = <int, List<int>>{}; // bin → [count, r, g, b]
  var edgeSeen = 0;
  void edgeAt(int x, int y) {
    final i = (y * width + x) * 4;
    if (rgba[i + 3] < 200) return;
    edgeSeen++;
    final e = edge.putIfAbsent(bin(i), () => [0, 0, 0, 0]);
    e[0]++;
    e[1] += rgba[i];
    e[2] += rgba[i + 1];
    e[3] += rgba[i + 2];
  }

  for (var x = 0; x < width; x++) {
    edgeAt(x, 0);
    if (height > 1) edgeAt(x, height - 1);
  }
  for (var y = 1; y < height - 1; y++) {
    edgeAt(0, y);
    if (width > 1) edgeAt(width - 1, y);
  }
  List<int>? backdrop;
  if (edgeSeen > 0 && edge.isNotEmpty) {
    final top = edge.values.reduce((a, b) => a[0] >= b[0] ? a : b);
    if (top[0] >= edgeSeen * 0.5) {
      final edgeColour = [top[1] ~/ top[0], top[2] ~/ top[0], top[3] ~/ top[0]];
      final hsl = HSLColor.fromColor(Color.fromARGB(255, edgeColour[0], edgeColour[1], edgeColour[2]));
      // Paper only: white or a light grey. A coloured edge is the brand's.
      if (hsl.lightness > 0.85 && hsl.saturation < 0.2) backdrop = edgeColour;
    }
  }

  // 2. Buckets over everything that is not see-through or backdrop. Each
  // bucket keeps its pixel count AND the one exact colour it holds most of —
  // never an average, because a shape's soft edge would pull the average a
  // shade off (#F49D0B for a brand's #F59E0B), and a brand colour a shade off
  // is not the brand.
  final exact = <int, int>{}; // 0xRRGGBB → pixels
  final counts = <int, int>{}; // bin → pixels
  var total = 0;
  for (var i = 0; i + 3 < n * 4; i += 4) {
    if (rgba[i + 3] < 200) continue;
    final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
    if (backdrop != null && _dist(r, g, b, backdrop[0], backdrop[1], backdrop[2]) < _sameColour) continue;
    final rgb = (r << 16) | (g << 8) | b;
    exact[rgb] = (exact[rgb] ?? 0) + 1;
    final k = bin(i);
    counts[k] = (counts[k] ?? 0) + 1;
    total++;
  }
  if (total == 0) return const [];

  final mode = <int, int>{}; // bin → its commonest exact colour
  exact.forEach((rgb, c) {
    final k = (((rgb >> 16) & 0xFF) >> 3) << 10 | (((rgb >> 8) & 0xFF) >> 3) << 5 | ((rgb & 0xFF) >> 3);
    final held = mode[k];
    if (held == null || c > exact[held]!) mode[k] = rgb;
  });

  final ordered = [
    for (final e in counts.entries) [e.value, mode[e.key]!],
  ]..sort((a, b) => b[0].compareTo(a[0]));
  final groups = <List<int>>[]; // [weight, r, g, b] — the commonest bucket's own colour
  for (final e in ordered) {
    final r = (e[1] >> 16) & 0xFF, g = (e[1] >> 8) & 0xFF, b = e[1] & 0xFF;
    var merged = false;
    for (final gr in groups) {
      if (_dist(r, g, b, gr[1], gr[2], gr[3]) < _sameColour) {
        gr[0] += e[0];
        merged = true;
        break;
      }
    }
    if (!merged) groups.add([e[0], r, g, b]);
  }

  // 2b. THE SHADES BETWEEN TWO COLOURS ARE NOT COLOURS. Where gold letters
  // meet a navy ground, the soft edge is a run of in-between shades, and at
  // this reading size they are enough pixels to pass the speck test – the
  // walk's badge offered #D2A317, #81744A and #A48834 beside the real gold.
  // A group lying close to the straight line between two bigger groups is
  // that edge, and is dropped.
  bool between(List<int> g, List<int> a, List<int> b) {
    final ax = b[1] - a[1], ay = b[2] - a[2], az = b[3] - a[3];
    final len2 = (ax * ax + ay * ay + az * az).toDouble();
    if (len2 == 0) return false;
    final t = ((g[1] - a[1]) * ax + (g[2] - a[2]) * ay + (g[3] - a[3]) * az) / len2;
    if (t <= 0.05 || t >= 0.95) return false;
    final px = a[1] + t * ax, py = a[2] + t * ay, pz = a[3] + t * az;
    final dx = g[1] - px, dy = g[2] - py, dz = g[3] - pz;
    return math.sqrt(dx * dx + dy * dy + dz * dz) < 30;
  }

  groups.sort((a, b) => b[0].compareTo(a[0]));
  final kept = <List<int>>[];
  for (final g in groups) {
    var blend = false;
    for (var i = 0; i < kept.length && !blend; i++) {
      for (var j = i + 1; j < kept.length && !blend; j++) {
        blend = between(g, kept[i], kept[j]);
      }
    }
    if (!blend) kept.add(g);
  }

  // 3. Rank, and drop the specks and the near-whites.
  final ranked = <(double, Color)>[];
  for (final gr in kept) {
    if (gr[0] < total * 0.015) continue;
    final c = Color.fromARGB(255, gr[1], gr[2], gr[3]);
    final hsl = HSLColor.fromColor(c);
    if (hsl.lightness > 0.94) continue;
    ranked.add((gr[0] * (0.35 + hsl.saturation), c));
  }
  ranked.sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final r in ranked.take(max)) r.$2];
}

/// Whether a picture is a LIGHT mark on a see-through background — a white
/// wordmark, made for dark pages. A picture with its own background works on
/// any page, so it never counts.
bool isLightMark(List<int> rgba) {
  var opaque = 0, pixels = 0;
  var lum = 0.0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    pixels++;
    if (rgba[i + 3] < 200) continue;
    opaque++;
    lum += (0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2]) / 255;
  }
  if (pixels == 0 || opaque == 0) return false;
  final seeThrough = 1 - opaque / pixels;
  return seeThrough > 0.1 && lum / opaque > 0.8;
}

typedef _Pixels = ({Uint8List rgba, int width, int height});

Future<_Pixels?> _pixelsOfImage(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  return (rgba: data.buffer.asUint8List(), width: image.width, height: image.height);
}

Future<_Pixels?> _pixelsFromBytes(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: _readSize);
    final frame = await codec.getNextFrame();
    return _pixelsOfImage(frame.image);
  } catch (_) {
    return null;
  }
}

Future<_Pixels?> _pixelsFromUrl(String url) async {
  try {
    final provider = ResizeImage(
      CachedNetworkImageProvider(url),
      width: _readSize,
      policy: ResizeImagePolicy.fit,
    );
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
    final image = await done.future.timeout(const Duration(seconds: 8));
    return _pixelsOfImage(image);
  } catch (_) {
    return null;
  }
}

/// The colours in a picture the host just picked (bytes on the device).
Future<List<Color>> paletteFromBytes(Uint8List bytes) async {
  final p = await _pixelsFromBytes(bytes);
  return p == null ? const [] : brandPaletteFromPixels(p.rgba, p.width, p.height);
}

/// The colours in a picture already uploaded (the host's logo).
Future<List<Color>> paletteFromUrl(String url) async {
  final p = await _pixelsFromUrl(url);
  return p == null ? const [] : brandPaletteFromPixels(p.rgba, p.width, p.height);
}

// ── picking a picture ─────────────────────────────────────────────────────────

String _contentTypeOf(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.webp')) return 'image/webp';
  if (n.endsWith('.gif')) return 'image/gif';
  return 'image/jpeg';
}

const _pictureExtensions = ['png', 'jpg', 'jpeg', 'webp', 'gif', 'svg'];

bool _isSvg(String name, Uint8List bytes) {
  if (name.toLowerCase().endsWith('.svg')) return true;
  final head = String.fromCharCodes(bytes.take(512)).toLowerCase();
  return head.contains('<svg');
}

/// An SVG drawn into a PNG, [longEdge] pixels on its long side, keeping its
/// see-through background. Null when the file cannot be drawn.
///
/// WHY ON THE DEVICE. An SVG is a document that can carry script, and the
/// uploads it would live beside are served from our own domain — so the
/// platform never stores one (`Uploads` takes PNG, JPEG, WebP and GIF only).
/// A logo is drawn a few hundred pixels wide at most, so 1200 on the long
/// side stays sharp everywhere it appears, and every reader after this — the
/// colour reading, the renderer, the share card — gets a plain picture.
Future<Uint8List?> svgToPng(Uint8List svg, {double longEdge = 1200}) async {
  try {
    final info = await vg.loadPicture(SvgBytesLoader(svg), null);
    final size = info.size;
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) {
      info.picture.dispose();
      return null;
    }
    final scale = longEdge / math.max(size.width, size.height);
    final w = math.max(1, (size.width * scale).round());
    final h = math.max(1, (size.height * scale).round());
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(scale)
      ..drawPicture(info.picture);
    final image = await recorder.endRecording().toImage(w, h);
    info.picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}

bool get _onDevice =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

Future<({Uint8List bytes, String name})?> _fromPhotos() async {
  final file = await ImagePicker().pickImage(source: ImageSource.gallery);
  if (file == null) return null;
  return (bytes: await file.readAsBytes(), name: file.name.isNotEmpty ? file.name : 'picture.jpg');
}

Future<({Uint8List bytes, String name})?> _fromFiles() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: _pictureExtensions,
    withData: true,
  );
  final file = (result == null || result.files.isEmpty) ? null : result.files.first;
  final bytes = file?.bytes;
  if (file == null || bytes == null) return null;
  return (bytes: bytes, name: file.name.isNotEmpty ? file.name : 'picture.png');
}

/// A picture, as its ORIGINAL bytes — no resize, so a PNG keeps its
/// see-through background. Null when the host backs out.
///
/// [files] is for a LOGO, which often lives as a file (a PNG or an SVG from a
/// designer) rather than in the photo library: on a device the host is asked
/// which, and on the web or a computer the one file dialog takes both. An SVG
/// comes back already drawn into a PNG (`svgToPng`).
Future<({Uint8List bytes, String name})?> pickPictureBytes(
  BuildContext context, {
  bool files = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  ({Uint8List bytes, String name})? picked;
  if (!_onDevice) {
    picked = await _fromFiles();
  } else if (!files) {
    picked = await _fromPhotos();
  } else {
    final where = await showAdaptiveSheet<String>(
      context: context,
      maxWidth: 420,
      showDragHandle: true,
      builder: (_) => const _PickFrom(),
    );
    if (where == null) return null;
    picked = where == 'files' ? await _fromFiles() : await _fromPhotos();
  }
  if (picked == null) return null;
  if (!_isSvg(picked.name, picked.bytes)) return picked;

  final png = await svgToPng(picked.bytes);
  if (png == null) {
    messenger?.showSnackBarCapped(
      const SnackBar(content: Text("Couldn't draw that SVG – try a PNG of your logo.")),
    );
    return null;
  }
  final base = picked.name.replaceAll(RegExp(r'\.svg$', caseSensitive: false), '');
  return (bytes: png, name: '${base.isEmpty ? 'logo' : base}.png');
}

/// Photos or files — the one question a device has to ask about a logo.
class _PickFrom extends StatelessWidget {
  const _PickFrom();

  @override
  Widget build(BuildContext context) {
    Widget choice(String value, IconData icon, String title, String sub) => ListTile(
      leading: Icon(icon, color: context.house.body),
      title: Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: context.house.text)),
      subtitle: Text(sub, style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted)),
      onTap: () => Navigator.of(context).pop(value),
    );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: MimiHeading('Add your logo'),
            ),
            choice('photos', Icons.photo_library_outlined, 'From your photos', 'A picture or a screenshot'),
            choice('files', Icons.folder_open_outlined, 'From your files', 'PNG, JPG or SVG – the file a designer gave you'),
          ],
        ),
      ),
    );
  }
}

// ── the colour-pair picker ────────────────────────────────────────────────────

/// Pick a main colour and (optionally) a second one. [found] are the colours
/// read from a picture, offered first; [current] prefills the slots. Returns
/// `[main]` or `[main, second]` as `#RRGGBB`, or null when the host cancels.
Future<List<String>?> showColourPairPicker(
  BuildContext context, {
  required List<Color> found,
  List<String> current = const [],
  String title = 'Your colours',
  String? foundLabel,
  String confirm = 'Use these',
}) {
  return showDialog<List<String>>(
    context: context,
    builder: (_) => _ColourPairDialog(
      found: found,
      current: current,
      title: title,
      foundLabel: foundLabel,
      confirm: confirm,
    ),
  );
}

Color? _hexColour(String? v) {
  if (v == null) return null;
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(v.trim());
  return m == null ? null : Color(int.parse(m.group(1)!, radix: 16) | 0xFF000000);
}

/// The second colour the platform gives a main colour when nobody chose one —
/// the renderer's own rule (DesignTokens.accentSecondary: the hue turned 35°).
/// Written out rather than left blank, because a blank second colour is
/// dropped by the theme's validator and the OLD one would stay beside the new.
Color derivedSecond(Color main) {
  final hsl = HSLColor.fromColor(main);
  return hsl.withHue((hsl.hue + 35) % 360).toColor();
}

/// Words that stay readable on [c] — the same measured choice the renderer
/// makes for text on an accent.
Color _inkOn(Color c) =>
    ThemeData.estimateBrightnessForColor(c) == Brightness.dark ? Colors.white : const Color(0xFF111111);

class _ColourPairDialog extends StatefulWidget {
  const _ColourPairDialog({
    required this.found,
    required this.current,
    required this.title,
    required this.foundLabel,
    required this.confirm,
  });

  final List<Color> found;
  final List<String> current;
  final String title;
  final String? foundLabel;
  final String confirm;

  @override
  State<_ColourPairDialog> createState() => _ColourPairDialogState();
}

class _ColourPairDialogState extends State<_ColourPairDialog> {
  // Suggested from the picture when it has something to say, else what the
  // host already had.
  late String? _main = widget.found.isNotEmpty
      ? hexOf(widget.found.first)
      : (widget.current.isNotEmpty ? widget.current.first : null);
  late String? _second = widget.found.length > 1
      ? hexOf(widget.found[1])
      : (widget.found.isEmpty && widget.current.length > 1 ? widget.current[1] : null);
  int _slot = 0;

  void _put(String hex) => setState(() {
    if (_slot == 0) {
      _main = hex;
      if (_second == hex) _second = null;
      _slot = 1;
    } else {
      if (hex == _main) return;
      _second = hex;
    }
  });

  Future<void> _any() async {
    final picked = await showWheelColorPicker(
      context,
      initial: _hexColour(_slot == 0 ? _main : _second) ?? context.house.ink,
    );
    if (picked != null) _put(hexOf(picked));
  }

  Widget _slotChip(int index, String label, String? hex) {
    final selected = _slot == index;
    final c = _hexColour(hex);
    return Padding(
      padding: const EdgeInsets.only(right: 16, bottom: 4),
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label colour${hex == null ? ', none' : ''}',
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _slot = index),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c,
                    border: Border.all(
                      color: selected ? context.house.text : context.house.hairline,
                      width: selected ? 2.5 : 1,
                    ),
                  ),
                  child: c == null ? Icon(Icons.add, size: 18, color: context.house.muted) : null,
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: MimiType.body,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                        color: context.house.text,
                      ),
                    ),
                    Text(
                      hex ?? (index == 1 ? 'Matched for you' : 'Pick one'),
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ],
                ),
                if (index == 1 && hex != null)
                  IconButton(
                    tooltip: 'No second colour',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _second = null),
                    icon: Icon(Icons.close, size: 16, color: context.house.muted),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _swatch(Color c) {
    final hex = hexOf(c);
    final inUse = hex == _main || hex == _second;
    return Padding(
      padding: const EdgeInsets.only(right: 8, bottom: 8),
      child: Tooltip(
        message: hex,
        child: InkWell(
          onTap: () => _put(hex),
          borderRadius: BorderRadius.circular(999),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c,
              border: Border.all(
                color: inUse ? context.house.text : context.house.hairline,
                width: inUse ? 2.5 : 1,
              ),
            ),
            child: inUse ? Icon(Icons.check, size: 16, color: _inkOn(c)) : null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final main = _hexColour(_main);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                children: [
                  _slotChip(0, 'Main', _main),
                  _slotChip(1, 'Second', _second),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                widget.found.isEmpty
                    ? 'Pick any colour.'
                    : (widget.foundLabel ?? 'Found in your picture'),
                style: TextStyle(
                  fontSize: MimiType.caption,
                  fontWeight: FontWeight.w700,
                  color: context.house.muted,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final c in widget.found) _swatch(c),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TextButton.icon(
                      onPressed: _any,
                      icon: const Icon(Icons.colorize, size: 16),
                      label: const Text('Any colour…'),
                    ),
                  ),
                ],
              ),
              if (main != null) ...[
                const SizedBox(height: 10),
                // What a guest's button looks like in these colours — the
                // words on it are picked for contrast, as on the event.
                ExcludeSemantics(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                        decoration: BoxDecoration(
                          color: main,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          "I'm going",
                          style: TextStyle(
                            fontSize: MimiType.body,
                            fontWeight: FontWeight.w700,
                            color: _inkOn(main),
                          ),
                        ),
                      ),
                      if (_hexColour(_second) != null) ...[
                        const SizedBox(width: 10),
                        Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: _hexColour(_second),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _main == null
              ? null
              : () => Navigator.of(context).pop([
                  _main!,
                  _second ?? hexOf(derivedSecond(_hexColour(_main)!)),
                ]),
          child: Text(widget.confirm),
        ),
      ],
    );
  }
}

// ── colours from a picture, onto an event ────────────────────────────────────

/// "From a picture": the host picks any picture, sees the colours it is made
/// of, and chooses a main and a second. [onChange] gets ONE partial theme with
/// both keys, so the event repaints once. No upload — the colours are read on
/// the device and the picture goes nowhere.
Future<void> coloursFromPictureFlow(
  BuildContext context, {
  required void Function(Map<String, dynamic> partial) onChange,
  required String door,
  List<String> current = const [],
  int? buildId,
}) async {
  FunnelClient.instance.track('picture_colors_opened', buildId: buildId, props: {'door': door});
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await pickPictureBytes(context);
  if (picked == null || !context.mounted) return;
  final found = await paletteFromBytes(picked.bytes);
  if (!context.mounted) return;
  if (found.isEmpty) {
    messenger?.showSnackBarCapped(
      const SnackBar(content: Text("Couldn't find clear colours in that picture – try another.")),
    );
    return;
  }
  final chosen = await showColourPairPicker(
    context,
    found: found,
    current: current,
    title: 'Colours from your picture',
  );
  if (chosen == null || chosen.isEmpty) return;
  onChange(brandThemePartial(chosen));
  FunnelClient.instance.track(
    'picture_colors_applied',
    buildId: buildId,
    props: {'door': door, 'count': chosen.length},
  );
}

/// The theme partial that puts these colours on an event: always BOTH keys,
/// so an event never keeps an old second colour beside a new main one.
Map<String, dynamic> brandThemePartial(List<String> colours) {
  final main = colours.first;
  final second = colours.length > 1
      ? colours[1]
      : hexOf(derivedSecond(_hexColour(main) ?? kMimiInk));
  return {'accent': main, 'accent2': second};
}

// ── the brand itself ──────────────────────────────────────────────────────────

Future<bool> _saveBrand(
  HostScope svc,
  Map<String, dynamic> patch, {
  ScaffoldMessengerState? messenger,
  List<String> remove = const [],
}) async {
  final next = <String, dynamic>{...svc.brand, ...patch};
  for (final k in remove) {
    next.remove(k);
  }
  try {
    // TEAMS-PLAN §2: a person's account, or a team's (HostScope).
    await svc.saveBrand(next);
    return true;
  } catch (e) {
    messenger?.showSnackBarCapped(SnackBar(content: Text("Couldn't save that – $e")));
    return false;
  }
}

/// Upload a logo into the host's brand. [dark] picks the slot. Returns the
/// hosted address, or null when the host backs out or it fails.
///
/// Two things happen on the way that the host would otherwise have to know to
/// do:
///   * a LIGHT mark on a see-through background (a white wordmark) put in the
///     light slot is made for dark pages — it goes in the dark slot, and the
///     host is told;
///   * the FIRST logo on a brand with no colours opens the colour picker with
///     the logo's own colours, because that is the moment the host has them.
Future<String?> uploadBrandLogo(
  BuildContext context,
  HostScope svc, {
  bool dark = false,
  required String door,
  // WALK-LOG journey 7: the slot and the picked bytes, the moment they are
  // known – so the tile can show the logo at once instead of a blank while
  // the upload and the hosted copy arrive.
  void Function(String slot, Uint8List bytes)? onPicked,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await pickPictureBytes(context, files: true);
  if (picked == null || !context.mounted) return null;

  final pixels = await _pixelsFromBytes(picked.bytes);
  var slot = dark ? 'logo_dark' : 'logo';
  var moved = false;
  if (!dark &&
      pixels != null &&
      isLightMark(pixels.rgba) &&
      '${svc.brand['logo_dark'] ?? ''}'.isEmpty) {
    slot = 'logo_dark';
    moved = true;
  }
  onPicked?.call(slot, picked.bytes);

  final String url;
  try {
    final contentType = _contentTypeOf(picked.name);
    final bytes = await UserChannelService.prepareUploadBytes(picked.bytes, contentType);
    final urls = await svc.requestPromptUploadUrl(picked.name, contentType, 'image', size: bytes.length);
    await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, contentType);
    url = urls['file_url']!;
  } catch (e) {
    messenger?.showSnackBarCapped(SnackBar(content: Text("Couldn't upload that – $e")));
    return null;
  }

  final hadColours = svc.brandColors.isNotEmpty;
  if (!await _saveBrand(svc, {slot: url}, messenger: messenger)) return null;
  FunnelClient.instance.track(
    'brand_logo_saved',
    props: {'slot': slot == 'logo' ? 'light' : 'dark', 'door': door, 'moved': moved},
  );
  if (moved) {
    messenger?.showSnackBarCapped(
      const SnackBar(
        content: Text("That logo is light, so it's saved as your logo for dark backgrounds."),
      ),
    );
  }

  if (!hadColours && pixels != null && context.mounted) {
    await _offerLogoColours(
      context,
      svc,
      brandPaletteFromPixels(pixels.rgba, pixels.width, pixels.height),
      door: door,
    );
  }
  return url;
}

/// A brand's FIRST colours, offered from its logo: the picker with the logo's
/// own colours, saved (and worn by new events) on "Save colours". Nothing for
/// a logo with no colours in it.
Future<void> _offerLogoColours(
  BuildContext context,
  HostScope svc,
  List<Color> found, {
  required String door,
}) async {
  if (found.isEmpty || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final chosen = await showColourPairPicker(
    context,
    found: found,
    title: 'Your brand colours',
    foundLabel: 'Found in your logo',
    confirm: 'Save colours',
  );
  if (chosen == null || chosen.isEmpty || !context.mounted) return;
  final ok = await _saveBrand(svc, {'colors': chosen, 'new_events': true}, messenger: messenger);
  if (ok) {
    FunnelClient.instance.track(
      'brand_colors_saved',
      props: {'source': 'logo', 'door': door, 'count': chosen.length},
    );
  }
}

/// After a logo arrives from somewhere other than this file's own upload
/// (Ask Mimi's brand card): refresh the account, and when the brand has no
/// colours yet, offer the logo's — the same moment the Brand card offers
/// them. [url] is the saved logo.
Future<void> offerColoursFromSavedLogo(
  BuildContext context,
  HostScope svc,
  String url, {
  required String door,
}) async {
  await svc.refreshBrand();
  if (!context.mounted || svc.brandColors.isNotEmpty) return;
  final found = await paletteFromUrl(url);
  if (!context.mounted) return;
  await _offerLogoColours(context, svc, found, door: door);
}

// ── Profile settings ──────────────────────────────────────────────────────────

/// "Your brand" in Profile settings: the logo (and its dark-background
/// version), the brand colours, and whether new events start in them. The
/// house colours: this is the account, not an event.
class BrandCard extends StatefulWidget {
  const BrandCard({super.key, required this.svc, this.showHeading = true});

  /// The person's own account, or a team's (TEAMS-PLAN §2).
  final HostScope svc;

  /// False on its own page in Profile settings, whose title names it.
  final bool showHeading;

  @override
  State<BrandCard> createState() => _BrandCardState();
}

class _BrandCardState extends State<BrandCard> {
  String? _busy;

  // WALK-LOG journey 7: a just-picked logo, drawn from the device's own
  // bytes until the hosted copy is on screen – it used to be a blank tile,
  // then a slow fade, for something the host had just chosen. `_uploading`
  // is the slot those bytes are going to (a light mark picked for the light
  // slot goes to the dark one).
  final Map<String, Uint8List> _local = {};
  String? _uploading;

  Future<void> _run(String what, Future<void> Function() call) async {
    if (_busy != null) return;
    setState(() => _busy = what);
    try {
      await call();
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _removeLogo(String slot) => _run(slot, () async {
    final ok = await _saveBrand(
      widget.svc,
      const {},
      remove: [slot],
      messenger: ScaffoldMessenger.maybeOf(context),
    );
    if (ok) {
      // Its stand-in goes with it, or the tile keeps drawing the old logo.
      if (mounted) setState(() => _local.remove(slot));
      FunnelClient.instance.track(
        'brand_logo_removed',
        props: {'slot': slot == 'logo' ? 'light' : 'dark'},
      );
    }
  });

  Future<void> _pickColours() => _run('colors', () async {
    final brand = widget.svc.brand;
    final light = '${brand['logo'] ?? ''}';
    final logo = light.isNotEmpty ? light : '${brand['logo_dark'] ?? ''}';
    final found = logo.isEmpty ? const <Color>[] : await paletteFromUrl(logo);
    if (!mounted) return;
    final chosen = await showColourPairPicker(
      context,
      found: found,
      current: widget.svc.brandColors,
      title: 'Your brand colours',
      foundLabel: 'Found in your logo',
      confirm: 'Save colours',
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    final first = widget.svc.brandColors.isEmpty;
    final ok = await _saveBrand(
      widget.svc,
      {'colors': chosen, if (first) 'new_events': true},
      messenger: ScaffoldMessenger.maybeOf(context),
    );
    if (ok) {
      FunnelClient.instance.track(
        'brand_colors_saved',
        props: {'source': found.isEmpty ? 'picked' : 'logo', 'door': 'profile', 'count': chosen.length},
      );
    }
  });

  Future<void> _clearColours() => _run('colors', () async {
    await _saveBrand(
      widget.svc,
      const {},
      remove: const ['colors', 'new_events'],
      messenger: ScaffoldMessenger.maybeOf(context),
    );
  });

  Future<void> _setNewEvents(bool on) => _run('new_events', () async {
    final ok = await _saveBrand(
      widget.svc,
      {'new_events': on},
      messenger: ScaffoldMessenger.maybeOf(context),
    );
    if (ok) FunnelClient.instance.track('brand_new_events_set', props: {'on': on});
  });

  Widget _logoSlot({required String slot, required String url, required bool dark}) {
    final busy = _busy == slot;
    final label = dark ? 'For dark backgrounds – optional' : 'For light backgrounds';
    final ground = dark ? const Color(0xFF17171C) : Colors.white;
    final ink = dark ? Colors.white70 : context.house.ink;
    final local = _local[slot];
    Future<void> upload() => _run(slot, () async {
      final saved = await uploadBrandLogo(
        context,
        widget.svc,
        dark: dark,
        door: 'profile',
        onPicked: (to, bytes) {
          if (!mounted) return;
          setState(() {
            _local[to] = bytes;
            _uploading = to;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        // A failed upload leaves nothing to stand in for.
        if (saved == null && _uploading != null) _local.remove(_uploading);
        _uploading = null;
      });
    });

    // Two tiles side by side on a device; one per row once the words are
    // too big for half the card.
    final large = MediaQuery.textScalerOf(context).scale(10) / 10 > 1.3;
    return Padding(
      padding: const EdgeInsets.only(right: 12, bottom: 12),
      child: SizedBox(
        width: large ? double.infinity : 140,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              button: true,
              label: url.isEmpty ? 'Add your logo, ${label.toLowerCase()}' : 'Replace your logo, ${label.toLowerCase()}',
              // excludeSemantics takes the InkWell's tap with it, so the node
              // carries the tap itself – without it a screen reader's
              // double-tap did nothing (WALK-LOG journey 7).
              excludeSemantics: true,
              onTap: _busy != null ? null : upload,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _busy != null ? null : upload,
                // A logo gets a fixed frame to sit in; the empty tile's words
                // may need more room than that at a large text size.
                child: Container(
                  height: (url.isEmpty && local == null) || (busy && local == null) ? null : 88,
                  constraints: const BoxConstraints(minHeight: 88),
                  decoration: BoxDecoration(
                    color: ground,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.house.hairline),
                  ),
                  padding: const EdgeInsets.all(12),
                  alignment: Alignment.center,
                  child: local != null
                      ? Stack(
                          fit: StackFit.expand,
                          children: [
                            url.isEmpty || _uploading == slot
                                ? Image.memory(local, fit: BoxFit.contain, gaplessPlayback: true)
                                : CachedNetworkImage(
                                    imageUrl: url,
                                    fit: BoxFit.contain,
                                    // The picked bytes stand in until the
                                    // hosted copy is drawn – no fade, no gap.
                                    fadeInDuration: Duration.zero,
                                    placeholder: (_, _) => Image.memory(local, fit: BoxFit.contain),
                                    errorWidget: (_, _, _) => Image.memory(local, fit: BoxFit.contain),
                                  ),
                            if (_uploading == slot)
                              Align(
                                alignment: Alignment.bottomRight,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.55),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    'Uploading…',
                                    style: TextStyle(fontSize: MimiType.micro, color: Colors.white, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ),
                          ],
                        )
                      : busy
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: ink),
                        )
                      : url.isEmpty
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.add_photo_alternate_outlined, size: 22, color: ink),
                            const SizedBox(height: 4),
                            Text(
                              dark ? 'Add' : 'Add your logo',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: ink),
                            ),
                          ],
                        )
                      : CachedNetworkImage(
                          imageUrl: url,
                          fit: BoxFit.contain,
                          errorWidget: (_, _, _) => Icon(Icons.broken_image_outlined, color: ink),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(label, style: TextStyle(fontSize: MimiType.caption, color: context.house.muted)),
            if (url.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  foregroundColor: context.house.danger,
                ),
                onPressed: _busy != null ? null : () => _removeLogo(slot),
                child: const Text('Remove'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _colourRow(List<String> colours, bool newEvents) {
    Widget dot(String hex) => Container(
      width: 30,
      height: 30,
      margin: const EdgeInsets.only(right: 8),
      decoration: BoxDecoration(
        color: _hexColour(hex),
        shape: BoxShape.circle,
        border: Border.all(color: context.house.hairline),
      ),
    );
    final busy = _busy != null;

    if (colours.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'No brand colours yet.',
            style: TextStyle(fontSize: MimiType.body, color: context.house.text),
          ),
          const SizedBox(height: 6),
          MimiPill(
            label: 'Choose colours',
            icon: Icons.palette_outlined,
            onPressed: busy ? null : _pickColours,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The swatches ARE the colours (walk, Sep 28 2026: "#F5B700 ·
        // #D2A317" beside them read as a developer's note). A screen reader
        // hears how many.
        Semantics(
          label: '${colours.length} brand colour${colours.length == 1 ? '' : 's'}',
          child: ExcludeSemantics(child: Row(mainAxisSize: MainAxisSize.min, children: [for (final c in colours) dot(c)])),
        ),
        Wrap(
          children: [
            TextButton(
              style: TextButton.styleFrom(foregroundColor: context.house.ink),
              onPressed: busy ? null : _pickColours,
              child: const Text('Change'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: context.house.danger),
              onPressed: busy ? null : _clearColours,
              child: const Text('Clear'),
            ),
          ],
        ),
        // WORDS LEFT, SWITCH RIGHT – every yes/no in the product (the kit's
        // pattern; walk, Sep 28 2026 found it the other way round).
        MergeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Start new events in these colours',
                  style: TextStyle(fontSize: MimiType.body, color: context.house.text),
                ),
              ),
              const SizedBox(width: 10),
              MimiToggle(
                value: newEvents,
                onChanged: busy ? null : _setNewEvents,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _label(String s) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Text(
      s,
      style: TextStyle(
        fontSize: MimiType.caption,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
        color: context.house.muted,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final logo = '${widget.svc.brand['logo'] ?? ''}';
        final logoDark = '${widget.svc.brand['logo_dark'] ?? ''}';
        return MimiCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.showHeading) ...[
                const MimiHeading('Your brand'),
                const SizedBox(height: 4),
              ],
              Text(
                widget.svc.teamId != null
                    ? "The team's logo and colours, ready on every event it hosts. Add the "
                        'logo to an event from Make it yours.'
                    : 'Your logo and colours, ready on every event you run. Add your '
                        'logo to an event from Make it yours.',
                style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
              ),
              _label('LOGO'),
              Wrap(
                children: [
                  _logoSlot(slot: 'logo', url: logo, dark: false),
                  _logoSlot(slot: 'logo_dark', url: logoDark, dark: true),
                ],
              ),
              _label('COLOURS'),
              _colourRow(widget.svc.brandColors, widget.svc.brand['new_events'] == true),
            ],
          ),
        );
      },
    );
  }
}
