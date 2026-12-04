// lib/ui/friends_screen.dart
//
// User-facing Community surface. The underlying relationship channel still uses
// friend/request event names, but visible app copy treats this as community.

import 'package:flutter/material.dart';

import '../services/user_channel_service.dart';
import '../services/funnel_client.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import 'friends_section.dart';

class FriendsScreen extends StatelessWidget {
  final UserChannelService userChannelSvc;

  /// Embedded mode is used by the adaptive Community overlay, which owns the
  /// modal chrome, so the blue route-level app bar is dropped.
  final bool embedded;

  const FriendsScreen({
    super.key,
    required this.userChannelSvc,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    return ScreenViewTracker(name: 'community', child: _body(context));
  }

  Widget _body(BuildContext context) {
    if (embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: const MimiPanelTitle(
              title: 'Community',
              icon: Icons.people_outline,
            ),
          ),
          Expanded(child: FriendsSection(userChannelSvc: userChannelSvc)),
        ],
      );
    }

    // No AppBar badge here: the unseen count lives on the home-screen Community
    // button and the per-person cards. A duplicate badge on this screen's own
    // header (where you're already looking at the list) was just noise.
    //
    // THE HOUSE FRAME (widgets/mimi_ui.dart, DESIGN-SYSTEM.md) in place of the
    // blue route-level app bar: wash, centred column, grey round back button,
    // the title in the brand face. The back still pops, as the home-leading
    // wordmark did. The section keeps its own 680 cap and padding inside it.
    return MimiScreen(
      title: 'Community',
      onBack: () => Navigator.of(context).pop(),
      body: FriendsSection(userChannelSvc: userChannelSvc),
    );
  }
}
