part of '../miniapp_screen.dart';

// Reads of the platform-owned motif and ground off the build payload.
// Split out of miniapp_screen.dart (CLEANUP-PLAN, section 7). Same library:
// private names are shared, and imports live in miniapp_screen.dart.
//
// Sep 17 2026: the reads themselves MOVED to `lib/widgets/page_artwork.dart`
// when the guest page was given the same artwork this one has. They were
// private to this library, so the guest screen could not have called them, and
// a copy over there would have been a second answer to questions the server has
// already settled. What is left here is the `svc`-shaped door onto them, kept
// so this screen's call sites read as they always did. Only the four this
// screen calls are left (UX-AUDIT-11 L5).

String? _motifSurface(BuildChannelService svc, String surface) =>
    eventMotifSurface(svc.build, surface);

Map? _groundMap(BuildChannelService svc) => eventGroundMap(svc.build);

String? _groundBand(BuildChannelService svc) => eventGroundBand(svc.build);

String? _coverImage(BuildChannelService svc) => eventCoverImage(svc.build);
