// UX-AUDIT-4 M6 — WHAT A SCREEN READER IS GIVEN.
//
// Two things live here because both answer "can a guest who cannot see the
// screen read this event":
//
//   * the switch that turns Flutter's accessibility layer on for an event on
//     the web, and
//   * the one sentence every photo surface speaks for a picture, so the drop,
//     the album, the memory and the viewer cannot each describe a photograph
//     their own way.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/semantics.dart';
import 'package:intl/intl.dart';

/// THE ACCESSIBILITY LAYER, ON FOR EVENTS.
///
/// Flutter on the web draws the page into one canvas and builds the tree a
/// screen reader walks only once somebody asks for it — by finding a hidden
/// "Enable accessibility" button placed before everything else. A browser
/// never says whether a screen reader is running (there is no web API for
/// it), so "turn it on when one is reported" IS that hidden button: the
/// status quo, and the reason a blind guest got almost nothing.
///
/// So it is forced on, but only where it pays: the guest page and the event
/// screen. The cost is the semantics tree Flutter keeps beside the drawing
/// — rebuilt only for the parts of a frame that change, and an invitation is
/// a page that mostly does not (the motif's moving layers are excluded from
/// semantics, so they add nothing). The host's own tools, the landing and the
/// home rail are not paid for.
///
/// Once on, it stays on for the session: switching it off again when the
/// guest leaves the event would pull the tree out from under a screen reader
/// that is still reading.
class EventAccessibility {
  EventAccessibility._();

  static SemanticsHandle? _handle;

  /// Whether this session has forced the layer on. For tests and telemetry.
  static bool get forced => _handle != null;

  /// Turn the layer on (web only; native platforms already answer the
  /// device's own screen reader). Idempotent.
  static void ensureOn() {
    if (!kIsWeb || _handle != null) return;
    _handle = SemanticsBinding.instance.ensureSemantics();
  }
}

/// WHAT A PICTURE SHOWS, as the platform's AI read it (owner, Sep 19 2026:
/// described "in the same avenue it gets reviewed for content moderation" –
/// `Autogenesis.Screening.alts/1`). A map of needle → sentence, where a needle
/// is an upload key, a Stream uid or an outside URL; a picture matches when
/// its URL carries the needle. Set by the event's channel on join and on
/// every `media_alts` push; only pictures anybody may see are in it.
class MediaAlts {
  MediaAlts._();

  static Map<String, String> _alts = const {};

  static void set(Map<String, String> alts) => _alts = Map.unmodifiable(alts);

  /// The description of the picture at [url], or null.
  static String? forUrl(String? url) {
    if (url == null || url.isEmpty || _alts.isEmpty) return null;
    final exact = _alts[url];
    if (exact != null) return exact;
    for (final e in _alts.entries) {
      if (e.key.length >= 8 && url.contains(e.key)) return e.value;
    }
    return null;
  }
}

/// WHEN A PICTURE IS FROM, as a person would say it: "Saturday 13 September",
/// with the year only when it is not this year. Reads the platform's own stamp
/// first (`on` in the album, `stamped` in the drop), then whatever date the row
/// carries; null when nothing parses.
String? mediaDayPhrase(Map item, {DateTime? now}) {
  DateTime? day;
  for (final key in const ['on', 'stamped', 'at']) {
    final raw = item[key]?.toString();
    if (raw == null || raw.isEmpty) continue;
    day = DateTime.tryParse(raw);
    if (day != null) break;
  }
  if (day == null) return null;
  final local = day.toLocal();
  final thisYear = (now ?? DateTime.now()).year == local.year;
  try {
    return DateFormat(thisYear ? 'EEEE d MMMM' : 'EEEE d MMMM y').format(local);
  } catch (_) {
    // A locale whose date symbols never loaded must not cost the picture its
    // label.
    return '${local.year}-${local.month}-${local.day}';
  }
}

/// THE SENTENCE A SCREEN READER SAYS FOR ONE PICTURE OR CLIP.
///
/// "Photo, Saturday 13 September. Cake on the terrace" — what it is, when, and
/// the caption when there is one. [caption] is false where the caption is
/// already read as text right beside the picture (the viewers), so it is not
/// said twice. [status] is anything the tile shows on the picture itself
/// ("Waiting for the host").
///
/// WHO ADDED IT: "Photo by Ana, Saturday…" whenever the row carries `by` –
/// which the server sends exactly when the screen shows the adder's avatar
/// (owner, Sep 19 2026; `Autogenesis.MediaPeople`), so a screen reader is told
/// what a sighted guest sees and no more.
String mediaSemanticLabel(
  Map item, {
  bool caption = true,
  String? status,
  DateTime? now,
}) {
  final kind = item['kind']?.toString() ?? 'image';
  final noun = switch (kind) {
    'video' => 'Video',
    'file' => 'File',
    _ => 'Photo',
  };
  final day = mediaDayPhrase(item, now: now);
  final words = (item['caption']?.toString() ?? '').trim();
  // No caption: what the platform's AI read the picture as (a person's own
  // caption always wins, and is said once where it is already on screen).
  final described = words.isEmpty ? MediaAlts.forUrl(item['url']?.toString()) : null;
  final by = item['by'];
  final who = by is Map ? '${by['name'] ?? ''}'.trim() : '';
  final what = who.isEmpty ? noun : '$noun by $who';
  final head = day == null ? what : '$what, $day';
  return [
    head,
    if (caption && words.isNotEmpty) words,
    if (described != null) described,
    if (status != null && status.isNotEmpty) status,
  ].join('. ');
}
