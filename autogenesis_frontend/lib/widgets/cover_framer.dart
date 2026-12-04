// THE PHOTO'S FRAME, IN THE HOST'S HANDS (owner, Sep 27 2026).
//
// The host's photo has one shape on every surface (short 3:1, medium 2:1,
// tall 3:2), and a shape is not a frame: a portrait picture at 2:1 loses over
// half its height. Mimi finds the part of the picture an eye goes to on her own
// (`Autogenesis.CoverFocus`); this is the host's say – the photo drawn at the
// event's own shape, dragged to choose what stays in it. Let go and it is
// saved (it waits for Save, like the height); "Let Mimi choose" hands it back.
//
// ZOOM (COVER-PLAN §5, owner Sep 28 2026): a slider under the frame closes in
// on the point, 1 to 3 – every surface scales the photo about it.


import 'package:flutter/material.dart';

import 'mimi_ui.dart';
import 'motif_background.dart' show coverAlignment, coverTintFilter, coverZoom;

class CoverFramer extends StatefulWidget {
  const CoverFramer({
    super.key,
    required this.url,
    required this.aspect,
    required this.onSave,
    this.focus,
    this.by,
    this.onAuto,
    this.enabled = true,
    this.tint,
  });

  /// The cover's tint in the event's colours ([coverTintFor]), so the frame
  /// shows the photo the way the event does (COVER-PLAN §5). Null: none.
  final Map? tint;

  final String url;

  /// The event's photo shape, width / height.
  final double aspect;

  /// `artwork.cover_focus` – `{x, y}` 0–1 – or null (the centre).
  final Map? focus;

  /// Who chose it: "host", "auto" or null.
  final String? by;

  /// The point and the zoom, when the host lets go of either.
  final Future<void> Function(double x, double y, double zoom) onSave;

  /// Hand the frame back to Mimi. Null: no link.
  final Future<void> Function()? onAuto;

  final bool enabled;

  @override
  State<CoverFramer> createState() => _CoverFramerState();
}

class _CoverFramerState extends State<CoverFramer> {
  late Alignment _at = coverAlignment(widget.focus) ?? Alignment.center;
  late double _zoom = coverZoom(widget.focus);
  Size? _picture;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool _dragging = false;

  @override
  void didUpdateWidget(CoverFramer old) {
    super.didUpdateWidget(old);
    // The server's answer (or Mimi's own point arriving) moves the frame –
    // never while a finger is on it.
    if (!_dragging && old.focus != widget.focus) {
      _at = coverAlignment(widget.focus) ?? Alignment.center;
      _zoom = coverZoom(widget.focus);
    }
    if (old.url != widget.url) _resolve();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream == null) _resolve();
  }

  // The picture's own size, for how far a drag moves the frame.
  void _resolve() {
    if (_listener != null) _stream?.removeListener(_listener!);
    final stream = NetworkImage(widget.url).resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      if (mounted) setState(() => _picture = Size(info.image.width.toDouble(), info.image.height.toDouble()));
    }, onError: (_, __) {});
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  @override
  void dispose() {
    if (_listener != null) _stream?.removeListener(_listener!);
    super.dispose();
  }

  // How far the picture overflows a w×h frame it covers, in the frame's pixels.
  // Before its size is known, the frame's own size stands in, so a drag always
  // moves something.
  Offset _overflow(double w, double h) {
    final p = _picture;
    if (p == null || p.width <= 0 || p.height <= 0) return Offset(w, h);
    final scale = ((w / p.width) > (h / p.height) ? w / p.width : h / p.height) * _zoom;
    return Offset(p.width * scale - w, p.height * scale - h);
  }

  void _drag(DragUpdateDetails d, double w, double h) {
    final over = _overflow(w, h);
    setState(() {
      // A finger moving right shows more of the left: the frame goes left.
      final x = over.dx > 0 ? (_at.x - 2 * d.delta.dx / over.dx) : _at.x;
      final y = over.dy > 0 ? (_at.y - 2 * d.delta.dy / over.dy) : _at.y;
      _at = Alignment(x.clamp(-1.0, 1.0), y.clamp(-1.0, 1.0));
    });
  }

  Widget _tinted(Widget picture) {
    final filter = coverTintFilter(widget.tint);
    return filter == null ? picture : ColorFiltered(colorFilter: filter, child: picture);
  }

  Future<void> _let() async {
    _dragging = false;
    await widget.onSave((_at.x + 1) / 2, (_at.y + 1) / 2, _zoom);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final line = switch (widget.by) {
      'host' => 'Your framing – the event, the home and the opening screen keep this part.',
      'auto' => 'Mimi framed it around what stands out. Drag to change it.',
      _ => 'Drag the photo to choose what stays in the frame.',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            final h = w / widget.aspect;
            return GestureDetector(
              key: const ValueKey('cover-framer'),
              onPanStart: widget.enabled ? (_) => _dragging = true : null,
              onPanUpdate: widget.enabled ? (d) => _drag(d, w, h) : null,
              onPanEnd: widget.enabled ? (_) => _let() : null,
              child: MouseRegion(
                cursor: widget.enabled ? SystemMouseCursors.move : MouseCursor.defer,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Transform.scale(
                          scale: _zoom,
                          alignment: _at,
                          child: _tinted(
                            Image.network(
                              widget.url,
                              fit: BoxFit.cover,
                              alignment: _at,
                              errorBuilder: (_, __, ___) => ColoredBox(color: cs.surfaceContainerHighest),
                            ),
                          ),
                        ),
                        const Positioned(
                          right: 8,
                          bottom: 8,
                          child: DecoratedBox(
                            decoration: BoxDecoration(color: kMimiScrim, shape: BoxShape.circle),
                            child: Padding(
                              padding: EdgeInsets.all(6),
                              child: Icon(Icons.open_with_rounded, size: 16, color: Colors.white),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        Row(
          children: [
            Icon(Icons.zoom_out, size: 18, color: cs.onSurfaceVariant),
            Expanded(
              child: Slider(
                key: const ValueKey('cover-framer-zoom'),
                value: _zoom,
                min: 1,
                max: 3,
                semanticFormatterCallback: (v) => 'Zoom ${v.toStringAsFixed(1)} times',
                onChanged: widget.enabled ? (v) => setState(() => _zoom = v) : null,
                onChangeStart: widget.enabled ? (_) => _dragging = true : null,
                onChangeEnd: widget.enabled ? (_) => _let() : null,
              ),
            ),
            Icon(Icons.zoom_in, size: 18, color: cs.onSurfaceVariant),
          ],
        ),
        Text(line, style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant)),
        if (widget.by == 'host' && widget.onAuto != null)
          Align(
            alignment: Alignment.centerLeft,
            child: MimiLink(
              key: const ValueKey('cover-framer-auto'),
              label: 'Let Mimi choose',
              onPressed: widget.enabled ? () => widget.onAuto!() : null,
            ),
          ),
      ],
    );
  }
}
