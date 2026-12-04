// THE YOU SCREEN (owner, Sep 27 2026) — Profile settings and Community as one
// full screen, the way Memories and New event are.
//
// They used to be two side panels slid half over the home, reached through a
// floating card: avatar → card → panel, and Profile's cards were cramped in
// the panel while Community was mostly empty space. Now:
//
//   * DESKTOP (≥ kFrameSplitBreakpoint): the frame's split, the one the home,
//     the event page and New event draw – Profile settings in the primary
//     column, Community in the side column. The avatar opens it straight.
//   * IN BETWEEN: the same screen, one column at a time, with a Profile
//     settings | Community switch in the top row (New event does the same
//     below its split).
//   * A DEVICE: the You sheet stays the front door; each of its rows opens
//     this screen on its own column, titled by it, full screen.
//
// Every door opens it: the avatar, the You sheet's rows, and an event's own
// "open profile" (a pushed route leaves the event mounted underneath, so back
// returns to exactly where the host was).

import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import '../widgets/person_sheet.dart';
import '../services/user_channel_service.dart';
import '../widgets/centered_content.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import 'friends_section.dart';
import 'profile_screen.dart';

/// Which column of the You screen.
enum YouPane { profile, community }

/// Below this the You sheet is the front door and the screen shows one
/// column titled by it; from here up the avatar opens the screen straight,
/// titled "You", with the switch (and from [kFrameSplitBreakpoint], both
/// columns). The same width the You sheet turns from a bottom sheet into a
/// card at.
const double kYouScreenWide = 760;

/// Open the You screen on [pane].
Future<void> openYouScreen(
  BuildContext context,
  UserChannelService svc, {
  YouPane pane = YouPane.profile,
  // TEAMS-PLAN §2: open Profile settings on this team (a push about it).
  int? teamId,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HouseScope(child: YouScreen(svc: svc, initial: pane, teamId: teamId)),
    ),
  );
}

/// YOUR PROFILE (owner, Sep 27 2026) – your own card, exactly as people see
/// it when they tap your name, and where you take a memory off it (the ✕).
/// [door]: `sheet` (the You sheet's row) or `settings` (the You screen's top
/// row), for telemetry.
Future<void> openOwnProfile(BuildContext context, UserChannelService svc, {required String door}) {
  FunnelClient.instance.track('own_profile_opened', props: {'door': door});
  return showPersonSheet(context, svc.personCard, '${svc.userId}', account: svc, door: 'account');
}

class YouScreen extends StatefulWidget {
  const YouScreen({super.key, required this.svc, this.initial = YouPane.profile, this.teamId});

  final UserChannelService svc;
  final YouPane initial;

  /// TEAMS-PLAN §2: open on this team in Profile settings.
  final int? teamId;

  @override
  State<YouScreen> createState() => _YouScreenState();
}

class _YouScreenState extends State<YouScreen> {
  late YouPane _pane = widget.initial;

  /// The Profile settings page that is open, when its name is the top row's
  /// (one column – ProfileScreen.onPageTitle).
  String? _profilePage;

  static String _title(YouPane p) => switch (p) {
        YouPane.profile => 'Profile settings',
        YouPane.community => 'Community',
      };

  Widget _profile({bool titled = false}) => ProfileScreen(
        userChannelSvc: widget.svc,
        embedded: true,
        showTitle: titled,
        openTeamId: widget.teamId,
        // One column: the page's name is the top row's; beside Community it
        // keeps its own row, the column's top.
        onPageTitle: titled ? null : (t) => setState(() => _profilePage = t),
      );

  Widget _community({bool titled = false}) => ScreenViewTracker(
        name: 'community',
        child: FriendsSection(
          userChannelSvc: widget.svc,
          title: titled ? 'Community' : null,
          topPadding: titled ? 0 : null,
          // One column: Find people is in the top row (walk, Sep 28 2026 – it
          // stood alone on a row of its own under it).
          findPeople: titled,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final split = width >= kFrameSplitBreakpoint;
    final wide = width >= kYouScreenWide;

    return MimiPanelTheme(
      child: ListenableBuilder(
        listenable: widget.svc,
        builder: (context, _) {
          final requests = widget.svc.unseenFriendRequests;

          // Your own card, from the top row on every width – icon and words
          // where there is room, the icon alone on a device.
          final seeProfile = wide
              ? MimiPill(
                  key: const ValueKey('you-see-profile'),
                  icon: Icons.visibility_outlined,
                  label: 'Your profile',
                  onPressed: () => openOwnProfile(context, widget.svc, door: 'settings'),
                )
              : MimiCircleButton(
                  key: const ValueKey('you-see-profile'),
                  icon: Icons.visibility_outlined,
                  tooltip: 'Your profile',
                  onPressed: () => openOwnProfile(context, widget.svc, door: 'settings'),
                );

          if (split) {
            return MimiScreen(
              title: 'You',
              actions: [seeProfile],
              // The home's pane insets: the same top row above, 12 off it.
              body: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 16),
                // UNFRAMED (owner, Sep 27 2026), like the home: each column
                // names itself with the house column title, its own action on
                // that line (Find people).
                child: FrameSplit(
                  main: _profile(titled: true),
                  side: _community(titled: true),
                ),
              ),
            );
          }

          return MimiScreen(
            // A device opened one column by name, from the You sheet; wider,
            // the screen is "You" and the switch picks the column.
            title: _pane == YouPane.profile && _profilePage != null
                ? _profilePage!
                : (wide ? 'You' : _title(_pane)),
            actions: [
              if (_pane == YouPane.profile) seeProfile,
              // An icon on a device, words from wide (MimiTopRow).
              if (_pane == YouPane.community)
                MimiPill(
                  key: const ValueKey('you-find-people'),
                  icon: Icons.person_add_alt_1,
                  label: 'Find people',
                  onPressed: () => showFindPeopleDialog(context: context, userChannelSvc: widget.svc),
                ),
              if (wide)
                MimiSwitch<YouPane>(
                  key: const ValueKey('you-switch'),
                  value: _pane,
                  onChanged: (p) => setState(() => _pane = p),
                  segments: [
                    const MimiSegment(YouPane.profile, 'Profile settings'),
                    MimiSegment(YouPane.community, 'Community', count: requests),
                  ],
                ),
            ],
            body: _pane == YouPane.profile ? _profile() : _community(),
          );
        },
      ),
    );
  }
}
