// lib/widgets/event_messages.dart
//
// THE PEOPLE PANEL – two halves, one open at a time (owner, Sep 28 2026).
//
//   Guests     on top: the event's link, the hosts (and adding a co-host), and
//              the guest list with Invite and Check in on its title. The
//              guest list and Invite were the old panel's two header
//              buttons; they are this half now. A guest's private line to
//              the hosts is on the hosts' rows; a host answers it on that
//              guest's row ("Wrote to you"). Only a guest starts one.
//   Messages   at the foot: the event's group chat (CommunityChatPanel) – the
//              same box for a host as for a guest, no "To" picker
//              (MESSAGES-PLAN) – and, for a host once there is a co-host,
//              Everyone · Co-hosts as a switch inside it (HostChatPanel).
//
// A host lands on Guests while nobody but the hosts is in and nobody has
// written – a chat with nobody in it is not the next step – and on Messages
// after that; a guest lands on Messages. On a wide window the panel stands in
// the event's right-hand column, where the desk and Make it yours stand.
//
// `GuestLinesPanel` and the tab constants stay for the wide pane (kept wired,
// not drawn) and for the notification routes, which the event screen sends to
// the right place.
//
// WHAT LEFT, AND WHERE IT WENT. Messages used to carry two lists that are not
// conversations, under names that did not say what they were: a guest's
// "Just you" (what this event sent them, what is still coming, the mute) and
// a host's "Sent" (what they sent to part of the group). "Just you" is the
// event's ALERTS again, behind the bolt – the owner's own rule, "the bolt is
// history only, what reached me" – drawn by `JustYouPanel` through
// `showEventAlerts`. What a host sent is on the desk, under Done, beside
// everything else that went out, marked with who sent it.

import 'package:flutter/material.dart';

import '../models/notification_item.dart';
import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import '../services/user_channel_service.dart';
import 'community_chat_panel.dart';
import 'event_panel.dart';
import 'host_chat_panel.dart';
import 'host_thread_panel.dart';
import 'mimi_ui.dart';
import 'signature_text.dart' show identityName;
import 'house_palette.dart';

/// ALERTS: what this event sent one person – the deliveries, what is still
/// coming, and the mute. Behind the bolt ([showEventAlerts]), and the guest's
/// standing pane beside a wide event.
class JustYouPanel extends StatefulWidget {
  const JustYouPanel({
    super.key,
    required this.userChannelSvc,
    required this.channel,
    required this.buildId,
    required this.tokens,
    this.hug = false,
  });

  final UserChannelService userChannelSvc;
  final BuildChannelService channel;
  final int buildId;
  final DesignTokens tokens;

  /// Size to the content (a pane that should not stand half empty) instead of
  /// filling the box it is given.
  final bool hug;

  @override
  State<JustYouPanel> createState() => _JustYouPanelState();
}

class _JustYouPanelState extends State<JustYouPanel> {
  Map<String, dynamic>? _coming;
  bool _muteBusy = false;

  @override
  void initState() {
    super.initState();
    widget.userChannelSvc.refreshNotifications();
    widget.channel.whatsComing().then((d) {
      if (mounted) setState(() => _coming = d);
    });
    // SEEING IT IS READING IT: the list is on screen, so its badge goes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.userChannelSvc.markBuildRead(widget.buildId);
    });
  }

  Future<void> _setMuted(bool v) async {
    setState(() => _muteBusy = true);
    final settled = await widget.channel.muteEvent(v);
    if (!mounted) return;
    setState(() {
      _muteBusy = false;
      // The SERVER'S answer, never the value we asked for.
      if (settled != null) _coming = {...?_coming, 'muted': settled};
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;

    return ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final mine = widget.userChannelSvc.alertDeliveries
            .where((n) => n.buildId == widget.buildId)
            .toList()
          ..sort((a, b) => b.insertedAt.compareTo(a.insertedAt));

        final comingRows = (_coming?['rows'] is List)
            ? (_coming!['rows'] as List).whereType<Map>().toList()
            : const <Map>[];

        // THE HOUSE SHAPES in the event's colours: one card per group, rows
        // split by hairlines, never a bordered box per row.
        final children = <Widget>[
          if (comingRows.isNotEmpty) _comingCard(comingRows, t),
          if (mine.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 16),
              child: Text(
                'Nothing yet. Anything this event sends you – a change, a reminder, a question – lands here.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.45, color: t.textMuted),
              ),
            )
          else
            _card(t, [for (final n in mine) _row(n, t)]),
          // Only once the server has answered: a failed or preview read comes
          // back empty, and a switch that cannot work should not be offered.
          if (_coming?.containsKey('muted') == true) ...[
            const SizedBox(height: 12),
            _card(t, [_muteRow(t)]),
          ],
        ];

        return ListView(
          shrinkWrap: widget.hug,
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
          children: children,
        );
      },
    );
  }

  /// ONE CARD per group, drawn from [t] rather than the panel scope: this
  /// list also stands as a pane beside the event, outside any panel.
  Widget _card(DesignTokens t, List<Widget> rows, {double indent = 0}) {
    return Container(
      width: double.infinity,
      decoration: eventPanelCardDecoration(t, house: context.house),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 1, indent: indent, color: t.hairline),
              rows[i],
            ],
          ],
        ),
      ),
    );
  }

  Widget _comingCard(List<Map> rows, DesignTokens t) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // A house section heading in the event's face, not a small label.
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 6, 2, 10),
            child: Text(
              "What's coming",
              style: t.headingStyle('h3').copyWith(
                    fontSize: MimiType.section,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                    color: t.textStrong,
                  ),
            ),
          ),
          _card(
            t,
            indent: 60,
            [
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(color: eventPanelGround(t, house: context.house), shape: BoxShape.circle),
                        child: Icon(Icons.schedule, size: 16, color: eventPanelInk(t, house: context.house)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          row['detail']?.toString() ?? '',
                          style: TextStyle(fontSize: MimiType.body, height: 1.35, color: t.text),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(NotificationItem n, DesignTokens t) {
    return InkWell(
      onTap: n.isUnread
          ? () async {
              await widget.userChannelSvc.markNotificationRead(n.id);
              if (mounted) setState(() {});
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.only(top: 6, right: 10),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: n.isUnread ? t.accent : Colors.transparent,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.message,
                    style: TextStyle(
                      fontSize: MimiType.body,
                      height: 1.35,
                      color: t.text,
                      fontWeight: n.isUnread ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        // A host corrected it after sending: it says so.
                        (n.data['edited_at'] ?? '').toString().isNotEmpty
                            ? '${_ago(n.insertedAt)} · edited'
                            : _ago(n.insertedAt),
                        style: TextStyle(fontSize: MimiType.caption, color: t.textFaint),
                      ),
                      // NO "Who's Mimi?" HERE (owner, Sep 17 2026): the one
                      // door is her name on her notices in the group chat.
                    ],
                  ),
                  // A ONE-WAY MESSAGE CAN BE ANSWERED (MESSAGES-PLAN): Reply
                  // starts this guest's private line to the hosts, with the
                  // message in it – the guest starts it, as every line is
                  // started. A host has no Reply on their own event's sends.
                  if (_replyable(n))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: ValueKey('alert-reply:${n.id}'),
                        style: TextButton.styleFrom(
                          foregroundColor: eventPanelInk(t, house: context.house),
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(0, 32),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          FunnelClient.instance.track('guest_line_reply_tapped', buildId: widget.buildId);
                          showHostThread(
                            context,
                            widget.channel,
                            about: '${n.data['broadcast_id']}',
                            aboutText: n.message,
                          );
                        },
                        icon: const Icon(Icons.reply, size: 16),
                        label: const Text('Reply', style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700)),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A message sent to part or all of the event (it carries the send's id),
  /// reaching a guest – never a host, whose own event it is.
  bool _replyable(NotificationItem n) {
    final bid = n.data['broadcast_id'];
    return !widget.channel.isHost && bid is String && bid.isNotEmpty;
  }

  Widget _muteRow(DesignTokens t) {
    final muted = _coming?['muted'] == true;

    // THE ONE SETTING ROW (UX-AUDIT-13 X3): EventPanelSwitchRow, the same
    // yes/no every event page draws – this was a hand-built copy of it.
    return EventPanelSwitchRow(
      key: const ValueKey('mute-event'),
      tokens: t,
      icon: muted ? Icons.notifications_off_outlined : Icons.notifications_none,
      title: 'Mute this event',
      // UX-AUDIT-10 M2: this said muting stopped the reminders, and a
      // message the EVENT PAGE sends one person – your order is ready, your
      // night to cook – is not on the mute path and arrived anyway.
      // Silencing those would be the worse failure, so the words say what
      // the switch does instead of promising what it cannot. "What's
      // coming" carries the same fact.
      subtitle: muted
          ? "Muted. The event can still tell you about your own part in it, and you'll always hear if the plan changes."
          : "Stops Mimi's reminders and chat notifications for this event. The event can still tell you about your own part in it, and you'll always hear if the plan changes.",
      value: muted,
      onChanged: _muteBusy ? null : _setMuted,
    );
  }
  static String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    if (d.inDays < 7) return '${d.inDays}d ago';
    return '${at.month}/${at.day}';
  }
}

/// The tabs' indexes in Messages, wherever they are drawn. Everyone is 0.
const int kCohostsTab = 1;

/// MESSAGES-PLAN (owner, Sep 25 2026): a host's Guests – every guest who has
/// written to the hosts privately.
const int kGuestsTab = 2;

/// MESSAGES-PLAN: a guest's own line to the hosts, once they have written –
/// "Host", or "Hosts" when there is more than one.
const int kHostLineTab = 3;

/// The switch between the conversations, drawn in the event's own palette.
/// Used by the dialog and by the host's standing Messages pane, so the two
/// cannot drift. Drawn only when there is more than one conversation.
class MessagesTabs extends StatelessWidget {
  const MessagesTabs({
    super.key,
    required this.index,
    required this.onSelect,
    required this.tokens,
    this.everyoneBadge = 0,
    this.compact = false,
    this.showCohosts = false,
    this.cohostsBadge = 0,
    this.showGuests = false,
    this.guestsBadge = 0,
    this.hostLineLabel,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final DesignTokens tokens;
  final int everyoneBadge;

  /// THE CO-HOSTS CHAT (owner, Sep 25 2026): the hosting team's room, beside
  /// Everyone. In People it shows once there is a co-host (owner, Sep 28
  /// 2026); adding one is in Guests. Its index is [kCohostsTab] wherever it
  /// is drawn.
  final bool showCohosts;
  final int cohostsBadge;

  /// A host's Guests ([kGuestsTab]); the badge is how many wait on an answer.
  final bool showGuests;
  final int guestsBadge;

  /// A guest's own line ([kHostLineTab]) – "Host" or "Hosts"; null hides it.
  final String? hostLineLabel;

  /// Pane-header size (the header is a fixed 44).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    // THE HOUSE SWITCH (DESIGN-SYSTEM rule 4), in the event's colours – this
    // was the last hand-built copy of it. The badges are its segment counts.
    // It shares the header's width with the buttons beside it: each label
    // scales down to fit, and at a large text size the switch keeps its
    // labels whole and scrolls sideways rather than running past close.
    //
    // Its words set its height (IntrinsicHeight): in a header row a segment
    // would otherwise grow to the whole row's height – the switch stood a
    // head taller than the round buttons beside it.
    return IntrinsicHeight(
      child: MimiSwitch<int>(
        value: index,
        tokens: tokens,
        compact: compact,
        expand: true,
        onChanged: onSelect,
        segments: [
          MimiSegment(0, 'Everyone', count: everyoneBadge, key: const ValueKey('messages-tab-everyone')),
          if (showCohosts) MimiSegment(kCohostsTab, 'Co-hosts', count: cohostsBadge, key: const ValueKey('messages-tab-cohosts')),
          if (showGuests) MimiSegment(kGuestsTab, 'Guests', count: guestsBadge),
          if (hostLineLabel != null) MimiSegment(kHostLineTab, hostLineLabel!),
        ],
      ),
    );
  }
}

/// The guest's tab label for their own line: "Host", or "Hosts" when there
/// is more than one; null until they have written (MESSAGES-PLAN).
String? hostLineTabLabel(BuildChannelService channel) {
  if (channel.isHost) return null;
  final line = channel.ownHostLine;
  if (line == null || line['started'] != true) return null;
  return ((line['hosts'] as num?)?.toInt() ?? 1) > 1 ? 'Hosts' : 'Host';
}

/// MESSAGES → GUESTS (MESSAGES-PLAN): every guest who has written to the
/// hosts privately, newest first, a dot on those still waiting for an
/// answer. A row opens the line to answer it. Only a guest starts one, so an
/// empty list says so rather than offering to write to anybody.
class GuestLinesPanel extends StatefulWidget {
  const GuestLinesPanel({super.key, required this.channel, required this.tokens});

  final BuildChannelService channel;
  final DesignTokens tokens;

  @override
  State<GuestLinesPanel> createState() => _GuestLinesPanelState();
}

class _GuestLinesPanelState extends State<GuestLinesPanel> {
  List<Map<String, dynamic>>? _threads;

  @override
  void initState() {
    super.initState();
    widget.channel.hostThreadChanged.addListener(_load);
    _load(track: true);
  }

  @override
  void dispose() {
    widget.channel.hostThreadChanged.removeListener(_load);
    super.dispose();
  }

  Future<void> _load({bool track = false}) async {
    final list = await widget.channel.hostThreads();
    if (!mounted) return;
    setState(() => _threads = list ?? const []);
    if (track) {
      FunnelClient.instance.track('guest_lines_opened', buildId: widget.channel.buildId, props: {
        'waiting': (list ?? const []).where((r) => r['waiting'] == true).length,
      });
    }
  }

  Future<void> _open(Map<String, dynamic> row) async {
    FunnelClient.instance.track('guest_line_opened', buildId: widget.channel.buildId, props: {'waiting': row['waiting'] == true});
    await showHostThread(context, widget.channel, memberKey: '${row['member_key']}', name: '${row['name'] ?? ''}', entry: 'messages');
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final rows = _threads;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Text(
            "No guest has written to you privately yet. When one does – a question, a note with their RSVP, a reply to your message – it lands here, and only the hosts see it.",
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: MimiType.body, height: 1.45, color: t.textMuted),
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      children: [
        Container(
          decoration: eventPanelCardDecoration(t, house: context.house),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) Divider(height: 1, thickness: 1, indent: 60, color: t.hairline),
                  _row(rows[i], t),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(Map<String, dynamic> r, DesignTokens t) {
    final waiting = r['waiting'] == true;
    final name = '${r['name'] ?? 'A guest'}';
    final at = DateTime.tryParse('${r['at'] ?? ''}')?.toLocal();
    final last = '${r['last'] ?? ''}';
    return InkWell(
      key: ValueKey('guest-line:${r['member_key']}'),
      onTap: () => _open(r),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: eventPanelGround(t, house: context.house), shape: BoxShape.circle),
              child: Text(
                name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w800, color: eventPanelInk(t, house: context.house)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: waiting ? FontWeight.w800 : FontWeight.w600, color: t.text),
                        ),
                      ),
                      if (at != null) Text(messagesAgo(at), style: TextStyle(fontSize: MimiType.caption, color: t.textFaint)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    r['from'] == 'host' ? 'You: $last' : last,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t.textMuted),
                  ),
                ],
              ),
            ),
            if (waiting)
              Container(
                width: 9,
                height: 9,
                margin: const EdgeInsets.only(left: 8, top: 6),
                decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
              ),
          ],
        ),
      ),
    );
  }
}

/// Short relative times, one spelling for the lists in Messages.
String messagesAgo(DateTime at) => _JustYouPanelState._ago(at);

/// THE PANEL'S TWO HALVES (owner, Sep 28 2026). One is open at a time and
/// fills the panel; the other is a row pinned to its edge that opens it.
///
///   host   Guests on top – the link, the hosts, the guest list – and
///          Messages at the foot.
///   guest  Alerts on top and Messages at the foot. Who's coming and inviting
///          are secondary to a guest: Guests is a page the header's button
///          opens over the halves, with back to return.
enum PeopleSection { guests, messages, alerts }

/// Turns an open People panel to a half – and, for Messages, a conversation
/// ([kCohostsTab] or Everyone, 0): a notification, a desk row, the invite
/// after the first Save. A fresh instance each time, so the same ask twice
/// still lands.
class PeopleRequest {
  PeopleRequest(this.section, {this.tab = 0});
  final PeopleSection section;
  final int tab;
}

/// Draws the Guests half: the link, the hosts and the guest list, which live
/// with the event screen. [directory] is the guest list the panel has already
/// read (`list_members`), or null while it is on its way; the half hands every
/// fresh read back through [onDirectory], so the closed row's counts follow
/// the list.
typedef PeopleGuestsBuilder = Widget Function(
  BuildContext context,
  Map<String, dynamic>? directory,
  ValueChanged<Map<String, dynamic>> onDirectory,
);

/// Open the event's PEOPLE PANEL over the event: Guests and Messages, one
/// open at a time. [section] asks for a half; without it a guest lands on
/// Messages, and a host on Guests while nobody but the hosts is in and nobody
/// has written – on Messages otherwise. [messagesTab] is Everyone (0) or, for
/// a host, [kCohostsTab]. [onCopyLink] copies the event's link from the
/// Guests row without opening it; null leaves the button out.
Future<void> showEventPeople({
  required BuildContext context,
  required BuildChannelService channel,
  required UserChannelService userChannelSvc,
  required int buildId,
  required DesignTokens tokens,
  required int currentUserId,
  required PeopleGuestsBuilder guests,
  VoidCallback? onCopyLink,
  PeopleSection? section,
  int messagesTab = 0,
  String door = 'toolbar',
}) {
  return showEventPanel<void>(
    context: context,
    tokens: tokens,
    barrierLabel: 'People',
    builder: (_) => EventPeoplePage(
      channel: channel,
      userChannelSvc: userChannelSvc,
      buildId: buildId,
      tokens: tokens,
      currentUserId: currentUserId,
      guests: guests,
      onCopyLink: onCopyLink,
      section: section,
      messagesTab: messagesTab,
      door: door,
    ),
  );
}

/// The People panel's first page – over the event ([showEventPeople]), or
/// standing in the event's right-hand column on a wide window, where the desk
/// and Make it yours stand.
class EventPeoplePage extends StatefulWidget {
  const EventPeoplePage({
    super.key,
    required this.channel,
    required this.userChannelSvc,
    required this.buildId,
    required this.tokens,
    required this.currentUserId,
    required this.guests,
    this.onCopyLink,
    this.section,
    this.messagesTab = 0,
    this.request,
    this.closable = true,
    this.door = 'toolbar',
  });

  final BuildChannelService channel;
  final UserChannelService userChannelSvc;
  final int buildId;
  final DesignTokens tokens;
  final int currentUserId;
  final PeopleGuestsBuilder guests;
  final VoidCallback? onCopyLink;

  /// The half to open on; null decides by the event's state.
  final PeopleSection? section;
  final int messagesTab;

  /// Asks for a page standing in the column: one made before the page is
  /// up is read when it opens, and each is used once.
  final ValueNotifier<PeopleRequest?>? request;

  /// False where the panel is a standing pane nobody dismisses (a guest's
  /// column): no close button on this page.
  final bool closable;

  /// Where it was opened from, for the funnel.
  final String door;

  @override
  State<EventPeoplePage> createState() => _EventPeoplePageState();
}

class _EventPeoplePageState extends State<EventPeoplePage> {
  bool get _host => widget.channel.isHost;

  /// The event's palette – the panel's own, so a page standing in the
  /// column follows the event's colours as they change.
  DesignTokens get _t => EventPanelScope.maybeOf(context)?.tokens ?? widget.tokens;

  /// The open half; null for the moment a host's first open is still reading
  /// whether anybody is in yet.
  PeopleSection? _open;
  late int _tab = widget.messagesTab;
  Map<String, dynamic>? _directory;

  // Each half, and each conversation, is mounted the first time it shows and
  // stays: switching must not drop a half-typed message or re-read the list.
  final Set<PeopleSection> _seen = {};
  final Set<int> _seenTabs = {0};

  @override
  void initState() {
    super.initState();
    // The "wrote to you" count on the Guests row is refreshed by reading the
    // lines.
    if (_host) widget.channel.hostThreads();
    final pending = widget.request?.value;
    final asked = widget.section;
    if (pending != null) {
      widget.request!.value = null;
      _apply(pending.section, tab: pending.tab, how: 'asked');
    } else if (asked != null) {
      _apply(asked, tab: widget.messagesTab, how: 'asked');
    } else if (!_host) {
      _apply(PeopleSection.messages, how: 'default');
    }
    widget.request?.addListener(_onRequest);
    // A host's Guests row counts the list and the first open lands by it; a
    // guest's list is read when its page opens.
    if (_host) _load();
  }

  @override
  void didUpdateWidget(EventPeoplePage old) {
    super.didUpdateWidget(old);
    if (old.request != widget.request) {
      old.request?.removeListener(_onRequest);
      widget.request?.addListener(_onRequest);
    }
  }

  @override
  void dispose() {
    widget.request?.removeListener(_onRequest);
    super.dispose();
  }

  /// The guest list, once – the Guests row's counts and, for a host's first
  /// open, which half to land on. The list itself starts from this read.
  Future<void> _load() async {
    final deciding = _open == null;
    final chatUnknown = deciding && widget.channel.chatMessages.isEmpty;
    final reads = await Future.wait<Object?>([
      widget.channel.membersDirectory(),
      // One message is enough to know the chat has something in it.
      if (chatUnknown) widget.channel.loadMessages(limit: 1),
    ]);
    if (!mounted) return;
    final d = reads.first as Map<String, dynamic>;
    setState(() {
      _directory = d;
      if (_open == null) {
        // NOBODY IN YET, NOTHING SAID: the host's next step is getting
        // people in, not a chat with nobody in it (owner, Sep 28 2026).
        final quiet = widget.channel.chatMessages.isEmpty && _guestsOf(d).isEmpty;
        _apply(quiet ? PeopleSection.guests : PeopleSection.messages, how: 'default');
      }
    });
  }

  void _onRequest() {
    final r = widget.request?.value;
    if (r == null || !mounted) return;
    widget.request!.value = null;
    setState(() => _apply(r.section, tab: r.tab, how: 'asked'));
  }

  /// The half on top: a host's Guests, a guest's Alerts.
  PeopleSection get _topHalf => _host ? PeopleSection.guests : PeopleSection.alerts;

  /// A GUEST'S GUESTS is a page of the panel, not a half (owner, Sep 28
  /// 2026): who's coming, the link and inviting, with back to the halves.
  void _openGuestsPage({String how = 'tap'}) {
    FunnelClient.instance.track('people_section_opened', buildId: widget.buildId, props: {
      'section': 'guests',
      'how': how,
      'door': widget.door,
      'who': 'guest',
    });
    pushEventPanelPage<void>(
      context,
      (c) => EventPanelPage(
        title: 'Guests',
        child: widget.guests(c, _directory, (d) {
          if (mounted) setState(() => _directory = d);
        }),
      ),
      name: 'guests',
    );
  }

  void _tapBar(PeopleSection s) => setState(() => _apply(s, how: 'tap'));

  /// Open [s] (and, for Messages, conversation [tab]). No setState of its
  /// own: initState calls it too.
  void _apply(PeopleSection s, {int? tab, required String how}) {
    if (!_host && s == PeopleSection.guests) {
      // A guest's Guests is a page: over Messages, once the panel is up.
      _open ??= PeopleSection.messages;
      _seen.add(PeopleSection.messages);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openGuestsPage(how: how);
      });
      return;
    }
    final was = _open;
    _open = s;
    _seen.add(s);
    if (tab != null && s == PeopleSection.messages) {
      _tab = tab;
      _seenTabs.add(tab);
    }
    if (s == PeopleSection.messages && _roomTab == 0) {
      widget.userChannelSvc.markBuildChatRead(widget.buildId);
    }
    if (was != s) {
      FunnelClient.instance.track('people_section_opened', buildId: widget.buildId, props: {
        'section': s.name,
        'how': how,
        'door': widget.door,
        'who': _host ? 'host' : 'guest',
      });
    }
  }

  void _selectTab(int i) {
    if (i == 0) widget.userChannelSvc.markBuildChatRead(widget.buildId);
    setState(() {
      _tab = i;
      _seenTabs.add(i);
    });
  }

  /// The co-hosts room is a host's, and only once there is a co-host: with
  /// nobody to talk to there is no switch, and adding one is in Guests.
  bool get _roomsSwitch => _host && widget.channel.hostChatOpen;
  int get _roomTab => _roomsSwitch && _tab == kCohostsTab ? kCohostsTab : 0;

  static bool _isHostRow(Map m) => m['is_owner'] == true || m['is_cohost'] == true;

  static List<Map> _guestsOf(Map<String, dynamic>? d) =>
      ((d?['members'] as List?) ?? const []).whereType<Map>().where((m) => !_isHostRow(m)).toList();

  /// The Guests row's line: who is in, in numbers, and who is waiting on an
  /// answer – matter-of-fact states only.
  String _guestsLine() {
    final d = _directory;
    if (d == null) return '';
    final guests = _guestsOf(d);
    // Heads, +1s included – the number the RSVP card and home say.
    final going = guests
        .where((m) => m['rsvp'] == 'going')
        .fold<int>(0, (n, m) => n + 1 + (m['plus_ones'] is int ? m['plus_ones'] as int : 0));
    if (!_host) {
      if (d['roster_locked'] == true) return "Who's hosting";
      if (guests.isEmpty) return 'Just the hosts so far';
      return going > 0 ? '$going going' : '${guests.length} on the list';
    }
    final waiting = widget.channel.guestLinesWaiting;
    if (guests.isEmpty) {
      final hosts = ((d['members'] as List?) ?? const []).whereType<Map>().where(_isHostRow).length;
      return hosts > 1 ? 'Just the hosts so far' : 'Just you so far';
    }
    return [
      '${guests.length} ${guests.length == 1 ? 'guest' : 'guests'}',
      if (going > 0) '$going going',
      if (waiting > 0) '$waiting wrote to you',
    ].join(' · ');
  }

  /// The Alerts row's line: the newest thing this event sent this guest.
  String _alertsLine() {
    final mine = widget.userChannelSvc.alertDeliveries.where((n) => n.buildId == widget.buildId).toList()
      ..sort((a, b) => b.insertedAt.compareTo(a.insertedAt));
    return mine.isEmpty ? 'Nothing yet' : mine.first.message.replaceAll('\n', ' ');
  }

  /// The Messages row's line: the last thing said, and who said it.
  String _messagesLine() {
    final msgs = widget.channel.chatMessages;
    if (msgs.isEmpty) return 'No messages yet';
    final m = msgs.last;
    final body = '${m['body'] ?? ''}'.trim().replaceAll('\n', ' ');
    final sender = (m['sender'] as Map?) ?? const {};
    final key = m['sender_key']?.toString();
    final mine = (m['user_id'] != null && m['user_id'] == widget.currentUserId) ||
        (key != null && key == widget.channel.memberKey);
    final who = sender['mimi'] == true
        ? 'Mimi'
        : mine
            ? 'You'
            : identityName(
                signatureName: sender['signature_name']?.toString(),
                username: sender['username']?.toString(),
                fallback: 'Someone',
              );
    return body.isEmpty ? who : '$who: $body';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.channel, widget.userChannelSvc]),
      builder: (context, _) => _page(context),
    );
  }

  Widget _page(BuildContext context) {
    final t = _t;
    final open = _open;
    final unread = widget.userChannelSvc.unreadMessagesForBuild(widget.buildId) +
        (widget.channel.hostChatOpen ? widget.channel.hostChatUnread : 0);

    // THE ROW (owner, Sep 28 2026): only the CLOSED half has one – pinned to
    // its own edge, Guests to the top and Messages to the foot, the panel's
    // whole width, on the event's soft accent – and the open half fills the
    // rest. Copy link works from the Guests row without opening anything –
    // most of the time the link is all a host is after. Where the row would
    // crowd (a narrow device, a large text size) the button drops its words
    // and keeps its icon.
    void copyLink() {
      FunnelClient.instance.track('people_link_copied', buildId: widget.buildId, props: {
        'from': 'row',
        'who': _host ? 'host' : 'guest',
      });
      widget.onCopyLink!();
    }

    final media = MediaQuery.of(context);
    final tight = media.size.width < 400 || media.textScaler.scale(1) > 1.3;
    final guestsBar = _bar(
      key: const ValueKey('people-bar-guests'),
      section: PeopleSection.guests,
      top: true,
      icon: Icons.people_outline,
      title: 'Guests',
      line: _guestsLine(),
      trailing: widget.onCopyLink == null
          ? null
          : tight
              ? EventPanelCircleButton(
                  key: const ValueKey('people-copy-link'),
                  tokens: t,
                  tooltip: 'Copy link',
                  icon: Icons.link,
                  onPressed: copyLink,
                )
              : FilledButton(
                  key: const ValueKey('people-copy-link'),
                  onPressed: copyLink,
                  style: eventPanelPillStyle(t, compact: true, house: context.house).copyWith(
                    backgroundColor: WidgetStatePropertyAll(t.surface),
                  ),
                  child: const Text('Copy link'),
                ),
    );
    final alertsBar = _bar(
      key: const ValueKey('people-bar-alerts'),
      section: PeopleSection.alerts,
      top: true,
      icon: Icons.bolt_outlined,
      title: 'Alerts',
      line: _alertsLine(),
      count: widget.userChannelSvc.unreadForBuild(widget.buildId),
    );
    final messagesBar = _bar(
      key: const ValueKey('people-bar-messages'),
      section: PeopleSection.messages,
      top: false,
      icon: Icons.forum_outlined,
      title: 'Messages',
      line: _messagesLine(),
      count: unread,
    );

    final body = open == null
        ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
        : IndexedStack(
            index: open.index,
            sizing: StackFit.expand,
            children: [
              _seen.contains(PeopleSection.guests) ? _guestsBody(context) : const SizedBox.shrink(),
              _seen.contains(PeopleSection.messages) ? _messagesBody(t) : const SizedBox.shrink(),
              _seen.contains(PeopleSection.alerts)
                  ? JustYouPanel(
                      userChannelSvc: widget.userChannelSvc,
                      channel: widget.channel,
                      buildId: widget.buildId,
                      tokens: t,
                    )
                  : const SizedBox.shrink(),
            ],
          );

    return EventPanelPage(
      title: _host ? 'People' : 'Alerts and chat',
      scroll: false,
      closable: widget.closable,
      actions: [
        if (!_host)
          EventPanelCircleButton(
            key: const ValueKey('people-guests-page'),
            tokens: t,
            tooltip: 'Guests',
            icon: Icons.people_outline,
            onPressed: _openGuestsPage,
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (open == PeopleSection.messages) _host ? guestsBar : alertsBar,
          // Keyed, so the open half keeps its state as the rows come and go
          // round it.
          Expanded(key: const ValueKey('people-body'), child: body),
          if (open == _topHalf) messagesBar,
        ],
      ),
    );
  }

  /// The closed half's row: the house row's dot, title and line – held to
  /// one line each, so the open half keeps its room at a large text size –
  /// full width against its edge ([top] or the foot), on the event's soft
  /// accent, so it reads as the way to the other half and not as part of
  /// this one.
  Widget _bar({
    required Key key,
    required PeopleSection section,
    required bool top,
    required IconData icon,
    required String title,
    required String line,
    Widget? trailing,
    int count = 0,
  }) {
    final t = _t;
    // One control on the right (DESIGN-SYSTEM pattern 6): the row's own
    // button, or the chevron that says which way it opens, beside what is
    // new behind it.
    final right = trailing ??
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (count > 0)
              Badge(
                label: Text(count > 99 ? '99+' : '$count'),
                backgroundColor: t.accent,
                textColor: t.onAccent,
              ),
            const SizedBox(width: 6),
            Icon(top ? Icons.expand_more : Icons.expand_less, size: 20, color: eventPanelInk(t, house: context.house)),
          ],
        );
    final edge = BorderSide(color: t.hairline);
    return Semantics(
      key: key,
      button: true,
      expanded: false,
      child: Material(
        color: t.accentSoft,
        shape: Border(top: top ? BorderSide.none : edge, bottom: top ? edge : BorderSide.none),
        child: InkWell(
          onTap: () => _tapBar(section),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 20),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: t.surface, shape: BoxShape.circle),
                  child: Icon(icon, size: 18, color: eventPanelInk(t, house: context.house)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house)),
                      if (line.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: roleStyle(TextRole.rowLine, tokens: t, house: context.house)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                right,
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _guestsBody(BuildContext context) => SingleChildScrollView(
        key: const PageStorageKey('people-guests'),
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        child: widget.guests(context, _directory, (d) {
          if (mounted) setState(() => _directory = d);
        }),
      );

  Widget _messagesBody(DesignTokens t) {
    final tab = _roomTab;
    final rooms = IndexedStack(
      index: tab,
      children: [
        CommunityChatPanel(
          channel: widget.channel,
          tokens: t,
          currentUserId: widget.currentUserId,
          currentMemberKey: widget.channel.memberKey,
          chromeless: true,
          onClose: () {},
        ),
        (_roomsSwitch && _seenTabs.contains(kCohostsTab))
            ? HostChatPanel(
                channel: widget.channel,
                tokens: t,
                active: tab == kCohostsTab && _open == PeopleSection.messages,
              )
            : const SizedBox.shrink(),
      ],
    );
    if (!_roomsSwitch) return rooms;
    // EVERYONE · CO-HOSTS, second to the halves: a switch inside Messages,
    // over the conversation it picks.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: MessagesTabs(
            index: tab,
            onSelect: _selectTab,
            tokens: t,
            showCohosts: true,
            cohostsBadge: tab == kCohostsTab ? 0 : widget.channel.hostChatUnread,
            everyoneBadge: tab == 0 ? 0 : widget.userChannelSvc.unreadMessagesForBuild(widget.buildId),
          ),
        ),
        Expanded(child: rooms),
      ],
    );
  }
}

/// ALERTS – what this event sent this person, what is still coming, and the
/// mute – behind the bolt (owner, Sep 25 2026). It was Messages' "Just you"
/// tab; nothing in it is a conversation, so it has no reply box and no place
/// among the conversations.
Future<void> showEventAlerts({
  required BuildContext context,
  required BuildChannelService channel,
  required UserChannelService userChannelSvc,
  required int buildId,
  required DesignTokens tokens,
}) {
  return showEventPanel<void>(
    context: context,
    tokens: tokens,
    barrierLabel: 'Alerts',
    builder: (_) => EventPanelPage(
      title: 'Alerts',
      scroll: false,
      child: JustYouPanel(
        userChannelSvc: userChannelSvc,
        channel: channel,
        buildId: buildId,
        tokens: tokens,
      ),
    ),
  );
}
