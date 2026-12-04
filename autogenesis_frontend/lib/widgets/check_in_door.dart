// CHECK-IN (Sep 17 2026) — the host's door, and the guest's code.
//
// A HOST TOOL, OPTIONAL, NEVER A GATE. The host turns it on in Settings (or
// asks Mimi); each guest then has a code beside their RSVP, and hosts and
// co-hosts get this screen: a scanner, the list, walk-ins, and the numbers
// side by side — who is here, who said they were coming, how many spots. No
// scan refuses anybody entry; the screen records arrivals, and an event that
// used it remembers who really came.
//
// THE SERVER IS THE TRUTH. Every act answers with the whole door, so this
// screen draws what the server holds rather than its own guess; another host's
// device checking somebody in bumps `svc.checkInChanged`, and the list re-reads.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open the door for a host.
Future<void> showCheckInDoor(BuildContext context, BuildChannelService svc) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => CheckInDoor(svc: svc),
  );
}

/// Show a guest their own code.
Future<void> showCheckInCode(BuildContext context, BuildChannelService svc) {
  final mine = svc.rsvp?['check_in'];
  FunnelClient.instance.track('check_in_code_viewed', buildId: svc.buildId, props: {
    'checked_in': mine is Map && '${mine['checked_in_at'] ?? ''}'.isNotEmpty,
  });
  return showEventPanel<void>(
    context: context,
    builder: (_) => _CheckInCodePage(svc: svc),
  );
}

// ══ the guest's code ════════════════════════════════════════════════════════

class _CheckInCodePage extends StatelessWidget {
  const _CheckInCodePage({required this.svc});

  final BuildChannelService svc;

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    return EventPanelPage(
      title: 'Check-in',
      // Listens, so the moment a host scans it this page says so.
      child: ListenableBuilder(
        listenable: svc,
        builder: (context, _) {
          final raw = svc.rsvp?['check_in'];
          final mine = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
          final qr = '${mine['qr'] ?? ''}';
          final code = '${mine['code'] ?? ''}';
          final at = DateTime.tryParse('${mine['checked_in_at'] ?? ''}')?.toLocal();

          if (mine['on'] != true || qr.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Text(
                "The host isn't checking people in for this event.",
                textAlign: TextAlign.center,
                style: TextStyle(color: eventPanelInk(t, house: context.house).withValues(alpha: 0.7)),
              ),
            );
          }

          return Column(
            children: [
              const SizedBox(height: 8),
              if (at != null)
                _statusPill(Icons.check_circle, "You're checked in · ${_clock(context, at)}", context.house.good)
              else
                Text(
                  'Show this at the door.',
                  style: TextStyle(fontSize: MimiType.body, color: eventPanelInk(t, house: context.house).withValues(alpha: 0.75)),
                ),
              const SizedBox(height: 18),
              // A white plate whatever the event's colours: a scanner needs
              // dark on light, and a dark theme would hand it the opposite.
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
                child: QrImageView(
                  data: qr,
                  version: QrVersions.auto,
                  size: 232,
                  backgroundColor: Colors.white,
                  gapless: true,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Or read out this code',
                style: TextStyle(fontSize: MimiType.rowLine, color: eventPanelInk(t, house: context.house).withValues(alpha: 0.6)),
              ),
              const SizedBox(height: 4),
              SelectableText(
                code,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: eventPanelInk(t, house: context.house),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'It only works for you, at this event.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: MimiType.caption, color: eventPanelInk(t, house: context.house).withValues(alpha: 0.55)),
              ),
            ],
          );
        },
      ),
    );
  }
}

Widget _statusPill(IconData icon, String text, Color color) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(child: Text(text, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: color))),
      ],
    ),
  );
}

String _clock(BuildContext context, DateTime at) => TimeOfDay.fromDateTime(at).format(context);

// ══ the host's door ═════════════════════════════════════════════════════════

enum _DoorTab { scan, list }

enum _Filter { all, here, notYet }

class CheckInDoor extends StatefulWidget {
  const CheckInDoor({super.key, required this.svc, this.cameraEnabled = true});

  final BuildChannelService svc;

  /// Off in tests, where there is no camera to open.
  final bool cameraEnabled;

  @override
  State<CheckInDoor> createState() => _CheckInDoorState();
}

class _CheckInDoorState extends State<CheckInDoor> {
  Map<String, dynamic>? _door;
  bool _loading = true;
  String? _error;
  _DoorTab _tab = _DoorTab.scan;
  _Filter _filter = _Filter.all;
  final TextEditingController _search = TextEditingController();
  final TextEditingController _typed = TextEditingController();

  /// What the last scan did — the banner under the camera.
  _Result? _result;

  /// DAYS-AND-SLOTS-PLAN §A1: the day's door the host picked, on an event
  /// that counts some days on their own. Null: the one the server says is on.
  int? _day;

  /// The days the host counts on their own, as the door last read them.
  List<Map<String, dynamic>> get _doorDays => _rows('days');

  /// The day every act records at: the door this screen shows, or none (the
  /// event's one door).
  int? get _actDay => _doorDays.isEmpty ? null : (_day ?? (_door?['day'] as num?)?.toInt());

  /// A request is out: a second read of the same code must not send twice.
  bool _busy = false;

  /// The same QR stays in front of the camera for a second or two; answer it
  /// once, and let it be scanned again only after it has left and come back.
  String? _lastRaw;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  MobileScannerController? _camera;

  // ── THE DOOR WITH NO SIGNAL (UX-AUDIT-7 H1) ────────────────────────────────
  //
  // "THE SERVER IS THE TRUTH" above is right and stays right. But check-in is
  // the one host tool whose whole job happens in one place at one time, and
  // that place is disproportionately a basement bar, a barn, a festival field
  // or a hall with 300 people on one access point. Everything else in Mimi can
  // wait a minute for a better connection; a queue at a door cannot.
  //
  // Before this the door did not degrade, it STOPPED: the list was a server
  // round trip, every scan was one, every tick was one. CHECK-IN-PLAN said a
  // host without a connection "ticks people off later from the list" – but the
  // list is a round trip too, so there was no list to tick from either.
  //
  // So: the door is kept on the device, acts queue against it, and they replay
  // the moment anything reaches the server again. The server remains the
  // truth – every reply still replaces the whole door – and this is only what
  // the host holds while it cannot be asked.
  static const String _cachePrefix = 'mimi_door_v1_';

  /// Acts taken while the server could not be reached, oldest first. Each is
  /// `{'kind': 'scan'|'member', 'arg': String, 'typed': bool}`.
  List<Map<String, dynamic>> _queued = <Map<String, dynamic>>[];

  /// The last act could not reach the server. Cleared by the next one that can.
  bool _offline = false;

  /// A replay is running: nothing else may touch the queue underneath it.
  bool _flushing = false;

  BuildChannelService get svc => widget.svc;

  String get _cacheKey => '$_cachePrefix${svc.buildId}';

  @override
  void initState() {
    super.initState();
    if (widget.cameraEnabled) {
      _camera = MobileScannerController(detectionSpeed: DetectionSpeed.normal, formats: const [BarcodeFormat.qrCode]);
    }
    svc.checkInChanged.addListener(_reload);
    // WALK (Sep 23 2026): a guest who says yes while the door is open – often
    // AT the door – is on the list and in the numbers without a check-in first.
    svc.rsvpChanged.addListener(_reload);
    // The device's copy FIRST, so a host who opens the door with no signal
    // sees last night's list instead of "The door didn't load."
    _restore().then((_) => _reload());
  }

  @override
  void dispose() {
    svc.checkInChanged.removeListener(_reload);
    svc.rsvpChanged.removeListener(_reload);
    _camera?.dispose();
    _search.dispose();
    _typed.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final door = await svc.checkInList(day: _day);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (door != null) {
        _door = door;
        _error = null;
        _offline = false;
      } else {
        // With a copy on the device this is not a failure any more – it is a
        // door that has not heard from the server yet.
        _offline = _door != null;
        if (_door == null) _error ??= svc.lastCheckInError;
      }
    });
    if (door != null) {
      await _persist();
      await _flush();
    }
  }

  void _absorb(Map<String, dynamic>? body) {
    final door = body?['check_in'];
    if (door is Map) {
      _door = Map<String, dynamic>.from(door);
      _offline = false;
      _persist();
    }
  }

  // ── what the device keeps ─────────────────────────────────────────────────

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final saved = jsonDecode(raw);
      if (saved is! Map) return;
      if (!mounted) return;
      setState(() {
        final door = saved['door'];
        if (door is Map && _door == null) _door = Map<String, dynamic>.from(door);
        final q = saved['queued'];
        if (q is List) {
          _queued = q.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        }
        if (_door != null) _loading = false;
      });
    } catch (_) {
      // A door that cannot read its cache is the door as it was before this:
      // it waits for the server. Never a crash at the front of a queue.
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, jsonEncode({'door': _door, 'queued': _queued}));
    } catch (_) {
      // Same reasoning as _restore: best effort, never in the way.
    }
  }

  // ── acting with nothing to act against ────────────────────────────────────

  /// Queue an act the server could not be told about, and show it as done.
  /// The optimistic row carries no `check_in_id`, which is what stops the host
  /// editing a party size or undoing an arrival the server has never heard of.
  void _queueAct(Map<String, dynamic> act, {String? memberKey, int party = 1}) {
    _queued = [..._queued, act];
    _offline = true;
    if (memberKey != null) _markHereLocally(memberKey, party);
    _persist();
  }

  void _markHereLocally(String key, int party) {
    final door = _door;
    if (door == null) return;

    final guests = (door['guests'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    var found = false;
    for (final g in guests) {
      if ('${g['key']}' == key && !_isHere(g)) {
        g['checked_in_at'] = DateTime.now().toUtc().toIso8601String();
        g['party'] = party;
        g['check_in_id'] = null;
        g['queued'] = true;
        found = true;
      }
    }
    if (!found) return;

    door['guests'] = guests;
    final summary = door['summary'] is Map ? Map<String, dynamic>.from(door['summary'] as Map) : <String, dynamic>{};
    summary['here'] = ((summary['here'] as num?)?.toInt() ?? 0) + party;
    summary['checked_in'] = ((summary['checked_in'] as num?)?.toInt() ?? 0) + 1;
    door['summary'] = summary;
    _door = door;
  }

  /// Everything waiting, in order, the moment anything reaches the server. One
  /// failure stops the run and leaves the rest queued – a half-replayed door
  /// that then reports success is worse than one that waits.
  Future<void> _flush() async {
    if (_flushing || _queued.isEmpty) return;
    _flushing = true;
    try {
      while (_queued.isNotEmpty) {
        final act = _queued.first;
        final body = switch ('${act['kind']}') {
          'scan' => await svc.checkInScan('${act['arg']}', typed: act['typed'] == true, day: (act['day'] as num?)?.toInt()),
          'walk_in' => await svc.checkInWalkIn(
              '${act['arg']}',
              (act['party'] as num?)?.toInt() ?? 1,
              email: '${act['email'] ?? ''}',
              day: (act['day'] as num?)?.toInt(),
            ),
          _ => await svc.checkInMember('${act['arg']}', day: (act['day'] as num?)?.toInt()),
        };
        if (body == null) break;
        if (!mounted) return;
        _queued = _queued.sublist(1);
        setState(() => _absorb(body));
      }
    } finally {
      _flushing = false;
      if (mounted) setState(() {});
      await _persist();
    }
  }

  /// Read a scanned QR or a typed code against the door this device holds.
  ///
  /// The code is an HMAC the client cannot compute, which is why each person's
  /// own code rides the host payload (`CheckIns.host_payload/1`). Typing stays
  /// as forgiving as the server's reader is: case, spaces and dashes do not
  /// matter, O reads as 0, I and L as 1.
  Map<String, dynamic>? _localMatch(String raw) {
    final wanted = _normalizeCode(raw);
    if (wanted.length < 8) return null;

    for (final g in _rows('guests')) {
      if (_normalizeCode('${g['code'] ?? ''}') == wanted) return g;
    }
    return null;
  }

  static String _normalizeCode(String raw) {
    var s = raw.trim();
    // A QR holds "checkin:<build id>:<code>"; a keyboard holds the code alone.
    final parts = s.split(':');
    if (parts.length == 3) s = parts[2];
    return s
        .toUpperCase()
        .replaceAll(RegExp(r'[\s-]'), '')
        .replaceAll('O', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');
  }

  // ── acts ──────────────────────────────────────────────────────────────────

  Future<void> _scan(String raw, {bool typed = false}) async {
    final now = DateTime.now();
    if (_busy) return;
    if (!typed && raw == _lastRaw && now.difference(_lastAt) < const Duration(seconds: 3)) return;
    _lastRaw = raw;
    _lastAt = now;

    setState(() => _busy = true);
    final day = _actDay;
    final body = await svc.checkInScan(raw, typed: typed, day: day);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (body == null) {
        // UX-AUDIT-7 H1: THE DOOR ANSWERS ANYWAY. A scan that cannot reach the
        // server used to refuse the person at the front of the queue. The code
        // is on the door this device holds, so it can still say "yes, that's
        // Ana" – and the arrival waits with the others until there is a line.
        final person = _localMatch(raw);
        if (person == null) {
          _result = _Result.error(svc.lastCheckInError ?? "That didn't go through.");
        } else {
          final already = _isHere(person);
          final party = 1 + ((person['plus_ones'] as num?)?.toInt() ?? 0);
          if (!already) {
            _queueAct({'kind': 'scan', 'arg': raw, 'typed': typed, 'day': day}, memberKey: '${person['key']}', party: party);
          }
          _result = _Result(Map<String, dynamic>.from(person), already: already);
          if (typed) _typed.clear();
        }
      } else {
        _absorb(body);
        final person = body['person'] is Map ? Map<String, dynamic>.from(body['person'] as Map) : <String, dynamic>{};
        _result = _Result(person, already: body['result'] == 'already');
        if (typed) _typed.clear();
      }
    });
    if (body != null) await _flush();
  }

  Future<void> _checkInFromList(Map<String, dynamic> person) async {
    setState(() => _busy = true);
    final day = _actDay;
    final body = await svc.checkInMember('${person['key']}', day: day);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (body == null) {
        // UX-AUDIT-7 H1: the tick stands and waits for a line, rather than
        // being lost at the one moment the host cannot try again later.
        _queueAct(
          {'kind': 'member', 'arg': '${person['key']}', 'day': day},
          memberKey: '${person['key']}',
          party: 1 + ((person['plus_ones'] as num?)?.toInt() ?? 0),
        );
      } else {
        _absorb(body);
      }
    });
    if (body != null) await _flush();
  }

  // Their chip-in, taken at the desk: marked as arrived (which takes their
  // held seat, as "It arrived" on the approvals sheet does), then in. A
  // refusal (the room filled first) is said, and they are still checked in –
  // they are standing at the door.
  Future<void> _paidThenCheckIn(Map<String, dynamic> person) async {
    setState(() => _busy = true);
    final err = await svc.rsvpPaid('${person['key']}', true);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) _toast(err);
    await _checkInFromList(person);
  }

  Future<void> _setParty(Map<String, dynamic> row, int party) async {
    final id = (row['check_in_id'] as num?)?.toInt();
    if (id == null) return;
    final body = await svc.checkInParty(id, party, day: _actDay);
    if (!mounted) return;
    setState(() {
      if (body == null) {
        _toast(svc.lastCheckInError ?? "That didn't go through.");
      } else {
        _absorb(body);
        if (_result?.person['check_in_id'] == id) _result = _result!.withParty(party);
      }
    });
  }

  Future<void> _undo(Map<String, dynamic> row) async {
    final id = (row['check_in_id'] as num?)?.toInt();
    if (id == null) return;
    final body = await svc.checkInUndo(id, day: _actDay);
    if (!mounted) return;
    setState(() {
      if (body == null) {
        _toast(svc.lastCheckInError ?? "That didn't go through.");
      } else {
        _absorb(body);
        if (_result?.person['check_in_id'] == id) _result = null;
      }
    });
  }

  Future<void> _addWalkIn() async {
    // The dialog owns its text field's controller: disposing one here, while
    // the dialog is still animating out, is a crash.
    final left = _spotsLeft;
    final entry = await showDialog<(String, int, String)>(
      context: context,
      builder: (_) => _WalkInDialog(spotsLeft: left, capacity: (_summary['capacity'] as num?)?.toInt()),
    );
    if (entry == null || entry.$1.trim().isEmpty) return;
    // WALK 2026-10-09 F09: the host may always let somebody in – this counts
    // how often a door goes past the room.
    if (left != null && entry.$2 > left) {
      FunnelClient.instance.track('walk_in_over_capacity', props: {'over': entry.$2 - (left < 0 ? 0 : left)});
    }

    final day = _actDay;
    final body = await svc.checkInWalkIn(entry.$1.trim(), entry.$2, email: entry.$3, day: day);
    if (!mounted) return;
    setState(() {
      if (body == null) {
        // UX-AUDIT-7 H1: somebody at the door who was never on the list is
        // exactly who turns up at the door, so this must survive the door
        // having no signal too. The name goes on the list here and reaches
        // the server with everything else.
        _queued = [
          ..._queued,
          {'kind': 'walk_in', 'arg': entry.$1.trim(), 'party': entry.$2, 'email': entry.$3, 'day': day},
        ];
        _offline = true;
        _addWalkInLocally(entry.$1.trim(), entry.$2);
        _persist();
      } else {
        _absorb(body);
      }
    });
    if (body != null) await _flush();
  }

  void _addWalkInLocally(String name, int party) {
    final door = _door;
    if (door == null) return;

    final rows = (door['walk_ins'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    rows.add({
      'name': name,
      'key': null,
      'check_in_id': null,
      'checked_in_at': DateTime.now().toUtc().toIso8601String(),
      'party': party,
      'queued': true,
    });
    door['walk_ins'] = rows;

    final summary = door['summary'] is Map ? Map<String, dynamic>.from(door['summary'] as Map) : <String, dynamic>{};
    summary['here'] = ((summary['here'] as num?)?.toInt() ?? 0) + party;
    summary['checked_in'] = ((summary['checked_in'] as num?)?.toInt() ?? 0) + 1;
    door['summary'] = summary;
    _door = door;
  }

  Future<void> _manage(Map<String, dynamic> row) async {
    var party = (row['party'] as num?)?.toInt() ?? 1;
    final at = DateTime.tryParse('${row['checked_in_at'] ?? ''}')?.toLocal();
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('${row['name'] ?? 'Guest'}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (at != null) Text('Checked in at ${_clock(context, at)}'),
              const SizedBox(height: 14),
              _PartyStepper(value: party, onChanged: (v) => setLocal(() => party = v)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('undo'),
              style: TextButton.styleFrom(foregroundColor: context.house.danger),
              child: const Text('Undo check-in'),
            ),
            FilledButton(onPressed: () => Navigator.of(ctx).pop('save'), child: const Text('Done')),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'undo') {
      await _undo(row);
    } else if (choice == 'save' && party != ((row['party'] as num?)?.toInt() ?? 1)) {
      await _setParty(row, party);
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  // ── reads ─────────────────────────────────────────────────────────────────

  Map<String, dynamic> get _summary =>
      _door?['summary'] is Map ? Map<String, dynamic>.from(_door!['summary'] as Map) : const {};

  List<Map<String, dynamic>> _rows(String key) => (_door?[key] as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  static bool _isHere(Map<String, dynamic> p) => '${p['checked_in_at'] ?? ''}'.isNotEmpty;

  // ── build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;

    return EventPanelPage(
      title: 'Check-in',
      scroll: false,
      child: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _door == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error ?? "The door didn't load.", textAlign: TextAlign.center),
                  ),
                )
              // WALK (Sep 23 2026): `scroll: false` skips the page's own
              // padding, so the door ran edge to edge – the numbers, the
              // camera and the code field touching the sides of the screen.
              // The page's margins, minus the bottom: the list scrolls to it.
              : Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // DAYS-AND-SLOTS-PLAN §A1: which day's door, when the
                    // host counts days on their own – each with how many
                    // came that day.
                    if (_doorDays.isNotEmpty) ...[
                      _dayPicker(),
                      const SizedBox(height: 10),
                    ],
                    _numbers(t),
                    // UX-AUDIT-7 H1: the host has to know what the server has
                    // NOT heard – a door that silently holds three arrivals is
                    // worse than one that says so.
                    if (_offline || _queued.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _offlineBanner(t),
                    ],
                    const SizedBox(height: 12),
                    // Full width, so at the largest text the labels shorten
                    // rather than push the switch off the screen.
                    MimiSwitch<_DoorTab>(
                      value: _tab,
                      expand: true,
                      segments: const [
                        MimiSegment(_DoorTab.scan, 'Scan', icon: Icons.qr_code_scanner),
                        MimiSegment(_DoorTab.list, 'Guest list', icon: Icons.list_alt),
                      ],
                      onChanged: (v) => setState(() => _tab = v),
                    ),
                    const SizedBox(height: 12),
                    Expanded(child: _tab == _DoorTab.scan ? _scanTab(t) : _listTab(t)),
                  ],
                ),
                ),
    );
  }

  Widget _dayPicker() {
    final current = _actDay;
    return SingleChildScrollView(
      key: const ValueKey('door-days'),
      scrollDirection: Axis.horizontal,
      child: MimiSwitch<int>(
        value: current ?? (_doorDays.first['n'] as num).toInt(),
        segments: [
          for (final d in _doorDays)
            MimiSegment<int>(
              (d['n'] as num).toInt(),
              (d['here'] as num?)?.toInt() == null || (d['here'] as num).toInt() == 0
                  ? '${d['label']}'
                  : '${d['label']} · ${d['here']}',
              key: ValueKey('door-day-${d['n']}'),
            ),
        ],
        onChanged: (n) {
          if (n == current) return;
          setState(() {
            _day = n;
            _result = null;
          });
          _reload();
        },
      ),
    );
  }

  // UX-AUDIT-7 H1. Says the two things that are actually true: the door is
  // working from the copy on this device, and this many arrivals are waiting
  // to reach the server. "Try now" is there because a host who has just walked
  // outside should not have to wait for the next scan to find out.
  Widget _offlineBanner(dynamic t) {
    final n = _queued.length;
    final ink = eventPanelInk(t, house: context.house);

    return EventPanelCard(
      divided: false,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      children: [
        Row(
          children: [
            Icon(Icons.cloud_off_rounded, size: 18, color: ink.withValues(alpha: 0.7)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                n == 0
                    ? "No signal – working from this device. Everything you tap is kept."
                    : n == 1
                        ? "1 waiting to sync – the door works, we'll catch up when there's signal."
                        : "$n waiting to sync – the door works, we'll catch up when there's signal.",
                key: const ValueKey('door-offline'),
                style: TextStyle(fontSize: MimiType.caption, color: ink.withValues(alpha: 0.8)),
              ),
            ),
            TextButton(
              onPressed: _flushing ? null : () => _reload(),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: Text(_flushing ? 'Syncing…' : 'Try now'),
            ),
          ],
        ),
      ],
    );
  }

  // THE NUMBERS, SIDE BY SIDE. Nothing is gated on any.
  //
  // WALK (Sep 23 2026): they read "4 here · 5 going" – walk-ins counted as
  // here and never as going, so "here" could pass "going" and neither said
  // who was still out. Now: everyone in the room, the going heads still to
  // arrive, the walk-ins (only when there are any) and the spots. All read
  // off the list this device holds, so a tick made with no signal moves them
  // too.
  static int _heads(Map<String, dynamic> p) =>
      (p['party'] as num?)?.toInt() ?? 1 + ((p['plus_ones'] as num?)?.toInt() ?? 0);

  int get _walkInHeads => _rows('walk_ins').fold<int>(0, (a, w) => a + ((w['party'] as num?)?.toInt() ?? 1));

  int get _hereHeads => _rows('guests').where(_isHere).fold<int>(0, (a, p) => a + _heads(p)) + _walkInHeads;

  // A day's own door counts the people coming THAT day, which only the
  // server knows ("Which days?"); the event's one door counts from the list.
  int get _toComeHeads => _actDay != null && _summary['to_come'] is num
      ? (_summary['to_come'] as num).toInt()
      : _rows('guests')
          .where((p) => !_isHere(p) && p['status'] == 'going')
          .fold<int>(0, (a, p) => a + 1 + ((p['plus_ones'] as num?)?.toInt() ?? 0));

  /// The spots still free – the room minus everyone in it and every going
  /// head still to come. Null when the event has no limit.
  int? get _spotsLeft {
    final capacity = (_summary['capacity'] as num?)?.toInt();
    if (capacity == null || capacity <= 0) return null;
    return capacity - _hereHeads - _toComeHeads;
  }

  Widget _numbers(dynamic t) {
    final walkIns = _walkInHeads;
    final here = _hereHeads;
    final toCome = _toComeHeads;
    final capacity = (_summary['capacity'] as num?)?.toInt();

    Widget stat(String n, String label) => Expanded(
          child: Column(
            children: [
              Text(n, style: TextStyle(fontSize: MimiType.panelTitle, fontWeight: FontWeight.w800, color: eventPanelInk(t, house: context.house))),
              Text(label, style: TextStyle(fontSize: MimiType.caption, color: eventPanelInk(t, house: context.house).withValues(alpha: 0.6))),
            ],
          ),
        );

    return EventPanelCard(
      divided: false,
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        Row(
          children: [
            stat('$here', 'here'),
            stat('$toCome', 'to come'),
            if (walkIns > 0) stat('$walkIns', walkIns == 1 ? 'walk-in' : 'walk-ins'),
            if (capacity != null && capacity > 0) stat('$capacity', 'spots'),
          ],
        ),
      ],
    );
  }

  Widget _scanTab(dynamic t) {
    return ListView(
      children: [
        if (_camera != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: 260,
              child: MobileScanner(
                controller: _camera,
                onDetect: (capture) {
                  final raw = capture.barcodes.isEmpty ? null : capture.barcodes.first.rawValue;
                  if (raw != null && raw.isNotEmpty) _scan(raw);
                },
                errorBuilder: (context, error) => Container(
                  color: Colors.black87,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied
                        ? 'Mimi needs the camera to scan codes – allow it in Settings, or type codes below.'
                        : "The camera isn't available here – type codes below, or use the guest list.",
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 12),
        if (_result != null) _banner(_result!),
        if (_result != null) const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _typed,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Or type a code',
                  hintText: 'ABCD-EFGH',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (v) => v.trim().isEmpty ? null : _scan(v, typed: true),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy ? null : () => _typed.text.trim().isEmpty ? null : _scan(_typed.text, typed: true),
              child: const Text('Check in'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _banner(_Result r) {
    if (r.error != null) {
      return _bannerCard(Icons.error_outline, r.error!, null, context.house.danger, null);
    }
    final p = r.person;
    final name = '${p['name'] ?? 'Guest'}';
    final party = (p['party'] as num?)?.toInt() ?? 1;
    final with_ = party > 1 ? ' · party of $party' : '';
    final at = DateTime.tryParse('${p['checked_in_at'] ?? ''}')?.toLocal();
    final status = p['status'] == null ? ' · not on the RSVP list' : '';

    return r.already
        ? _bannerCard(
            Icons.info_outline,
            '$name is already here',
            'Checked in${at == null ? '' : ' at ${_clock(context, at)}'}$with_',
            context.house.headsUp,
            p,
          )
        : _bannerCard(Icons.check_circle, name, 'Checked in$with_$status', context.house.good, p);
  }

  Widget _bannerCard(IconData icon, String title, String? subtitle, Color color, Map<String, dynamic>? row) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: color, fontSize: MimiType.lead)),
                if (subtitle != null) Text(subtitle, style: TextStyle(color: color, fontSize: MimiType.rowLine)),
              ],
            ),
          ),
          if (row != null && row['check_in_id'] != null)
            TextButton(
              onPressed: () => _manage(row),
              child: Text('Edit', semanticsLabel: 'Edit ${row['name'] ?? 'this check-in'}'),
            ),
        ],
      ),
    );
  }

  Widget _listTab(dynamic t) {
    final q = _search.text.trim().toLowerCase();
    bool keep(Map<String, dynamic> p) {
      if (q.isNotEmpty && !'${p['name'] ?? ''}'.toLowerCase().contains(q)) return false;
      return switch (_filter) {
        _Filter.all => true,
        _Filter.here => _isHere(p),
        _Filter.notYet => !_isHere(p),
      };
    }

    final guests = _rows('guests').where(keep).toList();
    final walkIns = _filter == _Filter.notYet ? const <Map<String, dynamic>>[] : _rows('walk_ins').where(keep).toList();

    // The search and the filters scroll WITH the list: at the largest text
    // they wrap to several rows, and held above it they pushed the list off
    // the bottom of a small screen.
    return ListView(
      children: [
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search, size: 20),
            hintText: 'Find a guest',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        // Three short answers to one question: the one switch (pattern 3,
        // UX-AUDIT-13 X2) – it was a chip each. Adding a walk-in is a link
        // under it, not a fourth thing in the row.
        MimiSwitch<_Filter>(
          value: _filter,
          expand: true,
          tokens: t,
          onChanged: (f) => setState(() => _filter = f),
          segments: const [
            MimiSegment(_Filter.all, 'Everyone'),
            MimiSegment(_Filter.here, 'Here'),
            MimiSegment(_Filter.notYet, 'Not yet'),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: eventPanelLinkStyle(t, house: context.house),
            onPressed: _addWalkIn,
            icon: const Icon(Icons.person_add_alt, size: 18),
            label: const Text('Add a walk-in'),
          ),
        ),
        const SizedBox(height: 4),
        if (guests.isEmpty && walkIns.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Text(
              q.isNotEmpty ? 'Nobody by that name.' : 'Nobody here yet.',
              textAlign: TextAlign.center,
              style: TextStyle(color: eventPanelInk(t, house: context.house).withValues(alpha: 0.6)),
            ),
          )
        else ...[
          for (final p in guests) _guestRow(t, p),
          if (walkIns.isNotEmpty) ...[
            const EventPanelSection('Walk-ins'),
            for (final p in walkIns) _guestRow(t, p, walkIn: true),
          ],
        ],
      ],
    );
  }

  Widget _guestRow(dynamic t, Map<String, dynamic> p, {bool walkIn = false}) {
    final here = _isHere(p);
    final party = (p['party'] as num?)?.toInt();
    final plus = (p['plus_ones'] as num?)?.toInt() ?? 0;
    final status = switch ('${p['status'] ?? ''}') {
      'going' => plus > 0 ? 'Going +$plus' : 'Going',
      'maybe' => plus > 0 ? 'Maybe +$plus' : 'Maybe',
      'no' => "Said they can't",
      // Walk, Journey 35: a runner going and waiting on her $35 read "No
      // answer" at the door.
      'held' => plus > 0 ? 'Going +$plus · chip-in not in yet' : 'Going · chip-in not in yet',
      'pending' => 'Waiting for you to let them in',
      _ => walkIn ? 'Walk-in' : 'No answer',
    };
    final at = DateTime.tryParse('${p['checked_in_at'] ?? ''}')?.toLocal();
    // What the door sorts by: their wave, number or size, and what they took
    // on (walk, Journey 35: no wave, bib or shirt showed at the door).
    final extra = [
      if ('${p['answers_line'] ?? ''}'.isNotEmpty) '${p['answers_line']}',
      if ('${p['took'] ?? ''}'.isNotEmpty) '${p['took']}',
    ].join(' · ');
    final base = here
        ? '$status · here since ${_clock(context, at!)}${party != null && party > 1 ? ' · party of $party' : ''}'
        : status;
    final detail = extra.isEmpty ? base : '$base\n$extra';

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        here ? Icons.check_circle : Icons.radio_button_unchecked,
        color: here ? context.house.good : eventPanelInk(t, house: context.house).withValues(alpha: 0.35),
      ),
      title: Text('${p['name'] ?? 'Guest'}', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(detail, maxLines: extra.isEmpty ? 2 : 3, overflow: TextOverflow.ellipsis),
      // WALK (Sep 23 2026): a screen reader heard "Check in" nine times down
      // the list. Each button says whose it is.
      trailing: here
          ? TextButton(
              onPressed: () => _manage(p),
              child: Text('Edit', semanticsLabel: 'Edit ${p['name'] ?? 'Guest'}'),
            )
          // Held for a chip-in that hasn't come: paid at the desk is the
          // host's "It arrived", then in (walk, Journey 35).
          : p['status'] == 'held'
              ? FilledButton.tonal(
                  onPressed: _busy ? null : () => _paidThenCheckIn(p),
                  child: Text('Paid – check in', semanticsLabel: 'Mark ${p['name'] ?? 'Guest'} paid and check them in'),
                )
              : FilledButton.tonal(
                  onPressed: _busy ? null : () => _checkInFromList(p),
                  child: Text('Check in', semanticsLabel: 'Check in ${p['name'] ?? 'Guest'}'),
                ),
      onTap: here ? () => _manage(p) : null,
    );
  }
}

class _Result {
  _Result(this.person, {this.already = false}) : error = null;
  _Result.error(this.error)
      : person = const {},
        already = false;

  final Map<String, dynamic> person;
  final bool already;
  final String? error;

  _Result withParty(int party) => _Result({...person, 'party': party}, already: already);
}

/// A walk-in's name and party, asked at the door – and, if they want the
/// photos, their email (UX-AUDIT-6 M1).
class _WalkInDialog extends StatefulWidget {
  const _WalkInDialog({this.spotsLeft, this.capacity});

  /// The spots still free when the door opened this – null with no limit.
  final int? spotsLeft;
  final int? capacity;

  @override
  State<_WalkInDialog> createState() => _WalkInDialogState();
}

class _WalkInDialogState extends State<_WalkInDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _email = TextEditingController();
  int _party = 1;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop((_name.text, _party, _email.text.trim()));

  /// Heads past the room this check-in would take it.
  int get _over {
    final left = widget.spotsLeft;
    if (left == null) return 0;
    return _party - (left < 0 ? 0 : left);
  }

  String get _overLine {
    final cap = widget.capacity ?? 0;
    final left = widget.spotsLeft ?? 0;
    if (left <= 0) return 'All $cap spots are taken – this takes it $_over over.';
    return 'Only $left ${left == 1 ? 'spot is' : 'spots are'} left – this takes it $_over over.';
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add a walk-in'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder(), isDense: true),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('walk-in-email'),
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Email (optional)',
              helperText: 'So they get the photos and the memory',
              helperMaxLines: 3,
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (_) => _done(),
          ),
          const SizedBox(height: 14),
          _PartyStepper(value: _party, onChanged: (v) => setState(() => _party = v)),
          // WALK 2026-10-09 F09: the host can always let somebody in – a
          // studio with three tables is told before it seats a fourth, not
          // after. Said, never a wall.
          if (_over > 0) ...[
            const SizedBox(height: 6),
            Text(
              _overLine,
              key: const ValueKey('walk-in-over'),
              style: TextStyle(fontSize: MimiType.caption, color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: _done, child: const Text('Check in')),
      ],
    );
  }
}

/// How many arrived on one check-in: the guest and whoever came with them.
class _PartyStepper extends StatelessWidget {
  const _PartyStepper({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Expanded(child: Text('How many came')),
        IconButton(
          tooltip: 'Fewer',
          onPressed: value > 1 ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(width: 28, child: Text('$value', textAlign: TextAlign.center, style: const TextStyle(fontSize: MimiType.section, fontWeight: FontWeight.w700))),
        IconButton(
          tooltip: 'More',
          onPressed: value < 11 ? () => onChanged(value + 1) : null,
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}
