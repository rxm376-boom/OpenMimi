// THE EVENT'S PAGE ARTWORK, composed once for every surface that shows a live
// event.
//
// Sep 17 2026. The authed event page assembled this by hand inside
// `miniapp_screen.dart` and the guest page assembled nothing at all: a
// signed-out visitor - which is every share link, every `/<handle>/<event>`,
// every resolved token - got a flat brand-tinted page where the host got the
// composed ground, the hero band and the effect layer. The build payload
// already carried all three to them (`channel_serializer.ex` sends "motif",
// "artwork" and "ground", and the guest-privacy gate touches only `details`
// and `ics_url`); the guest screen simply never read them.
//
// So the composition lives HERE, in one widget both screens wrap their page in,
// rather than in two places that agree today. That is the lesson the backdrop
// treatment taught the same week this was written: a second copy of an answer
// is a second answer, and it drifts.
//
// NOT to be confused with `event_artwork.dart`, which draws an event's
// thumbnail in the memories grid and the home rail from `Archive.art/1`. That
// one is a picture OF an event; this is the room a live event is standing in.
//
// WHAT THIS IS NOT: it draws the viewport layers and provides the scope the
// renderer reads the hero band out of. The ground behind the page's own words
// is [PageGround], which each screen wraps its scrolling area in, because only
// the screen knows where its banners and chrome stop and its page begins.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'motif_background.dart';

// -- reads off the build payload ------------------------------------------
//
// Every one of these is a READ, never a choice: the server settles which motif
// and which of the three grounds an event has, and the client is told. Null at
// every step is the ordinary case - an event made before motifs existed, a
// motif still generating, a spec that failed validation - and null draws
// nothing rather than failing anything.

/// VISUAL-PLAN - the whole `build['motif']` map, for its declared palette.
Map? eventMotifMap(Map? build) {
  final motif = build?['motif'];
  return motif is Map ? motif : null;
}

/// One composed surface of the motif ('hero', 'background', 'effect'), still
/// carrying ROLE NAMES rather than colors - [MotifPaint] substitutes those
/// against the page's own tokens, which is what makes a theme swap a repaint
/// rather than a regenerate.
String? eventMotifSurface(Map? build, String surface) {
  final svg = eventMotifMap(build)?[surface];
  return (svg is String && svg.isNotEmpty) ? svg : null;
}

/// The banner's figure on its own, whole (`Motif.hero_figures/2`, Sep 27
/// 2026): `[{svg, aspect}]`, or null for a motif without one.
List<Map>? eventMotifFigures(Map? build) {
  final list = eventMotifMap(build)?['figures'];
  if (list is! List) return null;
  final out = list.whereType<Map>().toList();
  return out.isEmpty ? null : out;
}

/// MOTION-PLAN section 11 - how this event's drawing moves, from the motif
/// itself. Null for every motif that declares nothing, which is most of them.
Map? eventMotifMotion(Map? build) {
  final motion = eventMotifMap(build)?['motion'];
  return motion is Map ? motion : null;
}

/// EVENT-IMAGE-PLAN section 1 - the one string the platform draws over the
/// artwork.
Map? eventMotifDisplay(Map? build) {
  final display = eventMotifMap(build)?['display'];
  return display is Map ? display : null;
}

/// MOTION-PLAN section 11 - the page ground `Autogenesis.Ground` decided:
/// `{kind, svg | url, treatment, blur}`, or null for a flat page.
Map? eventGroundMap(Map? build) {
  final g = build?['ground'];
  return g is Map ? g : null;
}

/// Which of the three this event got. The client never CHOOSES a ground - it is
/// told - so this only ever reads the answer back.
String? eventGroundKind(Map? build) {
  final k = eventGroundMap(build)?['kind'];
  return k is String ? k : null;
}

/// The band half of an art ground. Null for an image ground: there the picture
/// itself is the band, drawn sharp by [MotifHero] while the ground behind it is
/// the blurred copy.
String? eventGroundBand(Map? build) {
  final b = eventGroundMap(build)?['band'];
  return (b is String && b.isNotEmpty) ? b : null;
}

/// EVENT-IMAGE-PLAN sections 3/4 - the variant, the band height and the host's
/// own picture come as ONE block on the build, not inside the motif: an event
/// can have a picture and no motif at all.
Map? eventArtworkMap(Map? build) {
  final a = build?['artwork'];
  return a is Map ? a : null;
}

double eventHeroHeight(Map? build) {
  final h = eventArtworkMap(build)?['hero_height'];
  return h is num ? h.toDouble() : 132;
}

/// The photo's one shape, width / height (`Motif.cover_aspect/1`, Sep 27
/// 2026), or null from a server before it.
double? eventCoverAspect(Map? build) {
  final a = eventArtworkMap(build)?['cover_aspect'];
  return a is num && a > 0 ? a.toDouble() : null;
}

String? eventCoverImage(Map? build) {
  final url = eventArtworkMap(build)?['cover_image'];
  return (url is String && url.isNotEmpty) ? url : null;
}

/// COVER-PLAN §3 – whether the cover is a light or a dark picture, read once
/// by a host's app and stored with it (`Autogenesis.CoverTone`): "light" |
/// "dark", or null before it has been read or with no photo on top.
String? eventCoverTone(Map? build) {
  if (eventCoverImage(build) == null) return null;
  final t = eventArtworkMap(build)?['cover_tone'];
  return t == 'light' || t == 'dark' ? t as String : null;
}

/// LIGHT OR DARK, FOR THE EVENT (COVER-PLAN §3, owner Sep 28 2026). The
/// host's own choice first – they tapped Mode, and the theme says so
/// (`mode_by: host`) – then the cover's tone, then the theme's mode. Every
/// look sets a mode, so a look's mode never outranks the picture: only the
/// host does. "auto" follows the device, as it always has.
Brightness eventBrightness(BuildContext context, Map? theme, Map? build) {
  final mode = theme?['mode'] is String ? theme!['mode'] as String : 'light';
  final tone = eventCoverTone(build);
  if (theme?['mode_by'] != 'host' && tone != null) {
    return tone == 'dark' ? Brightness.dark : Brightness.light;
  }
  if (mode == 'dark') return Brightness.dark;
  if (mode == 'auto') return MediaQuery.platformBrightnessOf(context);
  return Brightness.light;
}

/// Who took the stock photo on the cover (MEDIA-AUDIT U6, Sep 28 2026):
/// `artwork.cover_credit.name`, or null for anything that owes no credit.
String? eventCoverCredit(Map? build) {
  final c = eventArtworkMap(build)?['cover_credit'];
  final name = c is Map ? c['name'] : null;
  return (name is String && name.trim().isNotEmpty) ? name.trim() : null;
}

/// Whether this event OPENS ON ITS ARTWORK - a hero motif, the host's cover
/// picture, or a band ground.
///
/// It decides one thing on every surface: whether the page starts at the very
/// top, under the status bar and the floating back button, with the band grown
/// by exactly that inset so none of the art it had is spent behind them. A page
/// that opens on text starts below the buttons instead.
bool eventOpensOnArt(Map? build) =>
    eventMotifSurface(build, 'hero') != null ||
    eventCoverImage(build) != null ||
    eventGroundBand(build) != null;

// -- the composition ------------------------------------------------------

/// The event's viewport artwork, with [children] - the whole page, its banners
/// and its pinned chrome - drawn over it.
///
/// The layer order is the design, and it is the authed page's order, kept:
///
///   1. an opaque fill in the page colour, so short content never shows through
///      to white (especially dark mode on web, where the html backdrop is
///      white) and a ground that fails to load leaves the page it would have
///      been rather than a hole;
///   2. the motif's BACKGROUND texture - but only when the ground is not itself
///      a picture. A photo ground is the host's own explicit choice and two
///      full-bleed grounds stacked is nobody's intent. The test is the ground's
///      own KIND, so a cover-derived ground suppresses the texture exactly as a
///      declared one does, and an ART ground does not, because depth and
///      texture are two halves of one drawing;
///   3. the EFFECT layer, above the ground and BELOW the page. Partiful draw
///      theirs on top and it lands on the date field; an event page is a
///      working surface, and decorating it by covering it is the wrong trade.
///      Cards are opaque, so an object passing behind one is hidden rather than
///      showing through as a smudge;
///   4. the page, and everything each screen pins over it. [children] is a list
///      rather than one child because the authed page stacks a good deal above
///      its scrolling body (the draft banner, the capture overlay, the edit
///      chrome) and flattening that into a nested Stack would change its
///      layout for no reason.
class PageArtwork extends StatelessWidget {
  const PageArtwork({
    super.key,
    required this.event,
    required this.tokens,
    required this.children,
    this.heroInset = 0,
    this.theme,
  });

  /// The theme the page wears (the draft's while the host edits), for the
  /// cover's tint and whether it drifts (COVER-PLAN §5) – both theme
  /// settings, so they show on the page the moment they are staged.
  final Map? theme;

  /// `BuildChannelService.build` - the whole payload, read through the
  /// functions above so neither screen decides anything for itself. Named
  /// `event` rather than `build` because a widget field called `build` shadows
  /// `State.build` and will not compile.
  final Map? event;

  final DesignTokens tokens;

  /// Added to the band's drawn height when the page opens on its artwork and
  /// the chrome floats over it, so the art the band had is not spent behind the
  /// status bar and the back button.
  final double heroInset;

  /// Drawn over the artwork, in order, as the remaining children of one Stack.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final payload = event;

    return MotifScope(
      hero: eventMotifSurface(payload, 'hero'),
      motif: eventMotifMap(payload),
      display: eventMotifDisplay(payload),
      cover: eventCoverImage(payload),
      band: eventGroundBand(payload),
      heroHeight: eventHeroHeight(payload) + heroInset,
      figures: eventMotifFigures(payload),
      coverAspect: eventCoverAspect(payload),
      coverFocus: coverAlignment(eventArtworkMap(payload)?['cover_focus']),
      coverCredit: eventCoverCredit(payload),
      // COVER-PLAN §5: zoomed in about its point, tinted in the event's
      // colours, and drifting only when the host turned it on and the page is
      // not set Still.
      coverZoom: coverZoom(eventArtworkMap(payload)?['cover_focus']),
      coverTint: coverTintFor(theme, fallbackAccent: tokens.accent),
      coverDrift: theme?['cover_motion'] == 'on' && theme?['motion'] != 'off',
      // UX-AUDIT-4 M6: the cover picture is spoken as the event's title.
      title: payload?['title']?.toString(),
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: tokens.bg)),
          if (eventGroundKind(payload) != 'image')
            Positioned.fill(
              child: MotifBackground(
                svg: eventMotifSurface(payload, 'background'),
                tokens: tokens,
                motif: eventMotifMap(payload),
              ),
            ),
          Positioned.fill(
            child: MotifEffect(
              svg: eventMotifSurface(payload, 'effect'),
              motion: eventMotifMotion(payload),
              tokens: tokens,
              motif: eventMotifMap(payload),
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}
