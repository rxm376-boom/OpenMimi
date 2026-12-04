// lib/ui/home_needs.dart
//
// THE RUNDOWN (owner, Sep 28 2026) – the wide home's right column, shaped
// like an event's desk across every event: a switch between NEEDS YOU,
// COMING UP and ALERTS, one list at a time with the column's whole height,
// and Open in the corner for the whole Rundown full screen (the three side
// by side, as the desk's full view). It never folds away.
//
//   • Needs you is ONE ROW PER THING, across the host's events, soonest event
//     first: the event's picture, the thing itself, the event and its day. A
//     tap opens that exact thing over the event; the ✕ is the desk's own
//     "Not now" (same record, same consequence, same Undo).
//   • Coming up is what goes out next across the host's events – Mimi's held
//     sends and the automatic ones (the countdown, the chase) alike, from the
//     desk's own Coming up. A tap opens that event's Coming up, where Stop,
//     Edit and Send now are.
//   • Alerts is everything that reached you, as a host and as a guest – the
//     feed that was behind the bell, which the wide home no longer has.
//
// Until the host picks a list the column shows Needs you when something
// waits, Coming up when nothing does.
//
// What the home never shows here: an event's GAP (missing setup, nobody
// invited) – that is drawn on the event's own card (event_rail.dart) – and a
// page-part suggestion, which is about a page the home cannot show. Both are
// the server's split (`Autogenesis.OpenDecisions`).
//
// Below the split there is no column: that home is mostly a guest's, so it
// keeps the bell (Alerts, the guest-facing list) and no desk lists – its
// cards carry a dot instead, and each event's desk has its own Coming up.

import 'package:flutter/material.dart';

import '../models/build.dart';
import '../services/funnel_client.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import '../transport/socket_client.dart';
import '../widgets/event_artwork.dart';
import '../widgets/mimi_decision.dart' show deskPutDownLabel, deskPutDownLine, listClock, listDayLabel;
import '../widgets/mimi_star.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/centered_content.dart';
import 'timeline_screen.dart' show TimelineScreen, alertsActions, openHostEvent;
import '../widgets/house_palette.dart';

/// One Needs you row: a desk row of one event.
class HomeNeed {
  const HomeNeed({required this.buildId, required this.eventTitle, required this.day, required this.row});

  final int buildId;
  final String eventTitle;

  /// The event's next day – what orders the rows. Null for an undated event,
  /// which goes last.
  final DateTime? day;

  /// `{id, title, family, severity}` – the desk's own row, as the desk saved it.
  final Map<String, dynamic> row;

  String get id => '${row['id']}';

  /// Only a watcher's row has a family, and only those wear the desk's ✕.
  bool get canPutDown => row['family'] != null;
}

/// One Coming up line.
class HomeComing {
  const HomeComing({required this.buildId, required this.eventTitle, required this.at, required this.line});

  final int buildId;
  final String eventTitle;
  final DateTime at;
  final Map<String, dynamic> line;
}

/// Every Needs you row across [open], soonest event first; within one
/// event, the desk's own order. Public for tests.
List<HomeNeed> homeNeeds(List<Map<String, dynamic>> open, List<Build> builds) {
  final byId = {for (final b in builds) b.id: b};
  final rows = <(HomeNeed, int)>[];
  for (final d in open) {
    final id = (d['build_id'] as num?)?.toInt();
    if (id == null) continue;
    final items = d['items'];
    if (items is! List) continue;
    for (final item in items.whereType<Map>()) {
      rows.add((
        HomeNeed(
          buildId: id,
          eventTitle: '${d['title'] ?? byId[id]?.title ?? 'Your event'}',
          day: byId[id]?.nextDate,
          row: Map<String, dynamic>.from(item),
        ),
        rows.length,
      ));
    }
  }
  // List.sort is not stable: the running index keeps the desk's order.
  rows.sort((a, b) {
    final da = a.$1.day, db = b.$1.day;
    if (da != db) {
      if (da == null) return 1;
      if (db == null) return -1;
      final c = da.compareTo(db);
      if (c != 0) return c;
    }
    return a.$2.compareTo(b.$2);
  });
  return [for (final r in rows) r.$1];
}

/// Every Coming up line across [open], soonest first. Public for tests.
List<HomeComing> homeComing(List<Map<String, dynamic>> open, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final lines = <HomeComing>[];
  for (final d in open) {
    final id = (d['build_id'] as num?)?.toInt();
    final coming = d['coming'];
    if (id == null || coming is! List) continue;
    for (final l in coming.whereType<Map>()) {
      final when = DateTime.tryParse('${l['at'] ?? ''}');
      if (when == null || !when.isAfter(at)) continue;
      lines.add(HomeComing(
        buildId: id,
        eventTitle: '${d['title'] ?? 'Your event'}',
        at: when.toLocal(),
        line: Map<String, dynamic>.from(l),
      ));
    }
  }
  lines.sort((a, b) => a.at.compareTo(b.at));
  return lines;
}

/// "Today", "Tomorrow", or "Tue 29 Sep". Public for tests.
String homeDayLabel(DateTime day, {DateTime? now}) => listDayLabel(day, now: now);

/// The Rundown's three lists (owner, Sep 28 2026) – the event desk's shape
/// across every event: what needs you, what goes out next, and what reached
/// you, as a host and as a guest.
enum RundownTab { needs, coming, alerts }

/// THE RUNDOWN, standing in the wide home's right column: its title with
/// Open in the corner (the whole Rundown, full screen – the event desk's
/// ⤢), the switch between the three lists, and the list. It never folds
/// away: the home's column is always the Rundown.
class HomeRundownColumn extends StatefulWidget {
  const HomeRundownColumn({super.key, required this.userChannelSvc, required this.socketClient});

  final UserChannelService userChannelSvc;
  final SocketClient socketClient;

  @override
  State<HomeRundownColumn> createState() => _HomeRundownColumnState();
}

class _HomeRundownColumnState extends State<HomeRundownColumn> {
  /// The list the host picked; until they pick, Needs you when something
  /// waits, Coming up when nothing does (owner, Sep 28 2026).
  RundownTab? _tab;

  UserChannelService get _svc => widget.userChannelSvc;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _svc,
      builder: (context, _) {
        final needs = homeNeeds(_svc.openDecisions, _svc.builds);
        final coming = homeComing(_svc.openDecisions);
        final tab = _tab ?? (needs.isNotEmpty ? RundownTab.needs : RundownTab.coming);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 14, 6),
              child: MimiColumnTitle(
                'Rundown',
                // MIMI BESIDE IT, calm (owner, Sep 28 2026): the Rundown is
                // her read across every event. It sat beside "Needs you"
                // before the column became the Rundown.
                after: const MimiStar(pose: MimiPose.calm, size: 30),
                actions: [
                  // ALERTS' OWN TWO BUTTONS ride the title row while Alerts
                  // is showing, left of Open (owner, Sep 28 2026) – a row
                  // of their own over the feed sat out of place.
                  if (tab == RundownTab.alerts) ...[
                    ...alertsActions(context, _svc),
                    const SizedBox(width: 10),
                  ],
                  MimiCircleButton(
                    key: const ValueKey('rundown-open'),
                    icon: Icons.open_in_full_rounded,
                    tooltip: 'Open the whole Rundown',
                    onPressed: () => openRundown(context, _svc, widget.socketClient, tab: tab, door: 'column'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
              child: RundownSwitch(
                value: tab,
                needs: needs.length,
                coming: coming.length,
                alerts: _svc.bellCount,
                onChanged: (t) {
                  FunnelClient.instance.track('rundown_tab_opened', props: {'tab': t.name, 'frame': 'column'});
                  setState(() => _tab = t);
                },
              ),
            ),
            Expanded(child: rundownList(tab, _svc, widget.socketClient)),
          ],
        );
      },
    );
  }
}

/// The switch between the Rundown's lists, each with its count – the desk's
/// own switch (MimiSwitch), in the house colours.
class RundownSwitch extends StatelessWidget {
  const RundownSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.needs,
    required this.coming,
    required this.alerts,
  });

  final RundownTab value;
  final ValueChanged<RundownTab> onChanged;
  final int needs;
  final int coming;
  final int alerts;

  @override
  Widget build(BuildContext context) {
    return MimiSwitch<RundownTab>(
      value: value,
      expand: true,
      onChanged: onChanged,
      segments: [
        MimiSegment(RundownTab.needs, 'Needs you', count: needs, key: const ValueKey('rundown-tab-needs')),
        MimiSegment(RundownTab.coming, 'Coming up', count: coming, key: const ValueKey('rundown-tab-coming')),
        MimiSegment(RundownTab.alerts, 'Alerts', count: alerts, key: const ValueKey('rundown-tab-alerts')),
      ],
    );
  }
}

/// One of the Rundown's lists, the same in the column and the full screen.
/// Alerts' own buttons (mark all read, notification settings) are never over
/// the feed: they ride the title row of whatever shows it.
Widget rundownList(RundownTab tab, UserChannelService svc, SocketClient socket) => switch (tab) {
      RundownTab.needs => RundownNeedsList(userChannelSvc: svc, socketClient: socket),
      RundownTab.coming => RundownComingList(userChannelSvc: svc, socketClient: socket),
      RundownTab.alerts => RundownAlertsList(userChannelSvc: svc, socketClient: socket),
    };

/// The event's own picture – the drawing its card on the rail wears.
Widget _cover(UserChannelService svc, int buildId) {
  Build? b;
  for (final x in svc.builds) {
    if (x.id == buildId) b = x;
  }
  if (b == null) return const MimiStar(pose: MimiPose.headsUp, size: 40);
  return SizedBox(
    width: 40,
    height: 40,
    child: EventArtwork(
      event: b,
      art: svc.archiveArtFor(buildId),
      labelled: false,
      glyphSize: 20,
      borderRadius: BorderRadius.circular(10),
    ),
  );
}

/// A list's empty state: the desk's own empty row – the icon, what would be
/// here in the muted ink, and the line that teaches it (draft A, Sep 28 2026;
/// it was a bare line of text).
Widget _empty(IconData icon, String title, String line) =>
    MimiCard.rows(rows: [MimiRow(icon: icon, title: title, subtitle: line, quiet: true)]);

/// NEEDS YOU – one row per thing across the host's events, soonest event
/// first. A tap opens that exact thing over its event; the ✕ is the desk's
/// own "Not now" (same record, same consequence, same Undo). The whole list:
/// the Rundown gives it the column's height, so nothing waits behind "Show
/// all".
class RundownNeedsList extends StatefulWidget {
  const RundownNeedsList({super.key, required this.userChannelSvc, required this.socketClient});

  final UserChannelService userChannelSvc;
  final SocketClient socketClient;

  @override
  State<RundownNeedsList> createState() => _RundownNeedsListState();
}

class _RundownNeedsListState extends State<RundownNeedsList> {
  /// Rows put down and on their way to the server: gone at once, back if the
  /// put-down fails.
  final Set<String> _puttingDown = {};

  UserChannelService get _svc => widget.userChannelSvc;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _svc,
      builder: (context, _) {
        final needs = homeNeeds(_svc.openDecisions, _svc.builds)
            .where((n) => !_puttingDown.contains('${n.buildId}:${n.id}'))
            .toList();
        return RefreshIndicator(
          onRefresh: _svc.refreshNotifications,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
            children: [
              if (needs.isEmpty && !_svc.openDecisionsRead)
                const SizedBox.shrink()
              else if (needs.isEmpty)
                _empty(Icons.check, 'Nothing needs you right now', 'Anything Mimi needs you to decide on one of your events shows here.')
              else
                MimiCard.rows(rows: [for (final n in needs) _row(n, needs.length)]),
            ],
          ),
        );
      },
    );
  }

  Widget _row(HomeNeed n, int shown) {
    return MimiRow(
      lead: _cover(_svc, n.buildId),
      title: '${n.row['title'] ?? ''}',
      subtitle: [n.eventTitle, if (n.day != null) homeDayLabel(n.day!)].join(' · '),
      // Every row opens its thing, so every row wears the chevron – a row
      // with the ✕ too (draft A, Sep 28 2026: those had the ✕ alone).
      trailing: n.canPutDown
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                MimiCircleButton(icon: Icons.close, tooltip: deskPutDownLabel(n.row), onCard: true, onPressed: () => _putDown(n)),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right, size: 18, color: context.house.faint),
              ],
            )
          : null,
      onTap: () {
        FunnelClient.instance.track('home_need_opened', buildId: n.buildId, props: {
          'family': n.row['family'],
          'shown': shown,
        });
        openHostEvent(context, _svc, widget.socketClient, n.buildId, openDecision: {'concern': n.id});
      },
    );
  }

  /// The desk's "Not now", from the home: gone at once, the desk's own words
  /// for what it did, and its Undo.
  Future<void> _putDown(HomeNeed n) async {
    final key = '${n.buildId}:${n.id}';
    setState(() => _puttingDown.add(key));
    final messenger = ScaffoldMessenger.of(context);
    final err = await _svc.homePutDown(n.buildId, n.row);
    if (!mounted) return;
    setState(() => _puttingDown.remove(key));
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      return;
    }
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text(deskPutDownLine(n.row)),
        action: SnackBarAction(label: 'Undo', onPressed: () => _svc.homePickUp(n.buildId, n.id)),
      ),
    );
  }
}

/// COMING UP – what goes out next across the host's events, soonest first:
/// Mimi's held sends and the automatic ones alike, from each desk's own
/// Coming up. A tap opens that event's Coming up, where Stop, Edit and Send
/// now are.
class RundownComingList extends StatelessWidget {
  const RundownComingList({super.key, required this.userChannelSvc, required this.socketClient});

  final UserChannelService userChannelSvc;
  final SocketClient socketClient;

  @override
  Widget build(BuildContext context) {
    final svc = userChannelSvc;
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final coming = homeComing(svc.openDecisions);
        return RefreshIndicator(
          onRefresh: svc.refreshNotifications,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
            children: [
              if (coming.isEmpty)
                _empty(
                  Icons.event_available,
                  'Nothing going out yet',
                  'Scheduled messages and reminders for your events appear here.',
                )
              else
                // ONE CARD, THE DAYS AS ITS LABELS – the desk's Coming up
                // (draft A, Sep 28 2026): the time first on the muted line,
                // then the event.
                MimiCard.rows(rows: [
                  for (final (i, c) in coming.indexed) ...[
                    if (i == 0 || !_sameDay(coming[i - 1].at, c.at)) MimiGroupLabel(listDayLabel(c.at)),
                    MimiRow(
                      lead: _cover(svc, c.buildId),
                      // The desk's own wording (desk_tabs `_lineTitle`): a
                      // message the host scheduled reads as theirs, quoted;
                      // anything else is its title, words only.
                      title: c.line['kind'] == 'yours'
                          ? 'Your message: “${c.line['title'] ?? ''}”'
                          : withoutLeadingEmoji('${c.line['title'] ?? ''}'),
                      subtitle: '${listClock(c.at)} · ${c.eventTitle}',
                      onTap: () {
                        FunnelClient.instance.track('home_coming_opened', buildId: c.buildId, props: {'kind': c.line['kind']});
                        openHostEvent(context, svc, socketClient, c.buildId, openDesk: 'coming');
                      },
                    ),
                  ],
                ]),
            ],
          ),
        );
      },
    );
  }
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// ALERTS – everything that reached you, as a host and as a guest: the feed
/// that was behind the bell (TimelineScreen). Its two buttons – mark all
/// read, and the notification settings ([alertsActions]) – are on the title
/// row above it.
class RundownAlertsList extends StatelessWidget {
  const RundownAlertsList({super.key, required this.userChannelSvc, required this.socketClient});

  final UserChannelService userChannelSvc;
  final SocketClient socketClient;

  @override
  Widget build(BuildContext context) =>
      TimelineScreen(userChannelSvc: userChannelSvc, socketClient: socketClient, embedded: true);
}

/// THE WHOLE RUNDOWN, full screen – the event desk's full view for every
/// event: Needs you, Coming up and Alerts side by side where there is room,
/// the switch between them where there is not. Open in the column's corner
/// opens it, on the list the column was showing; a notification about
/// something that reached you opens it on Alerts.
Future<void> openRundown(
  BuildContext context,
  UserChannelService svc,
  SocketClient socket, {
  RundownTab tab = RundownTab.needs,
  String door = 'column',
}) {
  FunnelClient.instance.track('rundown_opened', props: {'door': door, 'tab': tab.name});
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      // A platform screen: the account's house look (HOUSE-PALETTE-PLAN).
      builder: (_) => HouseScope(
        child: Builder(
          builder: (c) => Scaffold(
            backgroundColor: c.house.ground,
            body: _RundownScreen(userChannelSvc: svc, socketClient: socket, tab: tab),
          ),
        ),
      ),
    ),
  );
}

/// Wide enough for the three lists side by side (the desk's full view opens
/// only on a wide window; the home's may open narrower from a notification).
const double kRundownColumnsWide = 1000;

class _RundownScreen extends StatefulWidget {
  const _RundownScreen({required this.userChannelSvc, required this.socketClient, required this.tab});

  final UserChannelService userChannelSvc;
  final SocketClient socketClient;
  final RundownTab tab;

  @override
  State<_RundownScreen> createState() => _RundownScreenState();
}

class _RundownScreenState extends State<_RundownScreen> {
  late RundownTab _tab = widget.tab;

  UserChannelService get _svc => widget.userChannelSvc;

  @override
  Widget build(BuildContext context) {
    final columns = MediaQuery.sizeOf(context).width >= kRundownColumnsWide;
    return DecoratedBox(
      decoration: mimiWash(context),
      child: SafeArea(
        child: CenteredContent(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: kChromeHorizontalPadding),
            child: ListenableBuilder(
              listenable: _svc,
              builder: (context, _) {
                final needs = homeNeeds(_svc.openDecisions, _svc.builds).length;
                final coming = homeComing(_svc.openDecisions).length;
                // THREE LEVELS (DESIGN-SYSTEM pattern 1): the screen's title,
                // then each column's, as on the desk's full view.
                Widget column(String title, int count, RundownTab tab, {List<Widget> actions = const []}) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 14, 8),
                          child: MimiColumnTitle(count > 0 ? '$title · $count' : title, actions: actions),
                        ),
                        Expanded(child: rundownList(tab, _svc, widget.socketClient)),
                      ],
                    );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 64,
                      child: Row(
                        children: [
                          MimiCircleButton(
                            icon: Icons.arrow_back,
                            tooltip: 'Back',
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(width: 14),
                          // Mimi beside the title, calm, as on the column.
                          const Expanded(
                            child: Row(
                              children: [
                                Flexible(child: MimiTitle('Rundown')),
                                SizedBox(width: 10),
                                MimiStar(pose: MimiPose.calm, size: 30),
                              ],
                            ),
                          ),
                          // One list at a time: Alerts' buttons on the top
                          // row while it shows, as on the column's.
                          if (!columns && _tab == RundownTab.alerts) ...alertsActions(context, _svc),
                        ],
                      ),
                    ),
                    if (columns)
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: column('Needs you', needs, RundownTab.needs)),
                            const SizedBox(width: 22),
                            Expanded(child: column('Coming up', coming, RundownTab.coming)),
                            const SizedBox(width: 22),
                            Expanded(
                              child: column('Alerts', _svc.bellCount, RundownTab.alerts, actions: alertsActions(context, _svc)),
                            ),
                          ],
                        ),
                      )
                    else ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                        child: RundownSwitch(
                          value: _tab,
                          needs: needs,
                          coming: coming,
                          alerts: _svc.bellCount,
                          onChanged: (t) {
                            FunnelClient.instance.track('rundown_tab_opened', props: {'tab': t.name, 'frame': 'full'});
                            setState(() => _tab = t);
                          },
                        ),
                      ),
                      Expanded(child: rundownList(_tab, _svc, widget.socketClient)),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
