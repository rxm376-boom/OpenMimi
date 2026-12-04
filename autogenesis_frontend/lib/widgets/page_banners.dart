// THE BANNERS THAT STAND ABOVE AN EVENT PAGE.
//
// Both are facts about the event or the connection rather than about the
// viewer, so both belong to every surface that shows a live event.
//
// Sep 17 2026: they were private to the `miniapp_screen` library, so the guest
// page could not have drawn them and did not. ANNOUNCE-PLAN section 3 had
// already decided otherwise - "a banner above the page for host and guest
// alike" - which made the guest page's silence an implementation gap against a
// written decision rather than an open question. Moved here so there is one of
// each, and so the next surface that shows an event gets them by asking.

import 'package:flutter/material.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// ANNOUNCE-PLAN section 3 - the called-off banner.
///
/// The reason, when the host gave one, is theirs verbatim: Mimi does not write
/// a reason, soften one, or supply "something came up" in a host's name.
///
/// It is drawn for a link guest as well as for the host. A guest who opens the
/// link after the event was called off has to be told by the PAGE, not only by
/// a message they may never have received - most of them have no account for a
/// push to reach.
class CalledOffBanner extends StatelessWidget {
  const CalledOffBanner({super.key, this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: context.house.dangerGround,
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // RENDER-PLAN part 4: the line wraps (81px over at iOS's 3.1x text).
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_busy_outlined,
                  size: 15, color: context.house.danger),
              SizedBox(width: 8),
              Flexible(
                child: Text(
                  'This event is called off',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: context.house.danger,
                      fontWeight: FontWeight.w700,
                      fontSize: MimiType.body),
                ),
              ),
            ],
          ),
          if (reason != null && reason!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              reason!.trim(),
              textAlign: TextAlign.center,
              style: TextStyle(color: context.house.danger, fontSize: MimiType.rowLine),
            ),
          ],
        ],
      ),
    );
  }
}

/// WALKS-37-40-PLAN §5 – IT'S A SURPRISE. A quiet line above the page for
/// everyone on it, host and guest alike: the person it is a surprise for is
/// kept off the event by the platform, so the one way it can still reach them
/// is somebody forwarding the link. Never the address – the server sends the
/// name alone.
class SurpriseBanner extends StatelessWidget {
  const SurpriseBanner({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: context.house.headsUpGround,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.cake_outlined, size: 15, color: context.house.headsUp),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              "Shh – it's a surprise. Don't share this link with $name.",
              textAlign: TextAlign.center,
              style: TextStyle(color: context.house.headsUp, fontSize: MimiType.rowLine),
            ),
          ),
        ],
      ),
    );
  }
}

/// The socket is down and coming back. Drawn wherever a page is live, which
/// includes a guest's: their connection is the flakier one, since they are far
/// more often on somebody else's wifi at the event itself.
class ReconnectingBanner extends StatelessWidget {
  const ReconnectingBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: context.house.headsUpGround,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: context.house.headsUp,
            ),
          ),
          SizedBox(width: 10),
          Text(
            'Reconnecting…',
            style: TextStyle(
              color: context.house.headsUp,
              fontWeight: FontWeight.w600,
              fontSize: MimiType.body,
            ),
          ),
        ],
      ),
    );
  }
}
