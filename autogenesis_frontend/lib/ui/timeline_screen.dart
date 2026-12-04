// lib/ui/timeline_screen.dart
//
// The alerts feed the bell opens — one chronological feed that combines:
//   • alert deliveries (event + social)    — userChannelSvc.alertDeliveries
//   • incoming friend requests             — userChannelSvc.incomingRequests
//   • community activity                   — userChannelSvc.activityFeed
//
// The header is ONE row: the Alerts title and mark-all-read far-left,
// notification settings far-right. There is no forward half: the home rail
// is the agenda.
//
// Inline actions call existing handlers:
//   • friend request → Accept / Ignore   (respondToFriendRequest)
//   • event alert    → tap opens the event

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../models/build.dart';
import '../models/notification_item.dart';
import '../models/friend.dart';
import '../transport/socket_client.dart';
import '../services/user_channel_service.dart';
import '../services/email_answer.dart';
import '../widgets/centered_content.dart';
import '../widgets/event_artwork.dart';
import '../widgets/event_messages.dart' show kGuestsTab, kHostLineTab;
import '../widgets/memory_door.dart';
import '../widgets/mimi_decision.dart' show listDayLabel;
import '../widgets/mimi_ui.dart';
import 'miniapp_screen.dart';
import 'notification_prefs_sheet.dart';
import '../snackbar_ext.dart';
import '../widgets/house_palette.dart';
import 'you_screen.dart' show openYouScreen;
import '../models/user_profile.dart' show TeamSummary;

/// UX-AUDIT-2 H1 — ONE ROUTE FOR A ROW AND ITS PUSH. A tapped push opens
/// exactly what its bell row opens: the same row, read into the same feed item,
/// through the same way in. Marks it read, as opening it from the bell does.
void openAlertTarget(
  BuildContext context,
  UserChannelService svc,
  SocketClient socket,
  NotificationItem n,
) {
  if (n.isUnread) svc.markNotificationRead(n.id);
  final item = _FeedItem.fromAlert(n, svc);
  final id = item.openBuildId;
  if (id == null) return;
  _openFeedItem(context, svc, socket, item, id);
}

/// A row's way in: the event, or – for a friend's memory of an event this
/// person was never on – the public memory.
void _openFeedItem(
  BuildContext context,
  UserChannelService svc,
  SocketClient socket,
  _FeedItem item,
  int buildId,
) {
  if (item.publicMemory) {
    openPublicMemory(context, svc, buildId, door: 'alert');
    return;
  }
  _pushBuild(context, svc, socket, buildId,
      blastPrefill: item.blastPrefill,
      blastAudience: item.blastAudience,
      askAssistant: item.askAssistant,
      openDesk: item.openDesk,
      openDecision: item.openDecision,
      openMessagesTab: item.openMessagesTab);
}

void _pushBuild(
  BuildContext context,
  UserChannelService svc,
  SocketClient socket,
  int buildId, {
  String? blastPrefill,
  String? blastAudience,
  String? askAssistant,
  String? openDesk,
  Map<String, String>? openDecision,
  int? openMessagesTab,
  String? openGap,
}) {
  // Resolve the caller's role from the builds list instead of leaning on the
  // constructor default. This call site used to omit isOwner entirely, and
  // the parameter defaulted to TRUE — so any build opened from the activity
  // feed (which is mostly OTHER people's apps) painted the full owner
  // surface: Edit button, node-op affordances, draft banner, edit bar. Every
  // op then failed server-side with "Only the owner can…", which is the right
  // outcome reached from the wrong starting point. Same role proxy the other
  // launch points use; the server re-decides on join regardless.
  final known = svc.builds.where((b) => b.id == buildId);
  final isOwner = known.isNotEmpty && known.first.role == 'owner';

  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => MiniappScreen(
        socketClient: socket,
        userChannelSvc: svc,
        buildId: buildId,
        isOwner: isOwner,
        // Co-hosts get the nudges too; the server gates the actions.
        openBlastComposerWith: blastPrefill,
        openBlastAudience: blastAudience,
        // HOST-PLAN §3c: the brief's tap opens the manager pre-asked.
        openAssistantWith: askAssistant,
        // ASSISTANT-BLUEPRINT: the desk on its tab, or the one decision.
        openDesk: openDesk,
        openDecision: openDecision,
        // A private line's push lands on it, in Messages.
        openMessagesTab: openMessagesTab,
        openGap: openGap,
      ),
    ),
  )
      // Back from a host's event: the desk may have put things down or sent
      // them, and the home's Waiting on you and Coming up are its saved copy.
      .then((_) {
    if (isOwner || (known.isNotEmpty && known.first.isCohost)) svc.refreshNotifications();
  });
}

/// HOME NEEDS: open one of this host's events from the home – on a decision,
/// a desk tab, or the card's gap (home_needs.dart). The same door the bell's
/// rows use.
void openHostEvent(
  BuildContext context,
  UserChannelService svc,
  SocketClient socket,
  int buildId, {
  String? openDesk,
  Map<String, String>? openDecision,
  String? openGap,
}) =>
    _pushBuild(context, svc, socket, buildId, openDesk: openDesk, openDecision: openDecision, openGap: openGap);

/// The Alerts feed's two buttons – mark all read, and the account's
/// notification settings – wherever the feed is drawn: its own top row, and
/// the Rundown's Alerts (home_needs.dart).
List<Widget> alertsActions(BuildContext context, UserChannelService svc) => [
      _markAllRead(svc),
      const SizedBox(width: 10),
      _notificationSettings(context, svc),
    ];

Widget _markAllRead(UserChannelService svc) => MimiCircleButton(
      tooltip: 'Mark all read',
      icon: Icons.done_all,
      onPressed: svc.markAllNotificationsRead,
    );

// The account's notification settings — which channels a category may reach
// you on, and quiet hours. Account-level and cross-event, and the alerts feed
// is exactly what it governs.
Widget _notificationSettings(BuildContext context, UserChannelService svc) => MimiCircleButton(
      tooltip: 'Notification settings',
      icon: Icons.settings_outlined,
      onPressed: () => showNotificationPrefs(context, svc),
    );

class TimelineScreen extends StatefulWidget {
  final UserChannelService userChannelSvc;
  final SocketClient socketClient;

  /// Optional widget rendered at the far left of the header row (the bell
  /// presentation puts the route's back arrow here, so navigation and the
  /// screen's own controls share ONE row instead of stacking two bars).
  final Widget? leading;

  /// THE FEED ALONE, for the Rundown's Alerts list (owner, Sep 28 2026): no
  /// top row, no wash, no centring – the Rundown frames it and carries its
  /// two buttons ([alertsActions]).
  final bool embedded;

  // THE BELL IS THE NARROW HOME'S (owner, Sep 28 2026). Beside the wide
  // home's rail this feed is the Rundown's Alerts (home_needs.dart); below
  // the split, where the home is mostly a guest's, the bell opens it here.
  const TimelineScreen({
    super.key,
    required this.userChannelSvc,
    required this.socketClient,
    this.leading,
    this.embedded = false,
  });

  @override
  State<TimelineScreen> createState() => _TimelineScreenState();
}

class _TimelineScreenState extends State<TimelineScreen> {
  // Expanded "⚡ N automations ran" ghost groups, keyed by day+app. System
  // bookkeeping stays collapsed by default; reminders keep the spotlight.
  final Set<String> _expandedAutoGroups = {};

  @override
  void initState() {
    super.initState();
    // MOUNTING is not a reason to re-read. The home's embedded Alerts pane
    // mounts on the same launch the user channel's join is reading these
    // lists, and used to fetch them all a second time; the service skips any
    // it loaded moments ago (or joins the read still on the wire).
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.userChannelSvc.refreshTimelineSources(),
    );
  }

  // Pull-to-refresh and "just added one": the person asked, so read it all.
  Future<void> _refresh() =>
      widget.userChannelSvc.refreshTimelineSources(force: true);

  // ---- feed assembly ----------------------------------------------------

  List<_FeedItem> _buildFeed(UserChannelService svc) {
    final items = <_FeedItem>[];

    for (final n in svc.alertDeliveries) {
      items.add(_FeedItem.fromAlert(n, svc));
    }
    for (final r in svc.incomingRequests) {
      items.add(_FeedItem.fromRequest(r));
    }
    // TEAMS-PLAN §2: invitations to organize, like friend requests.
    for (final team in svc.pendingTeamInvites) {
      items.add(_FeedItem.fromTeamInvite(team));
    }
    // App invites are actionable feed items exactly like friend requests —
    // they already count into the tab badge, so they must be VISIBLE here too
    // (they used to render only inside the community person card, collapsed).
    for (final inv in svc.receivedInvites) {
      final item = _FeedItem.fromInvite(inv);
      if (item != null) items.add(item);
    }
    for (final raw in svc.activityFeed) {
      final item = _FeedItem.fromActivity(Map<String, dynamic>.from(raw));
      if (item != null) items.add(item);
    }

    // Notification preferences: drop items whose category is muted for in-app.
    // Nested pref = %{channel: bool}; legacy bool false = muted; absent = shown.
    // One reading of the switch, shared with the bell (`inAppMuted`).
    items.retainWhere((i) => !svc.inAppMuted(i.prefKey));

    items.sort((a, b) => b.time.compareTo(a.time));
    return items;
  }

  // ---- navigation / actions --------------------------------------------

  /// A row's way in: the event, or – for a friend's memory of an event this
  /// person was never on – the public memory.
  void _openItem(_FeedItem item, int buildId) =>
      _openFeedItem(context, widget.userChannelSvc, widget.socketClient, item, buildId);

  void _openBuild(int buildId, {String? blastPrefill, String? blastAudience, String? askAssistant}) =>
      _pushBuild(context, widget.userChannelSvc, widget.socketClient, buildId,
          blastPrefill: blastPrefill, blastAudience: blastAudience, askAssistant: askAssistant);

  /// TEAMS-PLAN §2: answer an invitation to organize on its row. The row
  /// leaves the list; the answer stays as its own line ("You joined …").
  Future<void> _respondToTeamInvite(_FeedItem item, bool accept) async {
    final id = item.teamInviteId;
    if (id == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.userChannelSvc.teamCall('respond_team_invite', {'team_id': id, 'accept': accept});
      if (accept) messenger.showSnackBarCapped(const SnackBar(content: Text("You're on the team – it's in Profile settings.")));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBarCapped(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
    }
  }

  void _openTeam(int teamId) => openYouScreen(context, widget.userChannelSvc, teamId: teamId);

  Future<void> _respondToRequest(int friendId, String response) async {
    try {
      await widget.userChannelSvc.respondToFriendRequest(friendId, response);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBarCapped(SnackBar(content: Text(e.toString())));
    }
  }

  // Accept/decline an app invite from its feed card. respondToInvite already
  // refreshes the invite list (the card disappears) and, on accept, the
  // builds list (the shared app shows up in Apps).
  Future<void> _respondToInvite(_FeedItem item, String response) async {
    final id = item.inviteId;
    if (id == null) return;
    try {
      await widget.userChannelSvc.respondToInvite(id, response);
      if (!mounted) return;
      if (response == 'accepted') {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text('Joined "${item.appChip ?? 'the event'}"')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBarCapped(SnackBar(content: Text(e.toString())));
    }
  }

  // UX-AUDIT-2 H2: the invitation's own answer. When the event took them
  // but refused the answer (full, closed), the event opens on the page,
  // where the waitlist is, with the server's reason on screen.
  Future<void> _answerInvite(_FeedItem item, String answer) async {
    final id = item.inviteId;
    if (id == null) return;
    try {
      final r = await widget.userChannelSvc.answerInvite(id, answer);
      if (!mounted) return;
      final refused = r['rsvp_error']?.toString();
      final buildId = (r['build_id'] as num?)?.toInt();
      final title = item.appChip ?? 'the event';
      final line = refused != null && refused.isNotEmpty
          ? refused
          : switch (answer) {
              'going' => "You're going to $title",
              'maybe' => 'You said maybe to $title',
              _ => "Thanks for letting them know – you can change your mind from the event",
            };
      ScaffoldMessenger.of(context)
          .showSnackBarCapped(SnackBar(content: Text(line)));
      if (refused != null && refused.isNotEmpty && buildId != null) {
        // UX-AUDIT-5 H2: joined, and the event's Going step has something
        // to ask – the card opens with their answer picked.
        if (r['code'] == 'open_step') StepAnswer.offer(buildId, answer);
        _openBuild(buildId);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  // JOIN REQUESTS (Phase 6r2): inline approve/decline. The service stamps
  // the local delivery handled, so the row settles without a refetch.
  Future<void> _respondToJoinRequest(_FeedItem item, bool approve) async {
    final id = item.joinRequestId;
    if (id == null) return;
    try {
      await widget.userChannelSvc.respondJoinRequest(id, approve);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: Text(
            approve
                ? 'Approved – they now have access.'
                : 'Request declined.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  // Tapping a row only marks it read — navigation is an explicit action
  // (the "Go to app" button, "Explore", Accept/Approve, etc.).
  void _markRead(_FeedItem item) {
    if (item.alert != null && item.alert!.isUnread) {
      widget.userChannelSvc.markNotificationRead(item.alert!.id);
    }
  }

  // ---- build ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final svc = widget.userChannelSvc;
        final feed = _buildFeed(svc);
        final theme = Theme.of(context);
        final wide = MediaQuery.sizeOf(context).width >= 900;

        // Cap + center the column on wide/web (no-op below 1160px), so the feed
        // reads like the home rail instead of stretching edge-to-edge.
        final list = RefreshIndicator(
                    onRefresh: _refresh,
                    child: feed.isEmpty
                        ? ListView(
                            physics:
                                const AlwaysScrollableScrollPhysics(),
                            // In the Rundown, the empty row its other two
                            // lists draw (draft A, Sep 28 2026).
                            padding: widget.embedded ? const EdgeInsets.symmetric(horizontal: 14) : null,
                            children: widget.embedded
                                ? [
                                    const MimiCard.rows(rows: [
                                      MimiRow(
                                        icon: Icons.notifications_none,
                                        quiet: true,
                                        title: 'Nothing here yet',
                                        subtitle: 'Alerts, friend activity, and community updates show up here.',
                                      ),
                                    ]),
                                  ]
                                : [
                                    const SizedBox(height: 80),
                                    _emptyState(theme),
                                  ],
                          )
                        // A READING MEASURE (walk, Sep 28 2026): at wide the
                        // feed ran the full width of the page, each alert one
                        // line across it. The rows keep 760 at most, centred
                        // under the top row, as Profile settings keeps its own.
                        : LayoutBuilder(
                            builder: (context, box) {
                              final side = ((box.maxWidth - 760) / 2).clamp(14.0, double.infinity);
                              return ListView(
                                physics:
                                    const AlwaysScrollableScrollPhysics(),
                                // Bottom room so the floating dock never
                                // sits on the last card (narrow only).
                                padding: EdgeInsets.fromLTRB(
                                  side,
                                  0,
                                  side,
                                  !widget.embedded && MediaQuery.sizeOf(context).width < 900
                                      ? 110
                                      : 24,
                                ),
                                children: _feedRows(theme, feed),
                              );
                            },
                          ),
                  );
        if (widget.embedded) return list;
        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(theme),
            // Breathing room between the header and the feed, the house
            // top-row gap.
            const SizedBox(height: 8),
            Expanded(child: list),
          ],
        );

        // The house wash behind the full screen — the faint sky at the top
        // every platform screen wears. Painted here because the route that
        // pushes this owns a bare Scaffold; the pane never gets it, its frame
        // is the host's.
        return DecoratedBox(
          decoration: mimiWash(context),
          child: CenteredContent(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: wide ? kChromeHorizontalPadding : 0,
              ),
              child: body,
            ),
          ),
        );
      },
    );
  }

  // No title bar: the two utility actions (manage + mark-all-read) float at the
  // top-left as bare icons, and the primary "+ Custom Alert" sits wide on the
  // right. SafeArea keeps them clear of the status bar now that the shell drops
  // its wordmark bar on this tab.
  // On narrow screens the bar BLENDS IN: same background as the rest of the
  // app, with the controls themselves tinted Mimi sky-blue (the old inverse —
  // a solid brand band with white controls — cost too much visual real
  // estate up top). Wide keeps the plain themed row it always had.
  // (Superseded 2026-09-13: both widths wear the house top row now — grey
  // circles in blue ink, see `_header`.)

  // THE HOUSE TOP ROW (widgets/mimi_ui.dart, DESIGN-SYSTEM.md): a grey round
  // back button, the title in the brand face, the actions as grey circles.
  // Built by hand rather than as a `MimiTopRow` (history: its title slot once
  // held a switch). Same numbers as it: 64 tall, 14 after the back button, 10 between
  // actions.
  Widget _header(ThemeData theme) {
    return SafeArea(
      bottom: false,
      // 64px toolbar so the row height matches the house top row — as a
      // FLOOR: at iOS's 3.1x the title is taller than 64 and was clipped
      // (RENDER-PLAN part 2, the same change as MimiTopRow).
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Padding(
          // 14 both sides, the feed's own inset, so the back button and the
          // last circle line up with the cards' edges below them.
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              // THE BACK ARROW. The bell route hands one in as `leading` — a
              // stock IconButton in sky blue, which is the one blue the house
              // never uses for an icon. Its presence is what says "this
              // presentation has a back", and the house circle does the
              // job: the route's own `maybePop`, reached from this context,
              // pops the same route the handed-in button did.
              if (widget.leading != null) ...[
                MimiCircleButton(
                  icon: Icons.arrow_back,
                  tooltip: 'Back',
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 14),
              ],
              // Far left: the Alerts identity, mark-all-read beside it.
              // ONE EXPANDED GROUP for the left side, not Flexible + Spacer:
              // two flex-1 children split the spare width in half, and the
              // loose Flexible's unused half parked the right-hand buttons
              // near the middle of a wide window.
              Expanded(
                child: Row(
                  children: [
                    const Flexible(child: MimiTitle('Alerts')),
                    const SizedBox(width: 10),
                    _markAllRead(widget.userChannelSvc),
                  ],
                ),
              ),
              // No "+ Custom Alert" here: alert authoring lives on each
              // event's desk, not on the home alerts screen.
              const SizedBox(width: 10),
              _notificationSettings(context, widget.userChannelSvc),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState(ThemeData theme) {
    return const Center(
      child: MimiEmptyState(
        icon: Icons.notifications_none,
        title: 'Nothing here yet',
        line: 'Alerts, friend activity, and community updates show up here.',
      ),
    );
  }

  static String _timeLabel(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final m = t.minute.toString().padLeft(2, '0');
    final ap = t.hour < 12 ? 'AM' : 'PM';
    return '$h:$m $ap';
  }

  // ====================================================================
  // ALERTS FEED – ONE CARD, its days as labels inside it: the Rundown's and
  // the desk's shape (draft A, Sep 28 2026). An unread alert is a row like
  // the rest, marked by its bold words and a blue dot – it was a raised card
  // of its own with a sky stripe down its edge, between flat cards, under
  // day headings. "⚡ automation ran" bookkeeping still collapses into one
  // quiet expandable line per app per day, a row of the same card.
  // ====================================================================

  // The house's blue ink. This was its own lighter blue (#4AA3C7), a second
  // near-miss of the sky blue carrying words; the event name on a card, the
  // initials in a tile and the Open / Explore links all read in `kMimiInk`.
  Color get _accentInk => context.house.ink;

  List<Widget> _feedRows(ThemeData theme, List<_FeedItem> feed) {
    final rows = <Widget>[];

    bool isAuto(_FeedItem i) =>
        i.category == _Category.app &&
        i.openBuildId != null &&
        i.title.trimLeft().startsWith('⚡');

    DateTime dayOf(_FeedItem i) =>
        DateTime(i.time.year, i.time.month, i.time.day);

    int idx = 0;
    while (idx < feed.length) {
      final day = dayOf(feed[idx]);
      final dayItems = <_FeedItem>[];
      while (idx < feed.length && dayOf(feed[idx]) == day) {
        dayItems.add(feed[idx]);
        idx++;
      }

      // The day, written as both lists write it ("Mon 21 Sep").
      rows.add(MimiGroupLabel(listDayLabel(day)));

      // Reminders and social items are rows; system-automation rows are
      // pulled aside per app and drawn as one collapsed ghost line.
      final autosByApp = <int, List<_FeedItem>>{};
      for (final item in dayItems) {
        if (isAuto(item)) {
          autosByApp.putIfAbsent(item.openBuildId!, () => []).add(item);
        } else {
          rows.add(_alertCard(theme, item));
        }
      }
      autosByApp.forEach((buildId, autos) {
        final key = '${day.toIso8601String()}#$buildId';
        rows.add(_ghostAutoRow(theme, key, autos));
        if (_expandedAutoGroups.contains(key)) {
          for (final a in autos) {
            rows.add(_alertCard(theme, a, compact: true));
          }
        }
      });
    }
    // The hairline clears the picture (14 + 40 + 12).
    return [MimiCard.rows(rows: rows, indent: 66)];
  }

  // Leading emoji cluster (e.g. "💖 Remember…") — promoted to the tile so
  // identity isn't shown twice. Returns (emoji|null, remaining title).
  static (String?, String) _stripLeadingEmoji(String title) {
    final m = RegExp(
      r'^\s*((?:[☀-➿⬀-⯿]|[\uD83C-\uD83E][\uDC00-\uDFFF])'
      r'(?:️|[\uD83C-\uD83E][\uDC00-\uDFFF]|‍(?:[☀-➿]|[\uD83C-\uD83E][\uDC00-\uDFFF]))*)\s+',
    ).firstMatch(title);
    if (m == null) return (null, title);
    return (m.group(1), title.substring(m.end));
  }

  String _metaTime(DateTime t) {
    final now = DateTime.now();
    final sameDay =
        t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay ? _relativeTime(t) : _timeLabel(t);
  }

  Widget _metaDot(ThemeData theme) => Container(
        width: 3,
        height: 3,
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(2),
        ),
      );

  Widget _alertCard(ThemeData theme, _FeedItem item, {bool compact = false}) {
    final scheme = theme.colorScheme;
    final unread = item.alert?.isUnread == true;
    final (emoji, title) = _stripLeadingEmoji(item.title);

    // READ AND UNREAD, ON ONE CARD (draft A, Sep 28 2026). Unread: the title
    // bold in the full ink, and the blue dot on the right. Read: the title at
    // normal weight in the muted ink – it loses prominence, not contrast.
    return _HoverReveal(
      // ONE MENU, TWO GESTURES. The long-press below has been the only way to
      // reach a row's actions, which on a desktop is a gesture nobody tries —
      // so on a pointer device the same sheet gets a control that appears
      // under the cursor. Deliberately the SAME sheet: a quick edit that
      // offered a different set from the long-press would be a second menu to
      // keep in step, and the two would drift.
      //
      // It reveals on HOVER, so it costs nothing on a device that has no
      // pointer — there the long-press is the path and always was.
      action: _quickEditButton(theme, item),
      child: InkWell(
        onTap: () => _markRead(item),
        // Long-press opens the row's actions — the same sheet the hover
        // control opens on a pointer device.
        onLongPress: () => _showAlertActions(item),
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14, compact ? 8 : 12, 12,
                  compact ? 8 : 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // App alerts open via their icon (and app-name label below)
                  // instead of a separate CTA button.
                  _openWrap(
                    item,
                    _emojiTile(theme, item, emoji, size: compact ? 30 : 40),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.35,
                            fontSize: compact ? MimiType.rowLine : null,
                            // A read row's words step back with its card.
                            // Not a contrast cut — `onSurfaceVariant` is the
                            // palette's readable muted ink, the same one the
                            // meta line below already uses.
                            color: compact || !unread
                                ? scheme.onSurfaceVariant
                                : null,
                            fontWeight: unread ? FontWeight.w600 : null,
                          ),
                        ),
                        const SizedBox(height: 4),
                        // RENDER-PLAN part 2: the event's name and the time
                        // were a Row that could not give way, and an event
                        // name is as long as its host made it — 380px over at
                        // Android's 2.0x text. They wrap now: the name wraps
                        // inside the line, and the time moves under it before
                        // anything is cut off. The gaps are padding, not
                        // Wrap spacing (see _inlineRun in ast_renderer.dart).
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          runSpacing: 2,
                          children: [
                            if (item.appChip != null)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: _openWrap(
                                  item,
                                  Text(
                                    item.appChip!,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: _accentInk,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            // The dot travels WITH the time: rendered at 3.1x,
                            // a dot on its own was stranded at the start of
                            // the next line ("· now").
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (item.appChip != null) ...[
                                  _metaDot(theme),
                                  const SizedBox(width: 6),
                                ],
                                Text(
                                  _metaTime(item.time),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            // NO "Who's Mimi?" HERE (owner, Sep 17 2026): one
                            // place, where Mimi already is – her card in the
                            // event's group chat. A row's "Mimi, for Sam:" and
                            // the one-time introduction say enough here.
                          ],
                        ),
                        ..._inlineActions(theme, item),
                      ],
                    ),
                  ),
                  if (unread && !compact)
                    Padding(
                      padding: const EdgeInsets.only(left: 8, top: 16),
                      child: _unreadDot(10),
                    ),
                  _cardTrailing(theme, item),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Unread, as a mark: the house ink, which reads on the white card (the
  /// sky it was is the palette's lightest colour).
  Widget _unreadDot(double size) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: context.house.ink, shape: BoxShape.circle),
      );

  /// The control the hover reveals. Opens the row's own sheet — the same one
  /// a long-press opens on a device.
  Widget _quickEditButton(ThemeData theme, _FeedItem item) {
    // Named, so a screen reader says what it opens – it read as a nameless
    // button (WALK-LOG journey 4). The tooltip says the same on hover.
    return Tooltip(
      message: 'More for this notification',
      // The Semantics below names it once; the tooltip said it a second time.
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: 'More for this notification',
        excludeSemantics: true,
        // The node carries the tap itself (WALK-LOG journey 7).
        onTap: () => _showAlertActions(item),
        child: Material(
          color: theme.colorScheme.surface,
          shape: const CircleBorder(),
          elevation: 2,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _showAlertActions(item),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                Icons.more_horiz,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// TURN AN ALERT OFF FROM THE ROW IT JUST SENT.
  ///
  /// The moment somebody wants to stop an alert is the moment they are reading
  /// one, and until now the only way through was a nameless icon in the
  /// corner opening a panel that lists every rule on the account.
  ///
  /// The rule SURVIVES — this pauses it, the same call the manage panel's own
  /// toggle makes — so the undo below is a real undo and the alert's history
  /// is still there. Only a row with a rule behind it can offer this: the
  /// platform's own manager pushes carry no `rule_id`, and what runs on an
  /// event is the desk's "Runs by itself", not a row's to revoke.
  Future<void> _turnOffAlert(_FeedItem item) async {
    final ruleId = item.alert?.ruleId;
    if (ruleId == null) return;

    try {
      await widget.userChannelSvc.setNotificationRuleEnabled(ruleId, false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: const Text('Alert paused'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => widget.userChannelSvc
                .setNotificationRuleEnabled(ruleId, true),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  // The collapsed "system bookkeeping" line: one per app per day.
  Widget _ghostAutoRow(ThemeData theme, String key, List<_FeedItem> autos) {
    final expanded = _expandedAutoGroups.contains(key);
    final anyUnread = autos.any((a) => a.alert?.isUnread == true);
    final app = autos.first.appChip ?? 'a page';
    final n = autos.length;

    return InkWell(
      onTap: () => setState(() {
        if (!_expandedAutoGroups.remove(key)) _expandedAutoGroups.add(key);
      }),
      child: Padding(
        // A row of the feed's card, at its rows' inset.
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            // Expanded (not Flexible + Spacer): with TWO flex children the
            // free space was split between them, so the chevron's position
            // became a function of the TEXT LENGTH — every app's rows lined
            // up with themselves and nothing else. One flex child = the
            // chevron pins to the right edge on every row.
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      '⚡ $n automation${n == 1 ? '' : 's'} ran in $app',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.85),
                      ),
                    ),
                  ),
                  if (anyUnread) ...[
                    const SizedBox(width: 6),
                    _unreadDot(6),
                  ],
                ],
              ),
            ),
            Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  // Tap-to-open wrapper for an app alert's icon tile and app-name label —
  // the card's way into the app (no separate CTA button; marks read too).
  Widget _openWrap(_FeedItem item, Widget child) {
    final bid = item.openBuildId;
    if (item.category != _Category.app || bid == null) return child;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        _markRead(item);
        _openItem(item, bid);
      },
      child: child,
    );
  }

  // Right-edge CTA for the cards that still need one: Open on an accepted
  // invite, Explore on community items. Plain app alerts open via their
  // icon/app label instead.
  // Long-press actions for an alert card: mark read, open the event, and
  // pause the rule behind it.
  void _showAlertActions(_FeedItem item) {
    final bid = item.openBuildId;
    showAdaptiveSheet<void>(
      context: context,
      showDragHandle: true,
      maxWidth: 420,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.alert?.isUnread == true)
              ListTile(
                leading: const Icon(Icons.done),
                title: const Text('Mark read'),
                onTap: () {
                  _markRead(item);
                  Navigator.of(ctx).pop();
                },
              ),
            if (bid != null)
              ListTile(
                leading: const Icon(Icons.open_in_new),
                title: Text(item.publicMemory ? 'Open memory' : 'Open event'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _markRead(item);
                  _openItem(item, bid);
                },
              ),
            // ONLY WHERE THERE IS A RULE TO PAUSE. An alert somebody set up
            // carries its `rule_id`; the platform's own manager pushes do not,
            // and what runs by itself on an event is the desk's list, not a
            // single row's to revoke.
            if (item.alert?.ruleId != null)
              ListTile(
                leading: const Icon(Icons.notifications_off_outlined),
                title: const Text('Turn this alert off'),
                subtitle: const Text('Pauses it – the alert and its history stay'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _turnOffAlert(item);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _cardTrailing(ThemeData theme, _FeedItem item) {
    // TEAMS-PLAN §2: a line about a team opens the team.
    final team = item.openTeamId;
    if (team != null && item.teamInviteId == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: TextButton(
          onPressed: () {
            _markRead(item);
            _openTeam(team);
          },
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            foregroundColor: _accentInk,
            textStyle: const TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [Text('Open'), Icon(Icons.arrow_forward, size: 14)],
          ),
        ),
      );
    }
    final bid = item.openBuildId;
    if (bid == null) return const SizedBox.shrink();

    final String label;
    switch (item.category) {
      case _Category.appInvite:
        label = 'Open';
        break;
      case _Category.community:
        label = 'Explore';
        break;
      default:
        return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: TextButton(
        onPressed: () {
          _markRead(item);
          _openItem(item, bid);
        },
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          foregroundColor: _accentInk,
          textStyle: const TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            const Icon(Icons.arrow_forward, size: 14),
          ],
        ),
      ),
    );
  }

  // Inline Accept/Decline-style actions, unchanged in behavior — they now
  // live inside the card body. The yes is a house pill and the no a quiet
  // link: a feed can hold a dozen of these, and a sky-blue fill on every card
  // would be a dozen "one main actions" on one screen.
  // RENDER-PLAN part 2: the yes and the no share a line when they fit, and
  // the no moves under the yes when they do not — at iOS's 3.1x text the pair
  // was wider than the card (52px over). The gap is padding, not Wrap spacing.
  Widget _yesNo(Widget yes, Widget no) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 4,
        children: [
          Padding(padding: const EdgeInsets.only(right: 8), child: yes),
          no,
        ],
      );

  List<Widget> _inlineActions(ThemeData theme, _FeedItem item) {
    return [
      if (item.teamInviteId != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _yesNo(
            MimiPill(
              key: ValueKey('alerts-team-join-${item.teamInviteId}'),
              label: 'Join the team',
              onPressed: () => _respondToTeamInvite(item, true),
            ),
            MimiLink(
              key: ValueKey('alerts-team-no-${item.teamInviteId}'),
              label: 'No thanks',
              onPressed: () => _respondToTeamInvite(item, false),
            ),
          ),
        ),
      if (item.category == _Category.friendRequest)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _yesNo(
            MimiPill(
              label: 'Accept',
              onPressed: () => _respondToRequest(item.friendId!, 'accept'),
            ),
            MimiLink(
              label: 'Ignore',
              onPressed: () => _respondToRequest(item.friendId!, 'decline'),
            ),
          ),
        ),
      if (item.category == _Category.appInvite &&
          item.inviteId != null &&
          item.inviteWhen != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            item.inviteWhen!,
            style: TextStyle(
              fontSize: MimiType.rowLine,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      if (item.category == _Category.appInvite &&
          item.inviteId != null &&
          item.inviteCohost)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _yesNo(
            MimiPill(
              label: 'Accept',
              onPressed: () => _respondToInvite(item, 'accepted'),
            ),
            MimiLink(
              label: 'Decline',
              onPressed: () => _respondToInvite(item, 'declined'),
            ),
          ),
        ),
      // UX-AUDIT-2 H2: ONE TAP ANSWERS. Accept used to make them a member and
      // record nothing, so every account holder answered twice; Decline
      // recorded no "no" the host could count. The three answers the page
      // offers, right on the invitation.
      if (item.category == _Category.appInvite &&
          item.inviteId != null &&
          !item.inviteCohost)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 4,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: MimiPill(
                  label: 'Going',
                  onPressed: () => _answerInvite(item, 'going'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: MimiPill(
                  label: 'Maybe',
                  onPressed: () => _answerInvite(item, 'maybe'),
                ),
              ),
              MimiLink(
                label: "Can't go",
                onPressed: () => _answerInvite(item, 'no'),
              ),
            ],
          ),
        ),
      // JOIN REQUESTS (Phase 6r2): inline approve/decline while pending; a
      // settled label once handled (the row stays — the feed is history).
      if (item.joinRequestId != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: item.joinHandled == null
              ? _yesNo(
                  MimiPill(
                    label: 'Approve',
                    onPressed: () => _respondToJoinRequest(item, true),
                  ),
                  MimiLink(
                    label: 'Decline',
                    onPressed: () => _respondToJoinRequest(item, false),
                  ),
                )
              : Row(
                  children: [
                    Icon(
                      item.joinHandled == 'approved'
                          ? Icons.check_circle_outline
                          : Icons.do_not_disturb_on_outlined,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      item.joinHandled == 'approved'
                          ? 'Approved – they\'re in'
                          : 'Declined',
                      style: TextStyle(
                        fontSize: MimiType.caption,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
        ),
    ];
  }

  String? _buildEmoji(int buildId) {
    for (final b in widget.userChannelSvc.builds) {
      if (b.id == buildId) return b.icon;
    }
    return null;
  }

  // The message's own emoji leads; falls back to the app's launcher emoji,
  // then initials (people), then the category icon.
  Widget _emojiTile(ThemeData theme, _FeedItem item, String? emoji,
      {double size = 40}) {
    final bid = item.openBuildId;
    final glyph = emoji ??
        ((item.category == _Category.app && bid != null)
            ? _buildEmoji(bid)
            : null);

    final Widget child;
    if (glyph != null &&
        glyph.trim().isNotEmpty &&
        !glyph.startsWith('hero-')) {
      child = Text(glyph, style: TextStyle(fontSize: size * 0.5));
    } else if (item.initials != null) {
      child = Text(
        item.initials!,
        style: TextStyle(
          fontSize: MimiType.caption,
          fontWeight: FontWeight.w700,
          color: context.house.circleInk,
        ),
      );
    } else {
      child = Icon(
        item.icon,
        size: size * 0.45,
        color: theme.colorScheme.onSurfaceVariant,
      );
    }

    // THE EVENT'S OWN PICTURE on an alert about one (walk, Sep 28 2026), the
    // drawing its card on the home wears – the home's Needs you rows show it
    // too. Anything else (a friend, the platform) sits in the kit's grey
    // circle, not the sky-tinted square it had to itself.
    Build? event;
    for (final b in widget.userChannelSvc.builds) {
      if (b.id == bid) event = b;
    }
    if (event != null) {
      return SizedBox(
        width: size,
        height: size,
        child: EventArtwork(
          event: event,
          art: widget.userChannelSvc.archiveArtFor(event.id),
          labelled: false,
          glyphSize: size * 0.5,
          borderRadius: BorderRadius.circular(size / 4),
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: context.house.circle, shape: BoxShape.circle),
      child: child,
    );
  }

  static String _relativeTime(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'now';
    if (d.inMinutes < 60) return '${d.inMinutes}m';
    if (d.inHours < 24) return '${d.inHours}h';
    if (d.inDays < 7) return '${d.inDays}d';
    return '${t.month}/${t.day}';
  }
}

// ======================================================================
// Feed item — normalizes the three sources into one renderable shape.
// ======================================================================

enum _Category { app, social, friendRequest, appInvite, community }

class _FeedItem {
  final DateTime time;
  final String title;
  final _Category category;
  final IconData icon;
  final String? initials;
  final String? appChip;
  final int? openBuildId;
  final int? friendId;
  final int? inviteId;
  // UX-AUDIT-2 H2: a pending guest invitation answers the RSVP itself
  // (Going | Maybe | Can't); a co-host ask keeps Accept/Decline. `inviteWhen`
  // is the server's "Sat, Oct 12 · 7 PM · at Rosa's" line for the card.
  final bool inviteCohost;
  final String? inviteWhen;
  final String? blastPrefill;
  // HOST-PLAN: the audience a suggested blast targets, and the question a
  // manager-brief push pre-asks.
  final String? blastAudience;
  final String? askAssistant;

  /// ASSISTANT-BLUEPRINT: the desk tab a row about the desk opens on, or the
  /// one decision (`{intent}` / `{concern}`) it opens straight to.
  final String? openDesk;
  final Map<String, String>? openDecision;

  /// MESSAGES-PLAN: the Messages tab a row about a private line opens on.
  final int? openMessagesTab;
  final NotificationItem? alert;
  final String? alertCategory;

  // JOIN REQUESTS (Phase 6r2): a join_request alert renders inline
  // Approve/Decline (deliveryId names it); once handled, a settled label.
  final int? joinRequestId;
  final String? joinHandled;

  // PUBLIC-MEMORIES-PLAN: a friend's memory (or their photos in one) of an
  // event this person was never on – the tap opens the PUBLIC memory, not
  // the event.
  final bool publicMemory;

  /// TEAMS-PLAN §2: an invitation to organize for this team, answered on the
  /// row; and the team a row opens (an invitation, or "You joined …").
  final int? teamInviteId;
  final int? openTeamId;

  _FeedItem({
    required this.time,
    required this.title,
    required this.category,
    this.icon = Icons.notifications_outlined,
    this.initials,
    this.appChip,
    this.openBuildId,
    this.friendId,
    this.inviteId,
    this.inviteCohost = false,
    this.inviteWhen,
    this.blastPrefill,
    this.blastAudience,
    this.askAssistant,
    this.openDesk,
    this.openDecision,
    this.openMessagesTab,
    this.alert,
    this.alertCategory,
    this.joinRequestId,
    this.joinHandled,
    this.publicMemory = false,
    this.teamInviteId,
    this.openTeamId,
  });

  bool get tappable => openBuildId != null;

  // Notification-preference category key (for muting in the settings sheet).
  String get prefKey {
    // App deliveries carry a server-stamped category (my_alerts | app_activity).
    if (category == _Category.app &&
        alertCategory != null &&
        alertCategory!.isNotEmpty) {
      return alertCategory!;
    }
    switch (category) {
      case _Category.app:
        return 'app_activity';
      case _Category.social:
        return 'social';
      case _Category.friendRequest:
        return 'friend_requests';
      case _Category.appInvite:
        return 'app_invites';
      case _Category.community:
        return 'community';
    }
  }

  factory _FeedItem.fromAlert(NotificationItem n, UserChannelService svc) {
    final isApp = n.buildId != null;

    // THE EVENT'S NAME, FROM THE SERVER, which now sends it on both the list
    // and the live push (`build_title`).
    //
    // This used to be resolved here by scanning `svc.builds` — and the scan
    // MISSED constantly. The launcher list does not carry a page shared with
    // you until that list refreshes, and on a cold open into the
    // bell it may not be loaded at all. Every miss printed the literal word
    // "Page" in the slot where an event's name belongs, so a full timeline
    // read "Page · 11m" on every row and told you nothing about which of your
    // events each one was.
    //
    // The launcher list stays as the FALLBACK, for a row delivered by an
    // older server that sends no title — not as the source.
    String? chip = n.buildTitle;
    if (chip == null && isApp) {
      for (final b in svc.builds) {
        if (b.id == n.buildId) {
          chip = b.title;
          break;
        }
      }
      // AND NO PLACEHOLDER. "Page" in a name's slot is worse than an empty
      // slot: it looks like an answer. The row simply drops the chip, and the
      // time still reads.
    }
    final kind = n.data['kind']?.toString();
    // ASSISTANT-BLUEPRINT §3.6: a notification about ONE decision opens it,
    // over the event. One about the desk opens the desk on the tab it is
    // about – these used to open it by asking Mimi a canned question, a model
    // call on every tap for a list the desk already had.
    final open = n.data['open']?.toString();
    final decision = open == 'decision'
        ? <String, String>{
            if ('${n.data['intent'] ?? ''}'.isNotEmpty) 'intent': '${n.data['intent']}',
            if ('${n.data['concern'] ?? ''}'.isNotEmpty) 'concern': '${n.data['concern']}',
          }
        : const <String, String>{};
    // MESSAGES-PLAN: a guest's private line lands in Messages – a host on
    // Guests, the guest on their own line – never on the desk.
    final messagesTab = switch (kind) {
      'host_message' => kGuestsTab,
      'host_reply' => kHostLineTab,
      _ => null,
    };
    final deskTab = decision.isNotEmpty || messagesTab != null
        ? null
        : switch (kind) {
            'concerns' || 'message_reported' || 'rsvp_request' || 'spot_opened' => 'needs',
            'care_sent' || 'auto_chase_sent' => 'done',
            _ => open == 'desk' ? 'needs' : null,
          };
    return _FeedItem(
      time: n.insertedAt,
      // A host corrected it after sending: it says so.
      title: (n.data['edited_at'] ?? '').toString().isNotEmpty
          ? '${n.message} (edited)'
          : n.message,
      category: isApp ? _Category.app : _Category.social,
      icon: _iconForKind(kind, isApp),
      appChip: chip,
      openBuildId: n.buildId,
      // GAP-PLAN B2: a "blast a reminder?" nudge opens the event with the
      // composer prefilled.
      blastPrefill: kind == 'blast_suggested'
          ? n.data['prefill']?.toString()
          : null,
      blastAudience: kind == 'blast_suggested' ? n.data['audience']?.toString() : null,
      // HOST-PLAN §3c: a manager_brief push opens the assistant pre-asked.
      askAssistant: kind == 'manager_brief' ? n.data['question']?.toString() : null,
      openDesk: deskTab,
      openDecision: decision.isEmpty ? null : decision,
      openMessagesTab: messagesTab,
      // TEAMS-PLAN §2: "You joined Lincoln Robotics" opens the team.
      openTeamId: kind == 'team' ? int.tryParse('${n.data['team_id'] ?? ''}') : null,
      alert: n,
      alertCategory: n.data['category']?.toString(),
      // JOIN REQUESTS (Phase 6r2): actionable until handled.
      joinRequestId: kind == 'join_request' ? n.id : null,
      joinHandled: kind == 'join_request'
          ? n.data['handled']?.toString()
          : null,
      publicMemory: n.data['open']?.toString() == 'memory',
    );
  }

  // An app invite feed card. PENDING -> actionable ("<sender> invited you to
  // <app>", Accept/Decline via inviteId). RESOLVED -> a permanent history row
  // ("You joined …" / "You declined …") with inviteId null (no buttons),
  // timed by WHEN it was answered. The timeline is a timeline: answering an
  // invite flips the row's state, it doesn't erase it.
  static _FeedItem? fromInvite(Map<String, dynamic> inv) {
    final id = (inv['id'] as num?)?.toInt();
    if (id == null) return null;

    final sender = (inv['sender'] is Map)
        ? Map<String, dynamic>.from(inv['sender'])
        : const <String, dynamic>{};
    final name = (sender['signature_name'] ??
            sender['username'] ??
            sender['display_handle'] ??
            inv['sender_email'] ??
            'Someone')
        .toString();
    final appTitle = inv['build_title']?.toString() ?? 'a page';
    final status = inv['status']?.toString() ?? 'pending';

    switch (status) {
      case 'accepted':
        return _FeedItem(
          time: _parseTime(inv['updated_at'] ?? inv['inserted_at']),
          title: 'You joined "$appTitle" – invited by $name',
          category: _Category.appInvite,
          icon: Icons.check_circle_outline,
          initials: _initials(name),
          appChip: appTitle,
          openBuildId: (inv['build_id'] as num?)?.toInt(),
        );
      case 'declined':
        return _FeedItem(
          time: _parseTime(inv['updated_at'] ?? inv['inserted_at']),
          title: 'You declined $name\'s invite to "$appTitle"',
          category: _Category.appInvite,
          icon: Icons.cancel_outlined,
          initials: _initials(name),
          appChip: appTitle,
        );
      default:
        final cohost = inv['as_cohost'] == true;
        final when = [inv['when'], inv['place']]
            .whereType<String>()
            .where((s) => s.trim().isNotEmpty)
            .join(' ');
        return _FeedItem(
          time: _parseTime(inv['inserted_at']),
          title: cohost
              ? '$name asked you to co-host "$appTitle"'
              : '$name invited you to "$appTitle"',
          category: _Category.appInvite,
          icon: Icons.mail_outline,
          initials: _initials(name),
          appChip: appTitle,
          inviteId: id,
          inviteCohost: cohost,
          inviteWhen: when.isEmpty ? null : when,
        );
    }
  }

  /// TEAMS-PLAN §2: "Sam asked you to organize events for Lincoln Robotics",
  /// answered on the row. It leaves the list once answered; the answer stays
  /// as a line of its own ("You joined …").
  factory _FeedItem.fromTeamInvite(TeamSummary t) {
    final from = (t.invitedBy ?? '').trim().isEmpty ? 'Someone' : t.invitedBy!.trim();
    return _FeedItem(
      time: t.invitedAt ?? DateTime.now(),
      title: '$from asked you to organize events for ${t.name}',
      category: _Category.appInvite,
      icon: Icons.groups_outlined,
      initials: _initials(from),
      teamInviteId: t.id,
      openTeamId: t.id,
    );
  }

  factory _FeedItem.fromRequest(FriendRequest r) {
    final name = (r.username != null && r.username!.isNotEmpty)
        ? r.username!
        : 'Someone';
    return _FeedItem(
      time: DateTime.now(),
      title: '$name sent you a friend request',
      category: _Category.friendRequest,
      initials: _initials(name),
      friendId: r.friendId,
    );
  }

  static _FeedItem? fromActivity(Map<String, dynamic> item) {
    final text = (item['message'] ??
            item['text'] ??
            item['summary'] ??
            item['description'])
        ?.toString();
    if (text == null || text.isEmpty) return null;

    final time = _parseTime(item['inserted_at'] ?? item['at'] ?? item['created_at']);
    final name = (item['signature_name'] ?? item['handle'])?.toString();

    return _FeedItem(
      time: time,
      title: text,
      category: _Category.community,
      icon: Icons.explore_outlined,
      initials: name != null ? _initials(name) : null,
    );
  }

  static IconData _iconForKind(String? kind, bool isApp) {
    switch (kind) {
      case 'blast_suggested':
        return Icons.campaign_outlined;
      case 'manager_brief':
        return Icons.assistant_outlined;
      case 'rsvp_closed':
        return Icons.lock_outline;
      case 'rsvp_request':
        return Icons.how_to_reg_outlined;
      case 'rsvp_approved':
      case 'waitlist_let_in':
        return Icons.check_circle_outline;
      case 'spot_opened':
        return Icons.event_seat_outlined;
      case 'concerns':
      case 'message_reported':
        return Icons.flag_outlined;
      case 'care_sent':
      case 'manager_acted':
      case 'manager_shaped':
        return Icons.assistant_outlined;
      case 'cohost_added':
        return Icons.star_outline;
      case 'page_visit':
        return Icons.visibility_outlined;
      case 'guestbook':
        return Icons.drive_file_rename_outline;
      // HostNews (Sep 2026): what people did on your event.
      case 'invite_accepted':
      case 'member_joined':
        return Icons.person_add_alt_1_outlined;
      case 'rsvps':
        return Icons.how_to_reg_outlined;
      case 'stickers':
        return Icons.emoji_emotions_outlined;
      // PUBLIC-MEMORIES-PLAN: a friend's memory, and a friend's photos in one.
      case 'friend_memory':
        return Icons.photo_album_outlined;
      case 'friend_photos':
        return Icons.photo_library_outlined;
    }
    return isApp ? Icons.trending_up : Icons.notifications_outlined;
  }

  // Same UTC-flag trap as NotificationItem._parseDt: parse, then localize,
  // or every day-grouping header on this feed is computed from UTC fields.
  static DateTime _parseTime(dynamic v) {
    if (v is String) return DateTime.tryParse(v)?.toLocal() ?? DateTime.now();
    return DateTime.now();
  }

  static String _initials(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }
}

// ============================================================================
// HOVER REVEAL — a row's quick-edit control, shown while a POINTER is over it.
//
// ITS OWN WIDGET, and that is the whole reason it exists rather than a
// `_hoveredId` field on the screen's state. Hover fires on every row the
// cursor crosses, and a `setState` up there would rebuild the entire feed —
// every card, every day header — on each one. Here the rebuild stops at this
// subtree, which is a Stack with two children.
//
// On a touch device `onEnter` never fires, so this is inert and the long-press
// is the path, exactly as before. Nothing is hidden behind hover alone.
// ============================================================================
class _HoverReveal extends StatefulWidget {
  final Widget child;
  final Widget action;

  const _HoverReveal({required this.child, required this.action});

  @override
  State<_HoverReveal> createState() => _HoverRevealState();
}

class _HoverRevealState extends State<_HoverReveal> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Stack(
        children: [
          widget.child,
          // Positioned inside the card's own margin-free bounds. `IgnorePointer`
          // while hidden so an invisible button can never eat a tap meant for
          // the card underneath it.
          Positioned(
            top: 6,
            right: 6,
            child: IgnorePointer(
              ignoring: !_hovering,
              child: AnimatedOpacity(
                opacity: _hovering ? 1 : 0,
                duration: const Duration(milliseconds: 120),
                child: widget.action,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
