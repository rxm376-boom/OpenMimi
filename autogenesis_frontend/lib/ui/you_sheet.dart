// THE YOU SHEET'S BODY — the avatar's front door.
//
// Moved out of `_HomeScreenState._openYouSheet` (RENDER-PLAN part 2) so a
// device test can draw the real sheet without faking the whole home screen.
// The home keeps the sheet itself, the pops and both launches; this is only
// what is drawn inside it. No behaviour changed in the move.

import 'package:flutter/material.dart';

import '../services/user_channel_service.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/signature_text.dart';
import '../widgets/word_fit.dart';
import '../widgets/house_palette.dart';

/// The signed-in person's round avatar: their photo, else their emoji, else
/// the first letter of their name. [onPage] – the home's top row – draws it as
/// the pills beside it are drawn, white with a hairline and dark ink (a grey
/// circle all but vanished on the grey page, HOUSE-PALETTE-PLAN); on a card or
/// sheet it is the grey circle.
Widget userAvatarCircle(BuildContext context, UserChannelService svc, {required double radius, bool onPage = false}) {
  final p = svc.myProfile;
  final url = p?.profileIconUrl;
  final emoji = p?.profileIconEmoji;
  final source = (p?.signatureName ?? p?.username ?? p?.email ?? 'M').trim();
  final letter = source.isEmpty ? 'M' : source.substring(0, 1).toUpperCase();
  if (url != null && url.isNotEmpty) {
    return CircleAvatar(radius: radius, backgroundImage: NetworkImage(url));
  }
  final h = context.house;
  return Container(
    width: radius * 2,
    height: radius * 2,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: onPage ? h.pill : h.circle,
      border: onPage ? Border.all(color: h.pillEdge) : null,
    ),
    child: emoji != null && emoji.isNotEmpty
        ? Text(emoji, style: TextStyle(fontSize: radius))
        : Text(
            letter,
            style: TextStyle(
              fontSize: radius * 0.9,
              fontWeight: FontWeight.w800,
              color: onPage ? h.pillInk : h.circleInk,
            ),
          ),
  );
}

class YouSheetBody extends StatelessWidget {
  const YouSheetBody({
    super.key,
    required this.svc,
    required this.onProfileSettings,
    required this.onCommunity,
    this.onYourProfile,
  });

  final UserChannelService svc;

  /// Each row opens the You screen on its own column (you_screen.dart).
  final VoidCallback onProfileSettings;
  final VoidCallback onCommunity;

  /// YOUR PROFILE (owner, Sep 27 2026): your own card, the way people see it
  /// when they tap your name. Null: no row.
  final VoidCallback? onYourProfile;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final p = svc.myProfile;
        final requests = svc.unseenFriendRequests;
        // RENDER-PLAN part 2: at iOS's 3.1x a one-line name drew as "Priya …"
        // — the sheet's whole header, reduced to a first name and a dot. The
        // name takes two lines and the handle one, at 1x, scaled with the text.
        final scale = MediaQuery.textScalerOf(context).scale(1);
        // It scrolls: at iOS's 3.1x the header and two rows are taller than a
        // phone (227px over), and a sheet that cannot scroll hides People.
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // THE SHEET'S HEADER (owner, Sep 27 2026): it opened on the
                // name block, which read as a title without being one.
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 4, 4, 14),
                  child: MimiPanelTitle(title: 'You', icon: Icons.person_outline),
                ),
                // ONE CARD, NOT CARDS IN A CARD (2026-09-13). The header
                // and each destination were separately bordered boxes
                // inside the sheet's own frame — three outlines deep —
                // and "Edit" was a pale outlined button that read as
                // disabled. Now: who you are at the top, then the doors
                // as rows on one surface split by hairlines, the way a
                // settings list reads everywhere else.
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 18),
                  child: Row(
                    children: [
                      userAvatarCircle(context, svc, radius: 30),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // A long name wraps between its words; a word
                            // wider than the line on its own (seen at 3.1x:
                            // "Ra / ghunath / an-O'Co / nnell") brings the
                            // text size down just enough to stay whole. The
                            // style passed is the one SignatureText DRAWS.
                            WordFit(
                              text: p?.signatureName ?? p?.username ?? 'You',
                              style: googleFontStyle(
                                p?.signatureFont,
                                const TextStyle(fontSize: MimiType.panelTitle, fontWeight: FontWeight.w600, letterSpacing: 0, height: 1.1),
                              ),
                              child: SignatureText(
                                name: p?.signatureName ?? p?.username ?? 'You',
                                font: p?.signatureFont,
                                maxLines: 2,
                                style: const TextStyle(fontSize: MimiType.panelTitle, fontWeight: FontWeight.w800),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if ((p?.username ?? '').isNotEmpty) '@${p!.username}',
                                if ((p?.email ?? '').isNotEmpty) p!.email,
                              ].join(' · '),
                              maxLines: scale.ceil(),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: MimiType.rowLine,
                                color: context.house.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: context.house.card,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: context.house.hairline),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (onYourProfile != null) ...[
                        MimiRow(
                          key: const ValueKey('you-your-profile'),
                          icon: Icons.visibility_outlined,
                          title: 'Your profile',
                          subtitle: 'what people see when they tap your name',
                          onTap: onYourProfile,
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          indent: 64,
                          color: context.house.hairline,
                        ),
                      ],
                      // A ROW ON THE SHEET'S ONE CARD — the house row.
                      // ONE NAME PER PLACE (pattern 8): each row is called
                      // what the screen it opens is called. "Edit profile ·
                      // name · photo · handle" opened Profile settings, which
                      // holds far more, and "People" opened Community – and
                      // People is also an event's guest list.
                      MimiRow(
                        icon: Icons.manage_accounts_outlined,
                        title: 'Profile settings',
                        subtitle: 'name · payments · brand · places · account',
                        onTap: onProfileSettings,
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        indent: 64,
                        color: context.house.hairline,
                      ),
                      MimiRow(
                        icon: Icons.people_outline,
                        title: 'Community',
                        subtitle: "friends · requests · what they're hosting",
                        badge: requests,
                        onTap: onCommunity,
                      ),
                    ],
                  ),
                ),
                // Notifications prefs live off the Alerts screen;
                // account/privacy — and Log out / Delete account — are
                // the profile-settings screen behind the Edit button
                // above. This sheet is a front door, not a control panel:
                // destructive session actions stay one deliberate layer
                // deeper.
              ],
            ),
          ),
        );
      },
    );
  }
}
