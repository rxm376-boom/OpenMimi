// lib/widgets/play_it_through.dart
//
// PLAY-IT-THROUGH-PLAN — "HOW YOUR EVENT RUNS".
//
// Two notes from the owner, one surface. Hosts did not know what the phase
// tabs were, and a still picture could not show what phases DO or what goes
// out in between. So: every phase of the host's own page side by side, one
// line under them of everything that reaches anybody without a tap, and a Play
// that runs the event from the day it was made to the day it lands in
// Memories, each message dropping onto the page as the notification a guest
// would get. At rest it is the CHECK ("is the total what I want?"); playing,
// it is the LESSON. Design: phases-preview-drafts.html (the storyboard draft
// the owner picked, with the replay draft's notifications).
//
// WHAT IT NEVER DOES:
//   * invent a page – each panel is the phase tabs' own drawing (the real
//     renderer, the page's own screen), at the
//     phase's own moment (renderer_clock.dart), with no controls;
//   * invent words – every notification's title and body arrive from the
//     server's `Notifications.push_face/3`, the function the sender calls;
//   * act by itself – the controls on the detail card are Coming up's own
//     (`mimi_intent`), and nothing plays unless the host presses Play.
//
// The made-up guests the only-if messages need are labelled on screen, always.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

import '../renderer/ast_renderer.dart';
import '../renderer/design_tokens.dart';
import '../renderer/renderer_clock.dart';
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import 'centered_content.dart';
import 'device_notification.dart';
import 'event_panel.dart';
import 'guest_preview_screen.dart';
import 'motif_background.dart' show PageGround;
import 'page_artwork.dart';
import 'phase_tabs.dart' show phaseTabLabel;
import 'send_time_picker.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

// ── the doors ──────────────────────────────────────────────────────────────

/// Open "How your event runs". [state] is the page's merged state as the
/// event screen holds it (the panels draw from a private copy of it). [door]
/// is where it was opened from, for the funnel; [startPhase] starts it on a
/// phase (opened from a phase tab); [onOpenDesk] is where "Open Mimi's jobs"
/// goes.
Future<void> showPlayItThrough(
  BuildContext context, {
  required BuildChannelService svc,
  required DesignTokens tokens,
  required Map<String, dynamic> state,
  String door = 'edit_bar',
  String? startPhase,
  VoidCallback? onOpenDesk,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => PlayItThroughView(
        svc: svc,
        tokens: tokens,
        state: state,
        door: door,
        startPhase: startPhase,
        onOpenDesk: onOpenDesk,
      ),
    ),
  );
}

String _introKey(Object? userId) => 'phases_intro_done:${userId ?? 'anon'}';

/// Is the first-time card still owed to this host? Once per host on this
/// device – the card is an introduction, not a nag, and the edit bar keeps
/// the door open for good.
Future<bool> phasesIntroDue(Object? userId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return !(prefs.getBool(_introKey(userId)) ?? false);
  } catch (_) {
    return false;
  }
}

Future<void> markPhasesIntroDone(Object? userId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_introKey(userId), true);
  } catch (_) {}
}

/// THE FIRST-TIME CARD, above the phase tabs the first time a host is in edit
/// mode: this is when "what are these tabs?" comes up.
class PhasesIntroCard extends StatelessWidget {
  const PhasesIntroCard({super.key, required this.tokens, required this.onPlay, required this.onDismiss});

  final DesignTokens tokens;
  final VoidCallback onPlay;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
      child: Material(
        color: eventPanelCardColor(t, house: context.house),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: eventPanelHairline(t, house: context.house))),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onPlay,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final c in [t.accent, t.accentStrong, t.textMuted])
                      Container(
                        width: 14,
                        height: 26,
                        margin: const EdgeInsets.only(right: 3),
                        decoration: BoxDecoration(color: c.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(4)),
                      ),
                  ]),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your event changes as the day gets closer',
                          style: t.bodyStyle('md', weight: 'bold', color: t.textStrong)),
                      Text('Watch how it runs – about 20 seconds.', style: t.bodyStyle('sm', color: t.textMuted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
                  onPressed: onPlay,
                  child: const Icon(Icons.play_arrow_rounded, size: 20, semanticLabel: 'Preview'),
                ),
                IconButton(
                  tooltip: 'Not now',
                  onPressed: onDismiss,
                  icon: Icon(Icons.close_rounded, size: 18, color: t.textMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── the time scale ─────────────────────────────────────────────────────────

/// Where a moment sits on the line, 0..1. NOT linear: the last week before the
/// event is where almost everything happens, so it gets most of the width.
class RunScale {
  RunScale(this._knots);

  /// Segments: made → a week out → the day before → the end of the last day
  /// → the end of the run, weighted 30 / 25 / 25 / 20. A segment that has
  /// no length (an event made two days out has no "week out") gives its
  /// weight to the others.
  factory RunScale.forRun(DateTime from, DateTime to, DateTime eventStart, DateTime eventEnd) {
    final raw = [
      from,
      eventStart.subtract(const Duration(days: 7)),
      eventStart.subtract(const Duration(days: 1)),
      eventEnd,
      to,
    ];
    const weights = [0.30, 0.25, 0.25, 0.20];
    final points = <DateTime>[from];
    final w = <double>[];
    for (var i = 1; i < raw.length; i++) {
      var p = raw[i];
      if (p.isBefore(points.last)) p = points.last;
      if (p.isAfter(to)) p = to;
      if (p.isAfter(points.last)) {
        points.add(p);
        w.add(weights[i - 1]);
      }
    }
    if (points.length < 2) return RunScale([(from, 0), (from.add(const Duration(days: 1)), 1)]);
    final total = w.fold<double>(0, (a, b) => a + b);
    final knots = <(DateTime, double)>[(points.first, 0)];
    var acc = 0.0;
    for (var i = 0; i < w.length; i++) {
      acc += w[i] / total;
      knots.add((points[i + 1], i == w.length - 1 ? 1.0 : acc));
    }
    return RunScale(knots);
  }

  final List<(DateTime, double)> _knots;

  DateTime get start => _knots.first.$1;
  DateTime get end => _knots.last.$1;

  double x(DateTime t) {
    if (!t.isAfter(_knots.first.$1)) return 0;
    for (var i = 0; i < _knots.length - 1; i++) {
      final (a, xa) = _knots[i];
      final (b, xb) = _knots[i + 1];
      if (!t.isAfter(b)) {
        final span = b.difference(a).inSeconds;
        final f = span <= 0 ? 0.0 : t.difference(a).inSeconds / span;
        return xa + (xb - xa) * f;
      }
    }
    return 1;
  }

  DateTime t(double x) {
    if (x <= 0) return _knots.first.$1;
    for (var i = 0; i < _knots.length - 1; i++) {
      final (a, xa) = _knots[i];
      final (b, xb) = _knots[i + 1];
      if (x <= xb) {
        final f = xb == xa ? 0.0 : (x - xa) / (xb - xa);
        return a.add(Duration(seconds: (b.difference(a).inSeconds * f).round()));
      }
    }
    return _knots.last.$1;
  }
}

/// The six-hour block a moment falls in, counted on the DEVICE's clock. The
/// live panel only redraws when this changes. Counted from UTC midnight it
/// put the blocks at 7 PM / 1 AM / … in Chicago, so at 12:29 AM the panel was
/// drawn at 7 PM the day before and every countdown on it was a day long.
int panelBucket(DateTime at) {
  final l = at.toLocal();
  final day = DateTime.utc(l.year, l.month, l.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  return day * 4 + l.hour ~/ 6;
}

/// The moment the live panel is drawn at: the start of [marker]'s block, on
/// the device's clock – never an earlier day than the marker's own.
DateTime panelMoment(DateTime marker) {
  final l = marker.toLocal();
  return DateTime(l.year, l.month, l.day, l.hour ~/ 6 * 6);
}

// ── one phase, drawn ───────────────────────────────────────────────────────

/// The page's state as a panel draws it: a PRIVATE copy with `$context.event`
/// answering for [phase] – its name and its page, which picks that page's
/// own screen (COMPONENT-CONTRACT-PLAN §1) – and the panel's moment [at] for
/// anything that reads the clock. Never synced; nothing writes to it.
Map<String, dynamic> phasePanelState(
  Map<String, dynamic> base,
  String phase,
  DateTime at,
) {
  final out = Map<String, dynamic>.from(base);
  final ctx = Map<String, dynamic>.from((base[r'$context'] as Map?) ?? const {});
  final ev = Map<String, dynamic>.from((ctx['event'] as Map?) ?? const {});
  ev['phase'] = phase;
  // COMPONENT-CONTRACT-PLAN §1: the page this panel is – its own screen.
  ev['page'] = phase == 'after' ? 'after' : 'before';
  ctx['event'] = ev;
  out[r'$context'] = ctx;
  out[kRendererNowKey] = at.millisecondsSinceEpoch;
  return out;
}

/// The logical device a panel is laid out on before it is scaled down: a
/// page laid out 280 wide is not what a guest sees.
const Size kPanelDevice = Size(390, 600);

/// ONE PHASE OF THE HOST'S PAGE, as the phase tab draws it – the same
/// renderer, the phase's own projection and moment – with every control off.
class PhasePanel extends StatelessWidget {
  const PhasePanel({
    super.key,
    required this.event,
    required this.ast,
    required this.tokens,
    required this.state,
    required this.phase,
    required this.at,
    this.layoutOff = false,
  });

  final Map? event;
  final Map<String, dynamic>? ast;
  final DesignTokens tokens;
  final Map<String, dynamic> state;
  final String phase;
  final DateTime at;
  final bool layoutOff;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return Semantics(
      image: true,
      label: layoutOff ? 'Your page' : 'Your page ${phaseTabLabel(phase).toLowerCase()}',
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: RendererClock(
            at: at,
            child: MediaQuery(
              data: mq.copyWith(size: kPanelDevice, padding: EdgeInsets.zero, viewPadding: EdgeInsets.zero, viewInsets: EdgeInsets.zero),
              child: SizedBox.fromSize(
                size: kPanelDevice,
                child: PageArtwork(
                  event: event,
                  tokens: tokens,
                  children: [
                    Positioned.fill(
                      child: PageGround(
                        tokens: tokens,
                        ground: eventGroundMap(event),
                        child: SingleChildScrollView(
                          physics: const NeverScrollableScrollPhysics(),
                          child: AstRenderer(
                            ast: ast,
                            state: phasePanelState(state, phase, at),
                            tokens: tokens,
                            editing: false,
                            phaseTab: layoutOff ? '' : phase,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── the surface ────────────────────────────────────────────────────────────

class PlayItThroughView extends StatefulWidget {
  const PlayItThroughView({
    super.key,
    required this.svc,
    required this.tokens,
    required this.state,
    this.door = 'edit_bar',
    this.startPhase,
    this.onOpenDesk,
    this.initialRun,
  });

  final BuildChannelService svc;
  final DesignTokens tokens;
  final Map<String, dynamic> state;
  final String door;
  final String? startPhase;
  final VoidCallback? onOpenDesk;

  /// A run already in hand (tests); otherwise it is read from the server.
  final Map<String, dynamic>? initialRun;

  @override
  State<PlayItThroughView> createState() => _PlayItThroughViewState();
}

class _PlayItThroughViewState extends State<PlayItThroughView> with SingleTickerProviderStateMixin {
  static const _playLength = Duration(seconds: 20);

  Map<String, dynamic>? _run;
  bool _loading = true;

  RunScale? _scale;
  List<Map<String, dynamic>> _dots = const [];
  List<Map<String, dynamic>> _marks = const [];
  List<Map<String, dynamic>> _phases = const [];
  List<String> _tabs = const [];

  /// The marker, 0..1. Listened to by the line alone, so moving it never
  /// rebuilds the pages.
  final ValueNotifier<double> _x = ValueNotifier<double>(0);

  /// The marker, coarsened to six hours: the pages redraw on THIS, which
  /// is as often as anything on them can change.
  final ValueNotifier<int> _bucket = ValueNotifier<int>(0);

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  bool _playing = false;
  bool _startFromTop = true;
  int _sel = -1;

  Map<String, dynamic>? _banner;
  Timer? _bannerTimer;
  bool _showEmail = false;

  // The footnotes of "Everything that goes out" – the if-only jobs with no
  // date, and what is no longer sent – folded until asked for (owner, Sep 22
  // 2026: a full titled section for them claimed an importance they lack).
  bool _showIfOnly = false;
  bool _showGone = false;

  final PageController _pages = PageController(viewportFraction: 0.88);
  final ScrollController _scroll = ScrollController();
  int _pageIndex = 0;

  DesignTokens get t => widget.tokens;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _x.addListener(_onMove);
    if (widget.initialRun != null) {
      _take(widget.initialRun!);
    } else {
      _load(widget.door);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _bannerTimer?.cancel();
    _x.dispose();
    _bucket.dispose();
    _pages.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load(String door, {String? keep}) async {
    final run = await widget.svc.playRun(door: door);
    if (!mounted) return;
    if (run == null) {
      setState(() {
        _loading = false;
        _run = null;
      });
      return;
    }
    _take(run, keep: keep);
  }

  static DateTime? _parse(Object? iso) => iso is String ? DateTime.tryParse(iso)?.toLocal() : null;

  /// [keep]: the key of the message a control on the detail card just acted
  /// on. The re-read stays on it, at the same moment, so "Turn it back on" is
  /// still under the host's thumb – it used to snap back to rest and show
  /// some other message (WALK-LOG journey 7).
  void _take(Map<String, dynamic> run, {String? keep}) {
    final items = [for (final i in (run['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
    final from = _parse(run['from']);
    final to = _parse(run['to']);
    final day = DateTime.tryParse('${run['event_day'] ?? ''}');
    final last = DateTime.tryParse('${run['last_day'] ?? ''}') ?? day;

    setState(() {
      _run = run;
      _loading = false;
      _dots = items.where((i) => i['lane'] == 'guests' || i['lane'] == 'you').toList();
      _marks = items.where((i) => i['lane'] == 'page').toList();
      _phases = [for (final p in (run['phases'] as List? ?? const [])) if (p is Map) Map<String, dynamic>.from(p)];
      _tabs = [for (final p in (run['tabs'] as List? ?? const [])) '$p'];
      if (run['available'] == true && from != null && to != null && day != null && last != null) {
        _scale = RunScale.forRun(from, to, day, last.add(const Duration(days: 1)));
      }
    });

    final scale = _scale;
    if (scale == null) return;

    final kept = keep == null ? -1 : _dots.indexWhere((d) => d['key'] == keep);
    if (kept >= 0) {
      setState(() {
        _sel = kept;
        _banner = _dots[kept]['looks'] is Map && (_dots[kept]['looks'] as Map)['push'] is Map ? _dots[kept] : null;
      });
      return;
    }

    // AT REST, ON TODAY – or on a phase, when opened from its tab.
    var at = _parse(run['now']) ?? DateTime.now();
    final start = widget.startPhase;
    if (start != null) {
      final band = _band(start);
      final f = band == null ? null : DateTime.tryParse('${band['from']}');
      if (f != null && f.isAfter(at)) at = f.add(const Duration(hours: 12));
    }
    _x.value = scale.x(at).clamp(0.0, 1.0);
    _bucket.value = _bucketOf(at);

    // The detail card opens on what changed, else on the next message.
    final changed = _dots.indexWhere((d) => d['changed'] is String);
    final next = _dots.indexWhere((d) => (_parse(d['at']) ?? at).isAfter(at));
    setState(() => _sel = changed >= 0 ? changed : next);
    if (_sel >= 0 && _dots[_sel]['looks'] is Map && (_dots[_sel]['looks'] as Map)['push'] is Map) {
      setState(() => _banner = _dots[_sel]);
    }
    _syncPage(animate: false);
  }

  // ── playback ────────────────────────────────────────────────────────────

  int _bucketOf(DateTime at) => panelBucket(at);

  DateTime get _marker => _scale?.t(_x.value) ?? DateTime.now();

  void _onMove() {
    final b = _bucketOf(_marker);
    if (b != _bucket.value) {
      _bucket.value = b;
      _syncPage();
    }
  }

  void _onTick(Duration elapsed) {
    final dt = elapsed - _lastTick;
    _lastTick = elapsed;
    final before = _x.value;
    final next = (before + dt.inMicroseconds / _playLength.inMicroseconds).clamp(0.0, 1.0);
    _x.value = next;

    // A message whose moment the marker just passed LANDS: on the page, as
    // the notification it is, and on the detail card.
    final scale = _scale!;
    for (var i = 0; i < _dots.length; i++) {
      final at = _parse(_dots[i]['at']);
      if (at == null) continue;
      final dx = scale.x(at);
      if (dx > before && dx <= next) _land(i);
    }

    if (next >= 1) {
      _stop();
      FunnelClient.instance.track('run_completed', buildId: widget.svc.buildId);
    }
  }

  void _land(int i) {
    _bannerTimer?.cancel();
    setState(() {
      _sel = i;
      _showEmail = false;
      _banner = (_dots[i]['looks'] is Map && (_dots[i]['looks'] as Map)['push'] is Map) ? _dots[i] : null;
    });
    if (_banner != null) {
      _bannerTimer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted && _playing) setState(() => _banner = null);
      });
    }
  }

  void _play() {
    if (_scale == null) return;
    if (_startFromTop || _x.value >= 1) {
      _x.value = 0;
      _startFromTop = false;
    }
    FunnelClient.instance.track('run_played', buildId: widget.svc.buildId, props: {'from': _phaseAt(_marker)});
    _lastTick = Duration.zero;
    setState(() {
      _playing = true;
      _banner = null;
    });
    // Back to the top, where the pages and the line are both in view.
    if (_scroll.hasClients && _scroll.offset > 0) {
      final reduce = MediaQuery.of(context).disableAnimations;
      reduce ? _scroll.jumpTo(0) : _scroll.animateTo(0, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    }
    _ticker.start();
  }

  void _stop() {
    if (_ticker.isActive) _ticker.stop();
    if (mounted) setState(() => _playing = false);
  }

  void _jump(int i) {
    if (i < 0 || i >= _dots.length || _scale == null) return;
    _stop();
    _bannerTimer?.cancel();
    final at = _parse(_dots[i]['at']);
    if (at != null) _x.value = _scale!.x(at.add(const Duration(minutes: 1))).clamp(0.0, 1.0);
    _startFromTop = false;
    setState(() {
      _sel = i;
      _showEmail = false;
      _banner = (_dots[i]['looks'] is Map && (_dots[i]['looks'] as Map)['push'] is Map) ? _dots[i] : null;
    });
    FunnelClient.instance.track('run_dot_tapped', buildId: widget.svc.buildId, props: {
      'lane': '${_dots[i]['lane']}',
      'state': '${_dots[i]['state']}',
    });
  }

  // ── phases ──────────────────────────────────────────────────────────────

  Map<String, dynamic>? _band(String phase) {
    for (final p in _phases) {
      if (p['phase'] == phase) return p;
    }
    return null;
  }

  /// The phase the page is in at [at], by the day – the same day-by-day
  /// reading the server laid the band out by.
  String _phaseAt(DateTime at) {
    final day = DateTime(at.year, at.month, at.day);
    for (final p in _phases) {
      final f = DateTime.tryParse('${p['from']}');
      final l = DateTime.tryParse('${p['to']}');
      if (f != null && l != null && !day.isBefore(f) && !day.isAfter(l)) return '${p['phase']}';
    }
    return _phases.isEmpty ? 'before' : '${_phases.last['phase']}';
  }

  /// The phases drawn: the host's tabs, or one page when the layout is off.
  List<String> get _panelPhases {
    if (_tabs.length < 2) return [_phaseAt(_marker)];
    return _tabs;
  }

  /// The moment a panel is drawn at. The live one follows the marker; the
  /// others hold at their own moment, so each always shows its phase.
  DateTime _momentFor(String phase, DateTime marker) {
    if (_phaseAt(marker) == phase || _panelPhases.length == 1) {
      return panelMoment(marker);
    }
    final band = _band(phase);
    final from = DateTime.tryParse('${band?['from'] ?? ''}');
    final now = _parse(_run?['now']) ?? DateTime.now();
    if (from == null) return now;
    switch (phase) {
      case 'before':
        return now.isBefore(from) ? from.add(const Duration(hours: 12)) : now;
      case 'during':
        final start = '${widget.svc.build?['start_time'] ?? ''}';
        final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(start);
        return m == null
            ? from.add(const Duration(hours: 12))
            : from.add(Duration(hours: int.parse(m.group(1)!), minutes: int.parse(m.group(2)!) + 30));
      default:
        return from.add(const Duration(hours: 12));
    }
  }

  void _syncPage({bool animate = true}) {
    final phases = _panelPhases;
    final i = phases.indexOf(_phaseAt(_marker));
    if (i < 0 || i == _pageIndex) return;
    _pageIndex = i;
    if (!_pages.hasClients) return;
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (animate && !reduce) {
      _pages.animateToPage(i, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
    } else {
      _pages.jumpToPage(i);
    }
  }

  // ── controls on a line (Coming up's own) ────────────────────────────────

  Future<void> _control(String op, Map<String, dynamic> line) async {
    final key = line['key']?.toString();
    if (key == null) return;
    String? words;
    DateTime? at;
    if (op == 'edit') {
      words = await _editWords(line['words']?.toString() ?? '');
      if (words == null) return;
    } else if (op == 'move') {
      final messenger = ScaffoldMessenger.of(context);
      at = await pickSendTime(
        context,
        initial: DateTime.tryParse('${line['at'] ?? ''}'),
        helpText: 'When should it go?',
        onPast: () => messenger.showSnackBar(const SnackBar(content: Text('That time has already passed – pick a later one.'))),
      );
      if (at == null || !mounted) return;
    }
    final err = await widget.svc.mimiIntent(op, key, words: words, door: 'preview', at: at);
    FunnelClient.instance.track('run_edit_from', buildId: widget.svc.buildId, props: {'action': op == 'edit' ? 'words' : (op == 'move' ? 'time' : op)});
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(switch (op) {
        'stop' => 'Stopped – it won\'t go this time.',
        'resume' => 'It\'s back on.',
        'move' => 'Moved – it goes ${sendTimeLabel(at!)}.',
        'unmove' => "Back on Mimi's time.",
        _ => 'Saved – that\'s what goes out.',
      }),
    ));
    await _load('refresh', keep: key);
  }

  Future<String?> _editWords(String current) {
    final ctrl = TextEditingController(text: current);
    return showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Change the words'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cancel')),
          FilledButton(
            style: eventPanelPrimaryStyle(t, house: context.house),
            onPressed: () => Navigator.pop(dctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  // ── build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;

    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: CenteredContent(
          maxWidth: kChromeMaxWidth,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : kChromeHorizontalPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 64,
                  child: Row(
                    children: [
                      EventPanelCircleButton(
                        tokens: t,
                        icon: Icons.arrow_back,
                        tooltip: 'Back to the event',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        // "Preview" (owner, Sep 24 2026): "How Harry Potter
                        // Marathon runs" cut off at device width. The host came
                        // from the event – its name is not needed here.
                        child: Text(
                          'Preview',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: roleStyle(TextRole.section, tokens: t, house: context.house),
                        ),
                      ),
                      // ONE-PANEL-PLAN §3/§5: GUEST VIEW lives here now – it
                      // was "As a guest" beside the page tabs. Preview is the
                      // one place to see what goes out, and both show the
                      // host's current edits: a pass signed from the panel
                      // draws the unsaved event. Offered only where a guest's
                      // copy really differs (owner, Sep 19 2026).
                      // The top row stays one line: at device width the pill
                      // drops its word and keeps the eye.
                      if (widget.svc.guestViewDifferences.isNotEmpty) ...[
                        if (narrow)
                          EventPanelCircleButton(
                            tokens: t,
                            icon: Icons.visibility_outlined,
                            tooltip: 'Guest view',
                            onPressed: () => showGuestPreview(context, widget.svc),
                          )
                        else
                          FilledButton.icon(
                            style: eventPanelPillStyle(t, compact: true, house: context.house),
                            onPressed: () => showGuestPreview(context, widget.svc),
                            icon: const Icon(Icons.visibility_outlined, size: 16),
                            label: const Text('Guest view'),
                          ),
                        const SizedBox(width: 8),
                      ],
                      if (_run?['available'] == true) _chip('Example guests', grey: true),
                    ],
                  ),
                ),
                Expanded(child: _body(narrow)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(bool narrow) {
    if (_loading) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
    final run = _run;
    if (run == null || run['available'] != true || _scale == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            run == null ? "Couldn't load it just now – try again in a moment." : 'There\'s nothing to play yet.',
            textAlign: TextAlign.center,
            style: t.bodyStyle('md', color: t.textMuted),
          ),
        ),
      );
    }

    final intro = Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Text.rich(_intro(run), style: t.bodyStyle('md', color: t.textMuted)),
      ),
    );

    return LayoutBuilder(builder: (context, box) {
      // ONE SCREEN AT REST (owner, Sep 21 2026: Play and the notification
      // landing on the page were never on screen together). On a wide window
      // the explainer, the pages and the timeline share EXACTLY the height
      // there is – the pages take what the other two leave, measured, not
      // guessed – and the detail card starts below. Too short a window for
      // pages worth looking at falls back to scrolling, rather than
      // squeezing them.
      // ALWAYS on a wide window (owner, Sep 21 2026: a 1080p laptop at 125%
      // scaling is ~620 tall here, and the old "too short, scroll instead"
      // fallback brought back exactly the layout this replaced). Below
      // [_fitMinHeight] the one screen is held at that height and scrolls a
      // little, rather than turning back into a long page.
      final fitHeight = math.max(box.maxHeight - 8, _fitMinHeight);

      // THE SPLIT (owner, Sep 22 2026, phases-layout-drafts.html draft 1):
      // a row of pages across the top spent the height and wasted the width.
      // Wide enough for a column beside them, the pages stand at full height
      // on the left and the player takes the right – Play, the reassurance,
      // the line, the totals and the selected message's words.
      if (box.maxWidth >= _splitMinWidth) {
        return SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.only(bottom: 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: fitHeight,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    intro,
                    Expanded(child: LayoutBuilder(builder: (context, area) => _split(area))),
                  ],
                ),
              ),
            ],
          ),
        );
      }

      // Between a device and the split: the one-screen row, stacked.
      final fit = !narrow;
      final scroll = SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (fit)
              SizedBox(
                height: fitHeight,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    intro,
                    _heading(_panelPhases.length == 1 ? 'Your page' : 'Your page, phase by phase'),
                    Expanded(
                      child: ValueListenableBuilder<int>(
                        valueListenable: _bucket,
                        builder: (_, _, _) => _panels(narrow, fill: true),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _heading('Everything that goes out'),
                    _timelineCard(narrow, compact: true),
                  ],
                ),
              )
            else ...[
              intro,
              _heading(_panelPhases.length == 1 ? 'Your page' : 'Your page, phase by phase'),
              ValueListenableBuilder<int>(
                valueListenable: _bucket,
                builder: (_, _, _) => _panels(narrow),
              ),
              const SizedBox(height: 14),
              _heading('Everything that goes out'),
              _timelineCard(narrow),
            ],
            if (_sel >= 0 && _sel < _dots.length) ...[
              const SizedBox(height: 14),
              _heading('This message'),
              _detail(_dots[_sel], narrow),
            ],
            if (fit) ...[
              const SizedBox(height: 14),
              _heading('In total'),
              _totalsCard(),
            ],
          ],
        ),
      );
      if (!narrow) return scroll;
      // ON A DEVICE nothing fits one screen, so Play stays in reach: a
      // player bar pinned under everything, and the timeline card keeps only
      // the line (one Play, never two).
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [Expanded(child: scroll), _playerBar()],
      );
    });
  }

  /// The shortest the one screen is drawn: below it the pages would be too
  /// short to read, so the one screen holds this height and scrolls a little.
  static const double _fitMinHeight = 560;

  /// Wide enough for the player column beside the pages.
  static const double _splitMinWidth = 1100;

  /// The pages at full height on the left, never more than [_pagesShare] of
  /// the width between them and never wider than a device; the player gets
  /// the rest.
  static const double _pagesShare = 0.6;

  Widget _split(BoxConstraints area) {
    final n = _panelPhases.length;
    // Each side opens with a section title (owner: never untitled groups).
    const gap = 16.0, labelH = 32.0, headH = _headingHeight;
    final maxW = math.min(kPanelDevice.width, (area.maxWidth * _pagesShare - gap * (n - 1)) / n);
    final pageH = math.min(area.maxHeight - labelH - headH, maxW * kPanelDevice.height / kPanelDevice.width);
    final pageW = math.max(120.0, pageH * kPanelDevice.width / kPanelDevice.height);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _heading(_panelPhases.length == 1 ? 'Your page' : 'Your page, phase by phase'),
            ValueListenableBuilder<int>(
              valueListenable: _bucket,
              builder: (_, _, _) {
                final marker = _marker;
                final live = _phaseAt(marker);
                final phases = _panelPhases;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < phases.length; i++) ...[
                      if (i > 0) const SizedBox(width: gap),
                      SizedBox(width: pageW, child: _panelColumn(phases[i], marker, live, showCaption: false)),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
        const SizedBox(width: 22),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _heading('Everything that goes out'),
              // The totals are this section's own sum, so they close its card
              // rather than taking a titled section of their own.
              _timelineCard(false, compact: true),
              if (_sel >= 0 && _sel < _dots.length) ...[
                const SizedBox(height: 12),
                _heading('This message'),
                // The words of the message on the page, right beside it and
                // straight under the line – before the totals, which matter
                // less – scrolling inside the column if they run long.
                Flexible(child: SingleChildScrollView(child: _detail(_dots[_sel], false))),
              ],
            ],
          ),
        ),
      ],
    );
  }

  static const double _headingHeight = 30;

  /// A house section title – 17, heavy, the event's heading face – the same
  /// as EventPanelSection, sized to [_headingHeight] so the one-screen
  /// arithmetic can count it.
  Widget _heading(String label) => SizedBox(
        height: _headingHeight,
        child: Align(
          alignment: Alignment.topLeft,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.headingStyle('h3').copyWith(fontSize: MimiType.section, fontWeight: FontWeight.w800, letterSpacing: 0, color: t.textStrong),
          ),
        ),
      );

  Widget _playButton({required bool short}) => FilledButton.icon(
        style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
        onPressed: _playing ? _stop : _play,
        icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 20),
        label: Text(_playing ? 'Pause' : (_x.value >= 1 ? (short ? 'Again' : 'Play again') : 'Play')),
      );

  Widget _playerBar() {
    return Container(
      decoration: BoxDecoration(
        color: t.bg,
        border: Border(top: BorderSide(color: eventPanelHairline(t, house: context.house))),
        boxShadow: const [BoxShadow(color: Color(0x1F000000), blurRadius: 16, offset: Offset(0, -6))],
      ),
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            _playButton(short: true),
            const SizedBox(width: 6),
            EventPanelCircleButton(tokens: t, icon: Icons.chevron_left_rounded, tooltip: 'Previous message', size: 34, onPressed: () => _jump(_sel <= 0 ? 0 : _sel - 1)),
            const SizedBox(width: 6),
            EventPanelCircleButton(tokens: t, icon: Icons.chevron_right_rounded, tooltip: 'Next message', size: 34, onPressed: () => _jump(_sel + 1)),
            const SizedBox(width: 10),
            Expanded(
              child: ValueListenableBuilder<double>(
                valueListenable: _x,
                builder: (_, x, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      DateFormat('EEE MMM d, h:mm a').format(_marker),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyStyle('sm', weight: 'bold', color: t.textStrong).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(value: x, minHeight: 4, color: t.accent, backgroundColor: eventPanelGround(t, house: context.house)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // The one explainer line: the event's two pages (COMPONENT-CONTRACT-PLAN
  // §1), or its one when the host turned After off.
  TextSpan _intro(Map<String, dynamic> run) {
    final strong = t.bodyStyle('md', weight: 'bold', color: t.textStrong);
    if (_tabs.length < 2) {
      return const TextSpan(
        text: 'Your event keeps one page, before and after. Here is everything that goes out, from today to the day it lands in Memories.',
      );
    }
    final parts = <InlineSpan>[
      const TextSpan(text: 'Your event has two pages: '),
      TextSpan(text: 'Plans', style: strong),
      const TextSpan(text: ' until it is over, then '),
      TextSpan(text: 'Memories', style: strong),
      const TextSpan(text: '. You arrange each one; the event moves between them by itself.'),
    ];
    if (run['example_date'] == true) {
      parts.add(const TextSpan(text: " You haven't picked the day yet, so this plays it three weeks out."));
    }
    return TextSpan(children: parts);
  }

  Widget _panels(bool narrow, {bool fill = false}) {
    final phases = _panelPhases;
    final marker = _marker;
    final live = _phaseAt(marker);
    if (fill) {
      // The pages take the height they were given; each is a device's shape
      // inside it, never wider than a device.
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < phases.length; i++) ...[
            if (i > 0) const SizedBox(width: 16),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: _panelColumn(phases[i], marker, live, fill: true),
              ),
            ),
          ],
        ],
      );
    }
    if (narrow || phases.length == 1) {
      final h = (MediaQuery.sizeOf(context).width * 0.88 - 8) * kPanelDevice.height / kPanelDevice.width + 64;
      if (phases.length == 1) return SizedBox(height: h, child: _panelColumn(phases.first, marker, live));
      return SizedBox(
        height: h,
        child: PageView.builder(
          controller: _pages,
          itemCount: phases.length,
          onPageChanged: (i) => _pageIndex = i,
          itemBuilder: (_, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _panelColumn(phases[i], marker, live),
          ),
        ),
      );
    }
    // A device's width at most: two phases on a wide window would otherwise
    // each draw a page 600 wide and 900 tall, which is not a device at all.
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < phases.length; i++) ...[
          if (i > 0) const SizedBox(width: 16),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: _panelColumn(phases[i], marker, live),
            ),
          ),
        ],
      ],
    );
  }

  Widget _panelColumn(String phase, DateTime marker, String live, {bool fill = false, bool showCaption = true}) {
    // Filling a given height, the device takes what the label and caption
    // leave and keeps its shape inside it.
    Widget grow(Widget w) => fill ? Expanded(child: Align(alignment: Alignment.topCenter, child: w)) : w;
    final layoutOff = _tabs.length < 2;
    final isLive = phase == live;
    final band = _band(phase);
    final caption = layoutOff
        ? 'Your copy – guests see it without your controls.'
        : phase == 'after'
            ? 'Once it\'s over – the memory.'
            : 'Until it\'s over, the day itself included.';
    final reduce = MediaQuery.of(context).disableAnimations;
    final banner = _banner;
    final bannerHere = banner != null && _phaseAt(_parse(banner['at']) ?? marker) == phase;

    return AnimatedOpacity(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 300),
      opacity: _playing && !isLive ? 0.5 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(layoutOff ? 'Your page' : phaseTabLabel(phase),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStyle('md', weight: 'bold', color: t.textStrong)),
                ),
                const SizedBox(width: 8),
                if (band != null && !layoutOff)
                  Flexible(
                    child: Text('${band['label'] ?? ''}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStyle('sm', color: t.textMuted)),
                  ),
                if (isLive) ...[const SizedBox(width: 8), _chip(_playing ? 'Now' : 'Today', solid: true)],
              ],
            ),
          ),
          grow(AnimatedContainer(
            duration: reduce ? Duration.zero : const Duration(milliseconds: 300),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: isLive ? t.accent : eventPanelHairline(t, house: context.house), width: isLive ? 2 : 1),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(21),
              child: AspectRatio(
                aspectRatio: kPanelDevice.width / kPanelDevice.height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: FittedBox(
                          fit: BoxFit.fitWidth,
                          alignment: Alignment.topCenter,
                          child: PhasePanel(
                            event: widget.svc.build,
                            ast: widget.svc.ast,
                            tokens: t,
                            state: widget.state,
                            phase: phase,
                            at: _momentFor(phase, marker),
                            layoutOff: layoutOff,
                          ),
                        ),
                      ),
                    ),
                    // THE NOTIFICATION LANDS ON THE PAGE, at full size – a
                    // scaled-down banner is a banner nobody can read.
                    Positioned(
                      left: 8,
                      right: 8,
                      top: 8,
                      child: AnimatedSwitcher(
                        duration: reduce ? Duration.zero : const Duration(milliseconds: 380),
                        transitionBuilder: (child, anim) => SlideTransition(
                          position: Tween(begin: const Offset(0, -1.2), end: Offset.zero)
                              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: bannerHere ? _notification(banner, key: ValueKey(banner['key'])) : const SizedBox.shrink(key: ValueKey('none')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )),
          // On the one screen the explainer line above already says what each
          // phase leads with; the pages get that room instead.
          if (!fill && showCaption)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(caption, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodyStyle('sm', color: t.textMuted)),
            ),
        ],
      ),
    );
  }

  Widget _notification(Map<String, dynamic> item, {Key? key}) {
    final push = ((item['looks'] as Map?)?['push'] as Map?) ?? const {};
    return DeviceNotification(
      key: key,
      title: '${push['title'] ?? ''}',
      body: '${push['body'] ?? ''}',
      forYou: item['lane'] == 'you',
    );
  }

  // ── the line ────────────────────────────────────────────────────────────

  /// [compact]: the one-screen layout – the card is Play, the reassurance and
  /// the line; the totals follow just under it ([_totalsCard]).
  Widget _timelineCard(bool narrow, {bool compact = false}) {
    final run = _run!;
    final totals = (run['totals'] as Map?) ?? const {};
    final changed = _dots.where((d) => d['changed'] is String).length;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: eventPanelCardDecoration(t, house: context.house),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ONE Play: on a wide window it heads this card; on a device the
          // player bar has it, and the card says what it is instead.
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: narrow
                ? [
                    // Titled above the card ("Everything that goes out"); the
                    // card says the span it covers.
                    Text("From the day it's made to the day it's a memory", style: t.bodyStyle('sm', color: t.textMuted)),
                    if (changed > 0) _chip('$changed changed since you last looked', changed: true),
                    ?_goneChip(run),
                  ]
                : [
                    _playButton(short: false),
                    EventPanelCircleButton(tokens: t, icon: Icons.chevron_left_rounded, tooltip: 'Previous message', onPressed: () => _jump(_sel <= 0 ? 0 : _sel - 1)),
                    EventPanelCircleButton(tokens: t, icon: Icons.chevron_right_rounded, tooltip: 'Next message', onPressed: () => _jump(_sel + 1)),
                    ValueListenableBuilder<double>(
                      valueListenable: _x,
                      builder: (_, _, _) => Text(
                        DateFormat('EEE MMM d, h:mm a').format(_marker),
                        style: t.bodyStyle('md', weight: 'bold', color: t.textStrong).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                    if (changed > 0) _chip('$changed changed since you last looked', changed: true),
                    ?_goneChip(run),
                    // THE CHECK, beside Play, so it is on the one screen too.
                    if (compact) _calmLine(run),
                  ],
          ),
          // Compact: the sum in ONE line under Play – the section's own
          // totals, kept inside its card and short enough that the message
          // beside the page keeps the room (owner: title every section, so
          // the totals do not get a heading of their own to eat it).
          if (compact) ...[
            const SizedBox(height: 6),
            Text(
              [
                '${totals['guests'] ?? 0} to guests',
                '${totals['you'] ?? 0} to you',
                if ((totals['maybe'] ?? 0) is int && (totals['maybe'] as int) > 0) '${totals['maybe']} only if they happen',
                if ((totals['phases'] ?? 0) is int && (totals['phases'] as int) > 0) '${totals['phases']} phases',
                '1 memory on ${totals['memory_label'] ?? 'the day after'}',
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.bodyStyle('sm', color: t.textMuted),
            ),
            if (run['maybe_asks'] is int && (run['maybe_asks'] as int) > 0)
              Text(
                'If they come up, Mimi might ask you about ${run['maybe_asks']} ${run['maybe_asks'] == 1 ? 'thing' : 'things'}.',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodyStyle('sm', color: t.textMuted),
              ),
          ],
          const SizedBox(height: 12),
          ValueListenableBuilder<double>(
            valueListenable: _x,
            builder: (_, x, _) => _Line(
              tokens: t,
              scale: _scale!,
              x: x,
              phases: _phases,
              dots: _dots,
              marks: _marks,
              selected: _sel,
              onTap: _jump,
            ),
          ),
          if (!compact) ...[
          const SizedBox(height: 10),
          Divider(height: 1, color: eventPanelHairline(t, house: context.house)),
          const SizedBox(height: 10),
          ..._totals(run, totals),
          ],
          ..._footnotes(run),
        ],
      ),
    );
  }

  /// The totals and the reassurance, on their own card under the one screen.
  Widget _totalsCard() {
    final run = _run!;
    final totals = (run['totals'] as Map?) ?? const {};
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: eventPanelCardDecoration(t, house: context.house),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _totals(run, totals, calm: false)),
    );
  }

  Widget _calmLine(Map<String, dynamic> run) => Text(
        run['calm'] == true
            ? 'Nothing is waiting on you now.'
            : '${run['asks']} ${run['asks'] == 1 ? 'thing is' : 'things are'} waiting on you on the desk.',
        style: t.bodyStyle('sm', weight: 'bold', color: t.textStrong),
      );

  List<Widget> _totals(Map<String, dynamic> run, Map totals, {bool calm = true}) => [
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              _total('${totals['guests'] ?? 0}', 'to guests, in words you approved'),
              _total('${totals['you'] ?? 0}', 'to you'),
              if ((totals['maybe'] ?? 0) is int && (totals['maybe'] as int) > 0) _total('${totals['maybe']}', 'more, only if they happen'),
              // 0 when the page does not switch (layout off, or one tab).
              if ((totals['phases'] ?? 0) is int && (totals['phases'] as int) > 0)
                _total('${totals['phases']}', 'phases, switching by themselves'),
              _total('1', 'memory on ${totals['memory_label'] ?? 'the day after'}'),
            ],
          ),
          const SizedBox(height: 6),
          // WHAT WAITS ON YOU NOW, and – quieter – what might. A possible ask
          // is never counted as a certain one (owner, Sep 21 2026).
          if (calm) _calmLine(run),
          if (run['maybe_asks'] is int && (run['maybe_asks'] as int) > 0)
            Text(
              'If they come up, Mimi might ask you about ${run['maybe_asks']} ${run['maybe_asks'] == 1 ? 'thing' : 'things'} – on the desk, with the words ready.',
              style: t.bodyStyle('sm', color: t.textMuted),
            ),
        ];

  Widget _total(String n, String what) => Text.rich(
        TextSpan(children: [
          TextSpan(text: n, style: t.bodyStyle('sm', weight: 'bold', color: t.textStrong)),
          TextSpan(text: ' $what'),
        ]),
        style: t.bodyStyle('sm', color: t.textMuted),
      );

  Widget _chip(String label, {bool grey = false, bool solid = false, bool changed = false}) {
    final bg = changed
        ? const Color(0xFFFFF1C7)
        : solid
            ? t.accent
            : grey
                ? eventPanelGround(t, house: context.house)
                : t.accent.withValues(alpha: 0.12);
    final fg = changed
        ? const Color(0xFF7A5A00)
        : solid
            ? t.onAccent
            : grey
                ? t.textMuted
                : eventPanelInk(t, house: context.house);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w800, color: fg, letterSpacing: 0.2)),
    );
  }

  // ── the detail card ─────────────────────────────────────────────────────

  Widget _detail(Map<String, dynamic> item, bool narrow) {
    final you = item['lane'] == 'you';
    final looks = (item['looks'] as Map?) ?? const {};
    final email = looks['email'] as Map?;
    final can = [for (final c in (item['can'] as List? ?? const [])) '$c'];
    final words = item['words']?.toString();
    final pending = looks['pending']?.toString();
    final who = [
      if (item['audience'] != null) (you ? 'Only you' : 'To ${item['audience']}'),
      // A count of nobody is not a fact worth printing.
      if (item['recipients'] is int && (item['recipients'] as int) > 0) '${item['recipients']} ${item['recipients'] == 1 ? 'person' : 'people'}',
      _byLine(item),
      if (looks['as'] is String && !you) 'as ${(looks['as'] as String).toLowerCase()} sees it',
    ].whereType<String>().join(' · ');

    // ONE PILL A LINE (pattern 7, UX-AUDIT-13 X6): the first thing the line
    // can do is the pill, the rest are quiet links beside it – it was up to
    // five pills in a row. Each is Coming up's own control.
    final ops = <(String, String)>[
      if (can.contains('edit')) ('edit', 'Change the words'),
      // Coming up's own "Change the time" (owner, Sep 25 2026).
      if (can.contains('move')) ('move', 'Change the time'),
      // UX-AUDIT-12: a moved countdown line or ask goes back to Mimi's own.
      if (can.contains('unmove')) ('unmove', "Back to Mimi's time"),
      if (can.contains('stop')) ('stop', 'Turn it off this time'),
      if (can.contains('resume')) ('resume', 'Turn it back on'),
    ];
    final controls = <Widget>[
      for (var i = 0; i < ops.length; i++)
        i == 0
            ? FilledButton(style: eventPanelPillStyle(t, compact: true, house: context.house), onPressed: () => _control(ops[i].$1, item), child: Text(ops[i].$2))
            : TextButton(style: eventPanelLinkStyle(t, compact: true, house: context.house), onPressed: () => _control(ops[i].$1, item), child: Text(ops[i].$2)),
      if (can.isEmpty && widget.onOpenDesk != null && item['state'] != 'sent')
        TextButton(
          style: eventPanelLinkStyle(t, compact: true, house: context.house),
          onPressed: () {
            Navigator.of(context).pop();
            widget.onOpenDesk!();
          },
          child: const Text('Open Autopilot'),
        ),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: eventPanelCardDecoration(t, house: context.house),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${item['title'] ?? ''}', style: t.bodyStyle('md', weight: 'bold', color: t.textStrong)),
              _chip(you ? 'To you' : 'To guests'),
              if (item['state'] == 'example') _chip('If it happens', grey: true),
              if (item['state'] == 'sent') _chip('Sent', grey: true),
              if (item['state'] == 'stopped') _chip('Off this time', grey: true),
              Text('${item['label'] ?? ''}', style: t.bodyStyle('sm', color: t.textMuted)),
            ],
          ),
          const SizedBox(height: 10),
          if (words != null && words.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
              decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(12), border: Border.all(color: eventPanelHairline(t, house: context.house))),
              child: Text(words, style: t.bodyStyle('md', color: t.textStrong)),
            )
          else if (pending != null)
            Text(pending, style: t.bodyStyle('sm', color: t.textMuted)),
          // What changed reads after the words it changed, and keeps the words
          // high in the card, next to the page they land on.
          if (item['changed'] is String) ...[
            const SizedBox(height: 6),
            Align(alignment: Alignment.centerLeft, child: _chip('${item['changed']}', changed: true)),
          ],
          if (who.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(who, style: t.bodyStyle('sm', color: t.textMuted)),
          ],
          if (item['note'] is String) ...[
            const SizedBox(height: 4),
            Text('${item['note']}', style: t.bodyStyle('sm', color: t.textMuted)),
          ],
          if (email != null && !you) ...[
            const SizedBox(height: 4),
            TextButton(
              style: eventPanelLinkStyle(t, compact: true, house: context.house),
              onPressed: () => setState(() => _showEmail = !_showEmail),
              child: Text(_showEmail ? 'Hide the email' : 'Guests without the app get this by email'),
            ),
            if (_showEmail)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: EmailPreviewRow(
                  from: '${email['from'] ?? 'Mimi'}',
                  subject: '${email['subject'] ?? ''}',
                  preview: '${email['preview'] ?? ''}',
                ),
              ),
          ],
          if (controls.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: controls),
          ],
        ],
      ),
    );
  }

  String? _byLine(Map<String, dynamic> item) => switch ('${item['by']}') {
        'countdown' => 'the countdown',
        'mimi' => item['lane'] == 'you' ? 'from Mimi' : 'Mimi sends it',
        'you' => 'you wrote it',
        // A co-host's scheduled message (review, Sep 25 2026).
        'host' => '${item['by_name'] ?? 'another host'} wrote it',
        'your event' => 'built into your event',
        _ => null,
      };

  List<Map> _goneOf(Map<String, dynamic> run) => [for (final g in (run['gone'] as List? ?? const [])) if (g is Map) g];
  List<Map> _ifOnlyOf(Map<String, dynamic> run) => [for (final l in (run['if_only'] as List? ?? const [])) if (l is Map) l];

  /// "1 no longer sent", beside "changed since you last looked": what went
  /// away is part of what changed, and a tap says what it was.
  Widget? _goneChip(Map<String, dynamic> run) {
    final gone = _goneOf(run);
    if (gone.isEmpty) return null;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _showGone = !_showGone),
        child: _chip('${gone.length} no longer sent', grey: true),
      ),
    );
  }

  /// THE FOOTNOTES of "Everything that goes out", in its own small type and
  /// inside its card: what is no longer sent (when asked), and the if-only
  /// jobs that have no date – so they are not dots on the line – behind one
  /// quiet line. They used to be a titled, full-width section of their own
  /// under the one screen, which made a footnote look like a chapter.
  List<Widget> _footnotes(Map<String, dynamic> run) {
    final quiet = t.bodyStyle('sm', color: t.textMuted);
    final strong = t.bodyStyle('sm', weight: 'bold', color: t.textMuted);
    final out = <Widget>[];
    final gone = _goneOf(run);
    if (_showGone && gone.isNotEmpty) {
      out.add(const SizedBox(height: 8));
      for (final g in gone) {
        out.add(Text('No longer sent: ${g['title']}${g['label'] != null ? ' (${g['label']})' : ''}', style: quiet));
      }
    }
    final ifOnly = _ifOnlyOf(run);
    // A PAUSED alert stays listed, saying so (owner, Sep 25 2026: pausing one
    // "doesn't seem to reflect that in preview"); the count is what can still
    // happen, and the paused ones are named beside it.
    final paused = ifOnly.where((l) => l['paused'] == true).length;
    final live = ifOnly.length - paused;
    if (ifOnly.isNotEmpty) {
      out.add(const SizedBox(height: 6));
      out.add(Align(
        alignment: Alignment.centerLeft,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _showIfOnly = !_showIfOnly),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    [
                      if (live > 0) '$live more with no date – only if something happens',
                      if (paused > 0) '$paused paused',
                    ].join(' · '),
                    style: quiet,
                  ),
                ),
                Icon(_showIfOnly ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: t.textMuted),
              ],
            ),
          ),
        ),
      ));
      if (_showIfOnly) {
        for (final l in ifOnly) {
          final off = l['paused'] == true;
          out.add(Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: '${l['when']}', style: off ? strong.copyWith(decoration: TextDecoration.lineThrough) : strong),
                TextSpan(text: ' – ${l['then']}'),
              ]),
              style: quiet,
            ),
          ));
        }
      }
    }
    return out;
  }
}
// ── the line itself ────────────────────────────────────────────────────────

class _Line extends StatelessWidget {
  const _Line({
    required this.tokens,
    required this.scale,
    required this.x,
    required this.phases,
    required this.dots,
    required this.marks,
    required this.selected,
    required this.onTap,
  });

  final DesignTokens tokens;
  final RunScale scale;
  final double x;
  final List<Map<String, dynamic>> phases;
  final List<Map<String, dynamic>> dots;
  final List<Map<String, dynamic>> marks;
  final int selected;
  final ValueChanged<int> onTap;

  static const _you = Color(0xFF2F55B8);

  DateTime? _at(Object? iso) => iso is String ? DateTime.tryParse(iso)?.toLocal() : null;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      // Each lane's label sits ABOVE its line, so a dot at the very start of
      // the run (the invite, on the day it was made) never covers it.
      const laneG = 44.0, laneY = 84.0, dot = 22.0;
      final fmt = DateFormat('MMM d');

      final bands = <Widget>[];
      for (final p in phases) {
        final f = DateTime.tryParse('${p['from']}');
        final l = DateTime.tryParse('${p['to']}');
        if (f == null || l == null) continue;
        final a = scale.x(f), b = scale.x(l.add(const Duration(days: 1)));
        final color = switch ('${p['phase']}') {
          'before' => t.accent.withValues(alpha: 0.14),
          'during' => t.accent.withValues(alpha: 0.30),
          _ => eventPanelGround(t, house: context.house),
        };
        bands.add(Positioned(
          left: a * w,
          width: ((b - a) * w).clamp(2.0, w),
          top: 0,
          height: 22,
          child: Container(
            color: color,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.centerLeft,
            child: (b - a) * w > 70
                ? Text(phaseTabLabel('${p['phase']}'), maxLines: 1, overflow: TextOverflow.clip, style: t.bodyStyle('xs', weight: 'bold', color: t.textMuted))
                : null,
          ),
        ));
      }

      // DOTS CLOSER THAN A DOT ARE ONE DOT, with a count (owner's screenshot,
      // Sep 21 2026: the "You get" lane stacked rings on top of each other).
      // A tap opens the first of them; ‹ › steps through the rest.
      final groups = <List<int>>[];
      for (final lane in const ['guests', 'you']) {
        final idx = [
          for (var i = 0; i < dots.length; i++)
            if (dots[i]['lane'] == lane && _at(dots[i]['at']) != null) i,
        ]..sort((a, b) => scale.x(_at(dots[a]['at'])!).compareTo(scale.x(_at(dots[b]['at'])!)));
        for (final i in idx) {
          final px = scale.x(_at(dots[i]['at'])!) * w;
          final last = groups.isEmpty ? null : groups.last;
          if (last != null &&
              dots[last.first]['lane'] == lane &&
              px - scale.x(_at(dots[last.first]['at'])!) * w < dot) {
            last.add(i);
          } else {
            groups.add([i]);
          }
        }
      }

      final pins = <Widget>[];
      for (final g in groups) {
        final i = g.first;
        final d = dots[i];
        final at = _at(d['at'])!;
        final you = d['lane'] == 'you';
        final ink = you ? _you : t.accent;
        // "Only if it happens" is a dashed ring that never fills; a group is
        // dashed only when every message in it is one.
        final example = g.every((j) => dots[j]['state'] == 'example');
        final done = scale.x(at) <= x;
        final sel = g.contains(selected);
        final changed = g.any((j) => dots[j]['changed'] is String);
        final count = g.length;
        pins.add(Positioned(
          left: (scale.x(at) * w - dot / 2).clamp(0.0, w - dot),
          top: (you ? laneY : laneG) - dot / 2 + 12,
          child: Semantics(
            button: true,
            label: count > 1
                ? '$count messages around ${d['label'] ?? ''}'
                : '${d['title'] ?? 'Message'}, ${d['label'] ?? ''}${example ? ', only if it happens' : ''}',
            child: GestureDetector(
              onTap: () => onTap(sel ? selected : i),
              child: SizedBox(
                width: dot,
                height: dot,
                child: Stack(clipBehavior: Clip.none, children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: dot,
                    height: dot,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done && !example ? ink : eventPanelCardColor(t, house: context.house),
                      border: example ? null : Border.all(color: ink, width: 2, strokeAlign: BorderSide.strokeAlignInside),
                      boxShadow: sel ? [BoxShadow(color: ink.withValues(alpha: 0.35), blurRadius: 0, spreadRadius: 4)] : null,
                    ),
                    child: example ? CustomPaint(painter: _DashedRing(ink)) : null,
                  ),
                  if (count > 1)
                    Positioned.fill(
                      child: Center(
                        child: Text(
                          '$count',
                          style: TextStyle(fontSize: MimiType.micro, fontWeight: FontWeight.w800, color: done && !example ? Colors.white : ink, height: 1),
                        ),
                      ),
                    ),
                  if (changed)
                    Positioned(
                      right: -3,
                      top: -3,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(color: const Color(0xFFE5B400), shape: BoxShape.circle, border: Border.all(color: eventPanelCardColor(t, house: context.house), width: 2)),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ));
      }

      final lines = <Widget>[
        for (final m in marks)
          if (_at(m['at']) != null)
            Positioned(left: scale.x(_at(m['at'])!) * w, top: 0, bottom: 20, width: 1, child: ColoredBox(color: t.textMuted.withValues(alpha: 0.35))),
      ];

      List<Widget> lane(double center, String label) => [
            Positioned(
              left: 0,
              top: center - 28,
              child: Text(label.toUpperCase(), style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: t.textFaint)),
            ),
            Positioned(left: 0, right: 0, top: center, height: 1, child: ColoredBox(color: eventPanelHairline(t, house: context.house))),
          ];

      final day = DateTime.tryParse('${phases.isNotEmpty ? phases.firstWhere((p) => p['phase'] != 'before', orElse: () => phases.last)['from'] : ''}');
      final tickDates = <DateTime>[scale.start, if (day != null) day.subtract(const Duration(days: 7)), if (day != null) day, scale.end];
      final ticks = <Widget>[];
      double lastRight = -100;
      for (final d in tickDates) {
        final px = scale.x(d) * w;
        if (px - lastRight < 56) continue;
        lastRight = px;
        ticks.add(Positioned(
          left: (px - 28).clamp(0.0, w - 56),
          width: 56,
          top: 112,
          child: Text(fmt.format(d), textAlign: TextAlign.center, maxLines: 1, style: t.bodyStyle('xs', color: t.textMuted)),
        ));
      }

      return SizedBox(
        height: 130,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(height: 22, width: w, child: Stack(children: bands))),
            ...lane(laneG + 12, 'Guests get'),
            ...lane(laneY + 12, 'You get'),
            ...lines,
            ...pins,
            Positioned(
              left: x * w - 1,
              top: -4,
              height: 108,
              width: 2,
              child: IgnorePointer(child: ColoredBox(color: t.textStrong)),
            ),
            ...ticks,
          ],
        ),
      );
    });
  }
}

/// "Only if it happens": a ring drawn in dashes, the way the draft drew it.
class _DashedRing extends CustomPainter {
  const _DashedRing(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final r = Rect.fromLTWH(1, 1, size.width - 2, size.height - 2);
    const dashes = 8;
    const sweep = 3.14159265 * 2 / dashes;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(r, i * sweep, sweep * 0.55, false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedRing old) => old.color != color;
}
