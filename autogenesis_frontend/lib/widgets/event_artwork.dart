import 'package:flutter/material.dart';

import '../models/build.dart';
import '../services/photo_urls.dart';
import 'house_palette.dart';
import 'motif_background.dart';

/// AN EVENT'S OWN ARTWORK, drawn once for every surface that shows it.
///
/// The platform generates a motif for every event — SVG, platform-owned, the
/// same artwork that dresses the page's hero, the share card and the event
/// email. It reaches a client as `{surface, accent, ink, card | photo,
/// display}` through `Autogenesis.Archive.art/1`, and the precedence between
/// a photograph and the generated card is decided THERE, server-side, so no
/// surface has to know the rules.
///
/// ONE WIDGET because the memories grid and the home rail draw the same
/// artwork for the same events, and two copies is how they come to look
/// different — which is the reason `MemoryTile` was made public in the first
/// place. The grid tile now draws through this, and so does the rail's cover
/// band and its row thumbnails.
///
/// THE FALLBACK IS THE POINT. `wall_art/1` simply omits a build with nothing
/// to draw, so `art` is null far more often than not — a brand new event, a
/// page whose host chose no motif, and every row before the artwork call has
/// come back. Then this draws the event's emoji on its resolved ground, which
/// is what the rail drew before there was any artwork at all. Nothing is ever
/// blank, and nothing waits.
class EventArtwork extends StatelessWidget {
  const EventArtwork({
    super.key,
    required this.event,
    required this.art,
    this.borderRadius,
    this.glyphSize = 34,
    this.fit = BoxFit.cover,
    this.labelled = true,
  });

  final Build event;

  /// UX-AUDIT-4 M6 — whether a screen reader hears this drawing as the event's
  /// title. False where the title is already written right beside it (a grid
  /// tile's caption), so it is not said twice; the drawing is then left out.
  final bool labelled;

  /// One entry from `list_archive_art`, or null while it is on its way — and
  /// null for good on an event with nothing to draw.
  final Map<String, dynamic>? art;

  /// The corners this drawing is clipped to. Defaults to a 14pt round — the
  /// grid tile's. The rail's cover band passes a partial radius, because it
  /// meets the card's text block on one side and must not round away from it.
  final BorderRadius? borderRadius;

  final double glyphSize;
  final BoxFit fit;

  static Color? hex(Object? v) {
    final s = '${v ?? ''}'.trim();
    if (!s.startsWith('#') || (s.length != 7 && s.length != 4)) return null;
    final full =
        s.length == 4 ? '#${s[1]}${s[1]}${s[2]}${s[2]}${s[3]}${s[3]}' : s;
    final n = int.tryParse(full.substring(1), radix: 16);
    return n == null ? null : Color(0xFF000000 | n);
  }

  Widget _face() {
    final card = art?['card'];
    final photo = art?['photo'];
    if (photo is String && photo.isNotEmpty) {
      // Drawn as a 48pt rail row AND as the rail's full-width cover band, so
      // the size decides: the grid thumbnail where it is crisp, the original
      // where the drawing is wide (services/photo_urls.dart).
      final at = coverAlignment(art?['focus']) ?? Alignment.center;
      return LayoutBuilder(
        // Zoomed about its point and tinted as the page draws it (COVER-PLAN
        // §5) – the server sends both with the home's artwork.
        builder: (context, box) => dressCover(
          Image.network(
            photoUrlFor(
              photo,
              box.maxWidth > box.maxHeight ? box.maxWidth : box.maxHeight,
              MediaQuery.devicePixelRatioOf(context),
            ),
            fit: fit,
            // The photo's point (`CoverFocus`, Sep 27 2026): the home's cards and
            // the opening screen keep the part the event page keeps.
            alignment: at,
            errorBuilder: (_, __, ___) => _glyph(),
          ),
          alignment: at,
          zoom: coverZoom(art?['focus']),
          tint: art?['tint'],
        ),
      );
    }
    if (card is String && card.isNotEmpty) return MotifPreview(svg: card);
    return _glyph();
  }

  Widget _glyph() => Center(
        child: Text(
          (event.icon ?? '').isEmpty ? '📅' : event.icon!,
          style: TextStyle(fontSize: glyphSize),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ground = hex(art?['surface']) ?? cs.surfaceContainerHighest;

    // A picture OF an event is spoken as the event's title; the glyph, the
    // motif and the display word inside it are drawing.
    final title = (event.title ?? '').trim();
    final drawn = _edged(context, _drawn(ground));
    if (!labelled || title.isEmpty) return ExcludeSemantics(child: drawn);
    return Semantics(
      container: true,
      image: true,
      label: title,
      excludeSemantics: true,
      child: drawn,
    );
  }

  /// THE COVER EDGE (HOUSE-PALETTE-PLAN, fix 2): a 1px inner line, so a pale
  /// cover keeps its shape on a white card – and a dark one on black.
  Widget _edged(BuildContext context, Widget child) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: borderRadius ?? BorderRadius.circular(14),
          border: Border.all(color: context.house.coverEdge),
        ),
        child: child,
      );

  Widget _drawn(Color ground) {
    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.circular(14),
      child: Container(
        // A called-off event is quieter. Carried in ONE place — the artwork's
        // own opacity — rather than in a greyed palette, so the occasion still
        // reads as itself.
        color: ground,
        child: Opacity(
          opacity: event.cancelled ? 0.45 : 0.88,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _face(),
              // THE EVENT'S OWN WORD. A host who typed "40th" onto their
              // artwork sees it on the page and on the share card, and this
              // draws it here too. The server sends the declaration and the
              // colour it resolved; the platform draws the string, so the
              // artwork itself still contains no text. Absent over a
              // photograph, which the server refuses because it cannot
              // promise legibility against somebody's snap.
              if (art?['display'] is Map)
                MotifDisplay(
                  display: art!['display'] as Map,
                  color: hex((art!['display'] as Map)['color']),
                ),
              // GIPHY's mark, a condition of their free tier wherever their
              // picture shows (Cover.attribution/1) – the page carried it and
              // this did not (walk, Sep 22 2026). Bottom left: the rail's chip
              // owns the top right. Only where it can be read; a row
              // thumbnail is smaller than the mark.
              if (coverNeedsGiphyMark('${art?['photo'] ?? ''}'))
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, box) => box.maxWidth < 160
                        ? const SizedBox.shrink()
                        : const Align(
                            alignment: Alignment.bottomLeft,
                            child: Padding(
                              padding: EdgeInsets.all(8),
                              child: GiphyMark(),
                            ),
                          ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
