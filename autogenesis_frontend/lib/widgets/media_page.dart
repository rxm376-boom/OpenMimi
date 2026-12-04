// ONE PICTURE OR ONE CLIP, full screen, on black — the page every viewer
// shows: the event's photos, the memory, the album.
//
// A CLIP SHOWS ITS STILL FIRST. Mounting a player for every page a PageView
// builds would start a web view per swipe; the still is what a contact sheet
// already showed, and one tap swaps in the player (Stream's own, the same one
// VideoEmbed plays, so a phone's .mov plays on every device).

import 'package:flutter/material.dart';

import '../services/accessibility.dart';
import '../services/photo_urls.dart';
import '../renderer/media_embed_stub.dart'
    if (dart.library.js_interop) '../renderer/media_embed_web.dart'
    as media_embed;

class MediaPage extends StatefulWidget {
  const MediaPage({
    super.key,
    required this.item,
    this.accent = Colors.white24,
    this.semanticLabel,
  });

  /// `{url, kind, poster?}`.
  final Map<String, dynamic> item;
  final Color accent;

  /// UX-AUDIT-4 M6 — what a screen reader says for this picture. Defaults to
  /// the shared sentence ("Photo, Saturday 13 September") WITHOUT the caption,
  /// because every viewer writes the caption under the picture and it would
  /// otherwise be said twice. A caller with a better answer passes it (the
  /// memory's fallback cover is the event's own picture, so its title).
  final String? semanticLabel;

  @override
  State<MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<MediaPage> {
  bool _playing = false;

  @override
  void didUpdateWidget(covariant MediaPage old) {
    super.didUpdateWidget(old);
    if (old.item['url'] != widget.item['url']) _playing = false;
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.item['url']?.toString() ?? '';
    final kind = widget.item['kind']?.toString() ?? 'image';
    final label = widget.semanticLabel ?? mediaSemanticLabel(widget.item, caption: false);

    if (kind == 'video') return _video(url, label);

    // The label sits OUTSIDE the Image: Image drops its own semantics while it
    // loads and when it fails (the builders replace it), and a picture still
    // on its way is still that picture to somebody listening.
    return Semantics(
      container: true,
      image: true,
      label: label,
      child: Center(
      child: Image.network(
        // The viewing size, not the original (MEDIA-AUDIT S1): a screen's
        // worth of picture instead of the camera's. Save keeps the original.
        viewUrl(url),
        excludeFromSemantics: true,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, color: Colors.white24, size: 34),
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return _spinner();
        },
      ),
      ),
    );
  }

  Widget _spinner() => Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: widget.accent),
        ),
      );

  Widget _video(String url, String label) {
    if (_playing) {
      return Semantics(
        container: true,
        label: label,
        child: LayoutBuilder(
        builder: (context, box) => Center(
          child: media_embed.buildVideoView(url, box.maxHeight.isFinite ? box.maxHeight : 360),
        ),
        ),
      );
    }

    final poster = widget.item['poster']?.toString() ?? '';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _playing = true),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // M6: what the clip is, as its own node – the play control below
          // stays a separate button, so a reader hears "Video, Saturday
          // 13 September" and then "Play video, button", not one run-on.
          Semantics(
            container: true,
            image: true,
            label: label,
            child: poster.isEmpty
                ? const SizedBox.expand()
                : Center(
                    child: Image.network(
                      poster,
                      excludeFromSemantics: true,
                      fit: BoxFit.contain,
                      // A clip still processing has no still yet; the play
                      // button alone says what this is.
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  ),
          ),
          Center(
            child: Semantics(
              button: true,
              label: 'Play video',
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 40),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
