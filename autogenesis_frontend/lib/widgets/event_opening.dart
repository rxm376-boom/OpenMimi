import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/build.dart';
import '../services/funnel_client.dart';
import '../services/photo_urls.dart';
import '../services/user_channel_service.dart';
import '../ui/event_lines.dart';
import 'event_artwork.dart';
import 'mimi_loading.dart';
import 'mimi_ui.dart';
import 'motif_background.dart';
import 'picture_tone.dart';

/// THE WAY INTO AN EVENT (owner, Sep 25 2026: "when going into an event, i
/// just want that specific events artwork"). The screen shown while an event
/// opens – it used to be Mimi's own loading screen ("Opening...") even though
/// the home had that event's artwork on its card a moment before.
///
/// THE BACKDROP (owner, Sep 28 2026 – option C of three, "and its not even
/// close"). The event's picture sits whole, at its own shape, as a card; the
/// same picture, blurred, fills the screen behind it; and beside it (wide) or
/// under it (device) is what the event IS – the name, when, where, who hosts
/// it, who is coming and your own answer. It was a name under a letterboxed
/// photo, and a picture wider than the screen could only be shrunk or
/// stretched; now nothing is cropped or stretched and the wait says something.
///
/// LIGHT OR DARK, BY THE PICTURE. A dark picture is dimmed under white words,
/// a light one washed pale under dark words – a snow day stays a snow day.
/// Nothing moves: it is a loading screen, and everything on it is something
/// the event's own page would otherwise have had to wait for. The call is made
/// from the picture this screen already downloaded (an 8×8 shrink of it), and
/// the blurred backdrop is that same download too, so the backdrop costs no
/// traffic. A drawing's call is its ground's colour, which the server sent.
///
/// THE ARTWORK IS THE HOME'S (`UserChannelService.archiveArtFor`) – the same
/// entry, so the card and this screen are one drawing (`EventArtwork`). When
/// it is not held yet (a notification, a link) it is asked for once; until it
/// comes, and for good on an event this person may not see artwork for, the
/// screen is the event's colour with its name. Never blank, never waits.
///
/// THE DETAILS ARE THE HOME'S CARD ([event]), handed over by the tap that
/// opened it, and said in the card's own words (`EventLines`). Opened any
/// other way there is no card, and the screen says the name alone.
///
/// The same layout the web page's loading screen draws for somebody opening
/// the event's link (web/index.html), so arriving by a link and arriving from
/// the home look like one event, not two screens.
///
/// Counted in `MimiLoading.showing` like every loading screen, so the web
/// page keeps its own loading screen up until the event is really there.
class EventOpening extends StatefulWidget {
  const EventOpening({
    super.key,
    required this.svc,
    required this.buildId,
    this.title,
    this.icon,
    this.event,
  });

  final UserChannelService svc;
  final int buildId;
  final String? title;
  final String? icon;

  /// The home's card for this event, when a card is what was tapped.
  final Build? event;

  /// A picture at least this light is washed pale under dark words;
  /// anything darker is dimmed under white (`kLightPictureFrom`).
  static const double lightFrom = kLightPictureFrom;

  /// A drawing is light when its ground is: `Color.computeLuminance` of the
  /// ground the server resolved (`Archive.art/1`'s `surface`).
  static const double lightGroundFrom = 0.4;

  /// The mean lightness of [image] (`pictureLightness`); null draws dark.
  static Future<double?> lightnessOf(ui.Image image) => pictureLightness(image);

  @override
  State<EventOpening> createState() => _EventOpeningState();
}

class _EventOpeningState extends State<EventOpening> {
  // The one white on this screen: the words on a dimmed picture, and the pale
  // wash over a light one.
  static const _white = Colors.white;

  final _shown = Stopwatch()..start();

  // The picture being read for light or dark, and the answer once it is.
  String? _reading;
  String? _read;
  bool _light = false;

  // What the screen last drew, for the telemetry row it leaves behind.
  String _picture = 'none';
  String _tone = 'none';
  bool _details = false;

  @override
  void initState() {
    super.initState();
    MimiLoading.showing.value++;
    if (widget.svc.archiveArtFor(widget.buildId) == null) {
      widget.svc.listArchiveArt([widget.buildId]);
    }
  }

  @override
  void dispose() {
    MimiLoading.showing.value--;
    // How long people look at this screen, and what it showed them while
    // they did (owner, Sep 28 2026: the details are the point of it).
    FunnelClient.instance.track('event_opening_shown', buildId: widget.buildId, props: {
      'ms': _shown.elapsedMilliseconds,
      'picture': _picture,
      'tone': _tone,
      'details': _details,
    });
    super.dispose();
  }

  /// Reads [url] – the SAME address the card draws, so it is the download
  /// already under way, never a second one – for light or dark, once.
  void _readTone(String url) {
    if (_reading == url) return;
    _reading = url;
    readLightness(NetworkImage(url)).then((lightness) {
      if (!mounted || _reading != url) return;
      setState(() {
        _read = url;
        _light = lightness != null && lightness >= EventOpening.lightFrom;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) =>
          _drawn(context, widget.svc.archiveArtFor(widget.buildId)),
    );
  }

  static String? _text(Object? v) => v is String && v.isNotEmpty ? v : null;

  Widget _drawn(BuildContext context, Map<String, dynamic>? art) {
    final ground = EventArtwork.hex(art?['accent']) ?? MimiLoading.brand;
    final groundInk = EventArtwork.hex(art?['ink']) ?? _white;
    final title = (widget.title ?? '').trim();
    final photo = _text(art?['photo']);
    final card = photo == null ? _text(art?['card']) : null;
    final drawn = photo != null || card != null;

    return Semantics(
      label: title.isEmpty ? 'Opening the event' : 'Opening $title',
      liveRegion: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        color: ground,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: LayoutBuilder(
            builder: (context, box) {
              // SIDE BY SIDE on a wide window, one above the other on a
              // device (and on a tall window: a tablet held upright).
              final wide = box.maxWidth >= 760 && box.maxWidth > box.maxHeight;

              // A PHOTO AT ITS ONE SHAPE (owner, Sep 27 2026), as the event
              // page and the home card draw it; a drawing at its composed
              // card's (`Archive.card_size/0`, 320×240).
              final rawAspect = art?['aspect'];
              final aspect = photo == null
                  ? 4 / 3
                  : (rawAspect is num && rawAspect > 0 ? rawAspect.toDouble() : 2.0);
              final size = _cardSize(box, aspect, wide);

              // The backdrop is the card's own download: the same address
              // `EventArtwork` asks for at this size.
              final url = photo == null
                  ? null
                  : photoUrlFor(photo, math.max(size.width, size.height), MediaQuery.devicePixelRatioOf(context));
              // The tone a host's app already read (COVER-PLAN §3, sent with
              // the home's artwork) wins; only without one is it read here.
              final known = art?['tone'];
              if (url != null && known != 'light' && known != 'dark') _readTone(url);

              // Light or dark, once it is known. Until then (a photo still
              // arriving) the screen is the event's colour and its ink.
              final bool? light = url != null
                  ? (known == 'light' || known == 'dark' ? known == 'light' : (_read == url ? _light : null))
                  : card != null
                      ? (EventArtwork.hex(art?['surface'])?.computeLuminance() ?? 0) >= EventOpening.lightGroundFrom
                      : null;
              final backed = light != null;
              final ink = !backed ? groundInk : (light ? kHouseOnSky : _white);

              _picture = photo != null ? 'photo' : (card != null ? 'drawing' : 'none');
              _tone = light == null ? 'none' : (light ? 'light' : 'dark');

              final details = _detailsOf(context, wide: wide, centred: !drawn, title: title, ink: ink);
              final cardWidget = drawn ? _card(art, size, wide) : null;

              final Widget content;
              if (cardWidget == null) {
                content = Padding(
                  padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
                  child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: details),
                );
              } else if (wide) {
                content = Padding(
                  padding: const EdgeInsets.all(48),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      cardWidget,
                      const SizedBox(width: 64),
                      Flexible(
                        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: details),
                      ),
                    ],
                  ),
                );
              } else {
                content = Padding(
                  padding: const EdgeInsets.fromLTRB(0, 16, 0, 40),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      cardWidget,
                      const SizedBox(height: 28),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: SizedBox(width: double.infinity, child: details),
                      ),
                    ],
                  ),
                );
              }

              return Stack(
                children: [
                  if (drawn) ...[
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: backed ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: _backdrop(art, url, card),
                      ),
                    ),
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: backed ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: ColoredBox(
                          color: light == true
                              ? _white.withValues(alpha: 0.5)
                              : kMimiScrim.withValues(alpha: 0.45),
                        ),
                      ),
                    ),
                  ],
                  // Taller than the screen at a large text size, it scrolls.
                  SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: box.maxHeight, minWidth: box.maxWidth),
                      child: Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 250),
                          child: KeyedSubtree(key: ValueKey(drawn), child: content),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// The picture's size at its own shape: on a wide window at most seven
  /// tenths of the height (600 at the most) and half the width; on a device
  /// the width less its margins, and at most a little under half the height.
  static Size _cardSize(BoxConstraints box, double aspect, bool wide) {
    double w;
    double h;
    if (wide) {
      h = math.min(box.maxHeight * 0.72, 600);
      w = h * aspect;
      final maxW = box.maxWidth * 0.52;
      if (w > maxW) {
        w = maxW;
        h = w / aspect;
      }
    } else {
      w = math.max(box.maxWidth - 32, 0);
      h = w / aspect;
      final maxH = box.maxHeight * 0.46;
      if (h > maxH) {
        h = maxH;
        w = h * aspect;
      }
    }
    return Size(w.floorToDouble(), h.floorToDouble());
  }

  Widget _card(Map<String, dynamic>? art, Size size, bool wide) {
    final radius = BorderRadius.circular(wide ? 20 : 16);
    return Container(
      width: size.width,
      height: size.height,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: kMimiScrim.withValues(alpha: 0.3),
            blurRadius: 50,
            offset: const Offset(0, 20),
          ),
        ],
      ),
      child: EventArtwork(
        event: Build(id: widget.buildId, title: widget.title, icon: widget.icon),
        art: art,
        borderRadius: radius,
        labelled: false,
      ),
    );
  }

  /// The picture again, blurred across the whole screen. Drawn once: it
  /// never moves, so it is kept to its own layer.
  Widget _backdrop(Map<String, dynamic>? art, String? url, String? card) {
    // The backdrop wears the cover's tint, as the page's does (COVER-PLAN §5).
    final Widget face = url != null
        ? dressCover(
            Image.network(
              url,
              fit: BoxFit.cover,
              alignment: coverAlignment(art?['focus']) ?? Alignment.center,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
            tint: art?['tint'],
          )
        : MotifPreview(svg: card!);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: ClipRect(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.clamp),
            child: SizedBox.expand(child: face),
          ),
        ),
      ),
    );
  }

  /// The event's name and, from the home's card, what it is: when, where,
  /// who hosts it, who is coming and your own answer – the card's facts in
  /// the card's words. An unset fact ("Place not set") is the host's to fix
  /// and says nothing to somebody waiting, so it is left off here.
  Widget _detailsOf(
    BuildContext context, {
    required bool wide,
    required bool centred,
    required String title,
    required Color ink,
  }) {
    final b = widget.event;
    final facts = <(IconData, String, bool)>[];
    (IconData, String)? answer;
    if (b != null) {
      bool said(String? s) => s != null && s.isNotEmpty && !s.endsWith(' not set');
      final when = EventLines.when(context, b, dayOnSpine: false);
      if (said(when)) facts.add((Icons.schedule, when, false));
      if (!b.cancelled) {
        if (said(b.placeLine)) facts.add((Icons.place_outlined, b.placeLine!, false));
        final host = b.authorSignatureName ?? b.authorUsername;
        if (b.role != 'owner' && host != null && host.trim().isNotEmpty) {
          facts.add((Icons.person_outline, 'Hosted by ${host.trim()}', true));
        }
        if (b.going > 0) facts.add((Icons.group_outlined, '${b.going} going', true));
        final r = b.myRsvp;
        if (r != null && b.role != 'owner') {
          answer = r['approval'] == 'pending'
              ? (Icons.hourglass_empty, 'Waiting for the host')
              : switch ('${r['status'] ?? ''}') {
                  'going' => (Icons.check, "You're going"),
                  'maybe' => (Icons.help_outline, 'You said maybe'),
                  'no' => (Icons.close, "You can't go"),
                  _ => null,
                };
        }
      }
    }
    _details = facts.isNotEmpty;
    final mine = answer;

    final titleSize = wide ? MimiType.screenTitle : MimiType.title;
    final lineSize = wide ? MimiType.section : MimiType.lead;
    final align = centred ? CrossAxisAlignment.center : CrossAxisAlignment.start;

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: ink),
      duration: const Duration(milliseconds: 250),
      builder: (context, c, _) {
        final color = c ?? ink;
        final soft = color.withValues(alpha: 0.78);
        Widget line(IconData icon, String text, bool quiet) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                mainAxisSize: centred ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  Icon(icon, size: lineSize + 3, color: quiet ? soft : color),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: lineSize,
                        height: 1.35,
                        fontWeight: quiet ? FontWeight.w400 : FontWeight.w500,
                        color: quiet ? soft : color,
                      ),
                    ),
                  ),
                ],
              ),
            );

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: align,
          children: [
            if (title.isNotEmpty)
              Text(
                title,
                textAlign: centred ? TextAlign.center : TextAlign.start,
                style: TextStyle(
                  fontSize: titleSize,
                  height: 1.12,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            if (facts.isNotEmpty) const SizedBox(height: 18),
            for (final (icon, text, quiet) in facts) line(icon, text, quiet),
            if (mine != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(mine.$1, size: MimiType.body, color: color),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            mine.$2,
                            style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: color),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 28),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                valueColor: AlwaysStoppedAnimation(color),
                backgroundColor: color.withValues(alpha: 0.25),
              ),
            ),
          ],
        );
      },
    );
  }
}
