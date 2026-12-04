// lib/widgets/time_shape_flows.dart
//
// TIME-SHAPE-PLAN §3 — CHANGING WHAT KIND OF EVENT IT IS, BY HAND.
//
// A group changes what it is doing in a few natural ways, and each has one
// honest meaning. A one-day event that becomes a REGULAR THING stays the same
// event with the same people and one memory that grows. A series is EXTENDED
// or ENDED. A goal gains or moves its deadline. Anything else is a different
// occasion, and the honest move is a copy – "Run it again" – carrying the new
// shape, so the first one's memory stays what it was.
//
// THE SERVER DECIDES WHICH IS WHICH (`shape_options`), and says the words
// (`preview_fact_change`). This file never classifies a move itself: it reads
// the classification, asks the host with the server's own confirm, writes
// through `apply_fact_change`, and then runs the same after-save moments every
// other save runs – move the plan, tell everyone. Settings' When page, the
// NextUp editor and Ask Mimi's cards on the desk all come through here, so
// the doors cannot describe the same act differently.

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'cadence_picker.dart';
import 'link_keep_sheet.dart';
import 'plan_move_prompt.dart';
import 'event_panel.dart';
import 'stale_words_prompt.dart';
import 'run_it_again_sheet.dart';
import 'setup_facts_block.dart' show confirmVoteRemoval;
import 'mimi_star.dart';
import 'mimi_ui.dart';

/// The three time shapes, in the order a host reads them.
///
/// Two have left the platform, for one reason applied twice.
///
/// `ongoing` went with AFTER-PLAN (Sep 17 2026): a page with no terminus never
/// reaches the `after` phase, so it never has an afterlife, which is half of
/// what an event is. A standing page with a rhythm is `recurring`.
///
/// `goal` went with UX-AUDIT-9 (Sep 20 2026), and the `drive` archetype with
/// it. The same test, one notch stricter: an occasion is a place and a time
/// people are at together, and a deadline is not that — nobody is anywhere at
/// 11:59pm on the 30th. A fundraiser is a dated event whose outcome is an
/// amount, which is what one attached to an occasion has always been.
const kTimeShapes = <String>['dated', 'recurring', 'tbd'];

/// What `shape_options` said about this event.
class ShapeOptions {
  const ShapeOptions({
    required this.shape,
    required this.fresh,
    required this.over,
    required this.retro,
    required this.moves,
    required this.cadences,
  });

  /// The event's current shape ("" when it has none).
  final String shape;

  /// Nobody told, nobody but the host answered, no round closed: any shape is
  /// still free.
  final bool fresh;

  /// The event has had its day (a past one-day event, a finished series).
  final bool over;

  /// Added as a past event – its date stays editable.
  final bool retro;

  /// shape → same | in_place | fresh | group | clone.
  final Map<String, String> moves;

  /// `[{cadence, label, phrase}]` – the rhythms that keep the event's own day
  /// as one of its meetings. Empty when the event has no single day.
  final List<Map<String, dynamic>> cadences;

  static ShapeOptions? from(Map<String, dynamic>? m) {
    if (m == null || m['moves'] is! Map) return null;
    final rawCadences = m['cadences'] is List
        ? m['cadences'] as List
        : const [];
    return ShapeOptions(
      shape: '${m['shape'] ?? ''}',
      fresh: m['fresh'] == true,
      over: m['over'] == true,
      retro: m['retro'] == true,
      moves: {
        for (final e in (m['moves'] as Map).entries) '${e.key}': '${e.value}',
      },
      cadences: [
        for (final c in rawCadences)
          if (c is Map && c['cadence'] is String) Map<String, dynamic>.from(c),
      ],
    );
  }

  /// Unknown shapes are copies: the one answer that never rewrites a memory.
  String move(String to) => moves[to] ?? 'clone';

  /// A one-day event whose day has passed, not added as a past event. Its
  /// date is what the memory is about, so it does not move: the date control
  /// offers "Run it again" and "Make it repeat" instead.
  bool get dayPassed => shape == 'dated' && over && !retro;

  /// Moves Settings makes on THIS event through `apply_fact_change`. "The
  /// group picks" is its own switch (`set_group_picks`) and is never here.
  bool changesInPlace(String to) =>
      to != 'tbd' && (move(to) == 'in_place' || move(to) == 'fresh');

  /// Moves that are a new occasion – offered as "Run it again as …".
  bool isCopy(String to) => move(to) == 'clone';
}

/// The shape as the Settings row names it.
String shapeTitle(String shape) => switch (shape) {
  'dated' => 'One day',
  'recurring' => 'A regular thing',
  'tbd' => 'The group picks the day',
  _ => 'Not set yet',
};

IconData shapeIcon(String shape) => switch (shape) {
  'dated' => Icons.event_outlined,
  'recurring' => Icons.event_repeat_outlined,
  'tbd' => Icons.how_to_vote_outlined,
  _ => Icons.event_outlined,
};

/// The label of a move that changes this event.
///
/// Every shape is named. The fallthrough used to read "Make it always on",
/// which was the `ongoing` label doing double duty as the default; with that
/// shape gone the default has nothing to stand for, so it says nothing
/// specific rather than mislabelling a shape nobody taught it.
String changeShapeLabel(String to) => switch (to) {
  'dated' => 'Make it one day',
  'recurring' => 'Make it repeat',
  'tbd' => 'Let the group pick the day',
  _ => 'Change what kind it is',
};

/// The label of a move that makes a copy.
String copyShapeLabel(String to) => switch (to) {
  'dated' => 'Run it again on a new day',
  'recurring' => 'Run it again as a regular thing',
  _ => 'Run it again, day to be picked',
};

String isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// "Saturday, Sep 12" from an ISO day; the input back when it isn't one.
String longDay(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  const days = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
}

Future<DateTime?> pickShapeDay(BuildContext context, {required String help}) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return showDatePicker(
    context: context,
    initialDate: today.add(const Duration(days: 7)),
    firstDate: today,
    lastDate: today.add(const Duration(days: 365 * 3)),
    helpText: help,
  );
}

/// ANNOUNCE-PLAN §1 — THE CONFIRM AT THE POINT OF CHANGE.
///
/// The host authored the change; they did not author the telling, and those
/// are different acts – editing a field is private, and this is a push and
/// an email to everyone invited. So it is asked, not assumed. But it is
/// asked HERE, on the save that caused it, with Send as the default and the
/// words already written, because that is where the host's attention already
/// is. A proposal waiting on a desk hours later is a second errand, and the
/// guest turning up at the old address is what that costs.
///
/// "Not now" is not a dismissal: the desk row picks it up, and anything that
/// does reach the guests clears both. Settings' saves and the shape changes
/// here share it.
Future<void> askToTellEveryone(
  BuildContext context,
  BuildChannelService svc,
) async {
  final pending = svc.pendingAnnounce;
  svc.clearPendingAnnounce();
  if (pending == null || !context.mounted) return;

  final count = pending['count'] is int ? pending['count'] as int : 0;
  if (count <= 0) return;

  final messenger = ScaffoldMessenger.of(context);

  // HANDED TO MIMI (Sep 17 2026): the host gave her the change notice, so
  // this save does not ask – it says when she will send it. She waits for the
  // edits to settle, so three tweaks to the time are one message.
  if (pending['auto'] == true) {
    final mins = pending['auto_minutes'] is int ? pending['auto_minutes'] as int : 10;
    messenger.showSnackBar(
      SnackBar(content: Text('Mimi will tell everyone in about $mins minutes, once you stop editing.')),
    );
    return;
  }
  final words = TextEditingController(text: '${pending['draft'] ?? ''}');

  final send = await showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: const Text('Blast everyone?'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              // A round's day arriving is news, not a change (walk, Journey 16).
              pending['first_day'] == true
                  ? "${pending['line'] ?? '$count people'} haven't heard the day yet."
                  : '${pending['line'] ?? '$count people'} still have the old details.',
              style: const TextStyle(fontSize: MimiType.rowLine, color: Colors.black87),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: words,
              maxLines: 4,
              minLines: 2,
              style: const TextStyle(fontSize: MimiType.body),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'It goes out in your name, and their calendars correct themselves either way.',
              style: TextStyle(fontSize: MimiType.caption, color: Colors.black54),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dctx).pop(true),
          child: const Text('Send'),
        ),
      ],
    ),
  );

  if (!context.mounted) return;

  if (send != true) {
    messenger.showSnackBarCapped(
      const SnackBar(
        content: Text(
          "Saved. Mimi will keep it on your desk until they're told.",
        ),
      ),
      mimi: MimiPose.calm,
    );
    return;
  }

  try {
    await svc.managerAct('announce_send', {'message': words.text.trim()});
    if (!context.mounted) return;
    messenger.showSnackBarCapped(
      const SnackBar(content: Text('Sent – everyone has the new details.')),
    );
  } catch (e) {
    if (!context.mounted) return;
    messenger.showSnackBarCapped(
      SnackBar(content: Text('$e'), backgroundColor: Colors.red),
    );
  }
}

/// Change this event's shape to [to] – one of the moves [options] allows in
/// place. Collects what the new shape needs (a rhythm, a day), confirms with
/// the server's words, writes, and runs the after-save moments. True when the
/// event changed.
Future<bool> changeShapeFlow(
  BuildContext context,
  BuildChannelService svc,
  ShapeOptions options,
  String to,
) async {
  final Map<String, dynamic> shape;
  switch (to) {
    case 'recurring':
      final pick = await showDialog<({String cadence, String? endsOn})>(
        context: context,
        builder: (_) => RepeatPickerDialog(
          cadences: options.cadences,
          askEnd: true,
          title: 'Make it repeat',
        ),
      );
      if (pick == null) return false;
      shape = {
        'to': 'recurring',
        'cadence': pick.cadence,
        if (pick.endsOn != null) 'ends_on': pick.endsOn,
      };
    case 'dated':
      final day = await pickShapeDay(context, help: 'It happens on');
      if (day == null) return false;
      shape = {'to': 'dated', 'date': isoDay(day)};
    default:
      return false;
  }
  if (!context.mounted) return false;
  return applyFactChangeFlow(context, svc, {'shape': shape});
}

/// One fact change the host did not type into a form: check it, show the
/// server's confirm, write it, then the after-save moments. True when it was
/// written.
Future<bool> applyFactChangeFlow(
  BuildContext context,
  BuildChannelService svc,
  Map<String, dynamic> change, {
  String door = 'settings',
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final preview = await svc.previewFactChange(change, door: door);
  if (!context.mounted) return false;

  if (preview['ok'] != true) {
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text('${preview['message'] ?? "Couldn't check that change."}'),
      ),
    );
    return false;
  }

  final confirm = preview['confirm'] is Map
      ? Map<String, dynamic>.from(preview['confirm'] as Map)
      : const <String, dynamic>{};
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => FactChangeConfirmDialog(confirm: confirm),
  );
  if (ok != true || !context.mounted) return false;

  final result = await svc.applyFactChange(
    change,
    confirmVoteRemoval: (kind, votes) =>
        confirmVoteRemoval(context, kind, votes),
    door: door,
  );
  if (!context.mounted) return result['ok'] == true;

  if (result['ok'] != true) {
    // `declined`: the host kept the vote, so nothing changed and there is
    // nothing to say.
    if (result['code'] != 'declined') {
      messenger.showSnackBarCapped(
        SnackBar(
          content: Text('${result['message'] ?? "Couldn't change that."}'),
          backgroundColor: Colors.red,
        ),
      );
    }
    return false;
  }

  await afterFactChange(context, svc, result, door: door);
  return true;
}

/// What a written change leaves for the host: the day that became round 1,
/// the rebuild under way, then who came by the link (when the change made it
/// invite-only), the plan and the telling – in that order, the same order
/// Settings' own save runs them. Who stays on the event is settled before
/// anybody is told anything. [door] is the door the change came through
/// (settings | next_up | ask_mimi | edit_box), for the keep-them telemetry.
Future<void> afterFactChange(
  BuildContext context,
  BuildChannelService svc,
  Map<String, dynamic> result, {
  String door = 'settings',
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final closed = result['round_closed'];
  final notes = <String>[
    if (closed is String && closed.isNotEmpty)
      '${longDay(closed)} is now the first round.',
    if (result['rebuilding'] == true)
      'Mimi is updating the event to match – it takes a minute.',
  ];
  messenger.showSnackBarCapped(
    SnackBar(content: Text(notes.isEmpty ? 'Saved' : notes.join(' '))),
  );

  // THE SWITCH IS A DECISION, WHICHEVER DOOR THREW IT: the same "N people
  // came by the link – keep them?" the People sheet asks.
  final cameByLink = linkParticipantsIn(result);
  if (cameByLink > 0) {
    await showLinkKeepSheet(
      context,
      svc,
      count: cameByLink,
      door: door == 'next_up' ? 'settings' : door,
    );
    if (!context.mounted) return;
  }

  await askToMovePlan(context, svc);
  if (!context.mounted) return;
  await askToUpdateWords(context, svc);
  if (!context.mounted) return;
  if (svc.pendingAnnounce != null) await askToTellEveryone(context, svc);
}

/// RUN IT AGAIN, optionally as a different kind of event. [shape] null is the
/// plain copy (the server's carry rule). A shape collects what it needs first
/// – the new day, the rhythm – then the one shared question, who comes along.
/// [close] runs once the copy exists (Settings leaves altogether); [onBusy]
/// brackets the write. True when a copy was made.
Future<bool> runItAgainFlow(
  BuildContext context,
  BuildChannelService svc, {
  String? shape,
  ShapeOptions? options,
  VoidCallback? close,
  ValueChanged<bool>? onBusy,
  String door = 'settings',
}) async {
  String? param;
  String? line;
  switch (shape) {
    case 'dated':
      final day = await pickShapeDay(context, help: 'The new one is on');
      if (day == null) return false;
      param = isoDay(day);
      line = 'on ${longDay(param)}';
    case 'recurring':
      final pick = await showDialog<({String cadence, String? endsOn})>(
        context: context,
        builder: (_) => RepeatPickerDialog(
          cadences: options?.cadences ?? const [],
          askEnd: false,
          title: 'How often?',
        ),
      );
      if (pick == null) return false;
      param = pick.cadence;
      for (final c in options?.cadences ?? const <Map<String, dynamic>>[]) {
        if (c['cadence'] == param && c['phrase'] is String) {
          line = c['phrase'] as String;
        }
      }
    case 'tbd':
      // The copy is still deciding the same thing this one decided: a night
      // for a series, a day otherwise.
      final from = options?.shape ?? svc.build?['lifecycle']?.toString();
      param = from == 'recurring' ? 'recurring' : null;
  }
  if (!context.mounted) return false;

  final pick = await showRunItAgainSheet(
    context,
    svc,
    shape: shape,
    shapeLine: line,
  );
  if (pick == null || !context.mounted) return false;

  final messenger = ScaffoldMessenger.of(context);
  onBusy?.call(true);
  final reply = await svc.forkEvent(
    people: pick.people,
    waitlist: pick.waitlist,
    stock: pick.stock,
    lots: pick.lots,
    lifecycle: shape,
    lifecycleParam: param,
    door: door,
  );
  onBusy?.call(false);

  final copy = reply?['build'];
  if (copy is! Map) {
    messenger.showSnackBarCapped(
      const SnackBar(content: Text("Couldn't copy the event.")),
    );
    return false;
  }

  close?.call();
  final title = copy['title']?.toString() ?? 'your event';
  final invited = reply?['invited'] is int ? reply!['invited'] as int : 0;
  // Held until the copy has a day (walk, Journeys 14–15): nobody is asked
  // to a dinner with no date.
  final waiting = reply?['waiting'] is int ? reply!['waiting'] as int : 0;
  final who = waiting > 0
      ? (waiting == 1
          ? ' 1 person is invited when you set the date.'
          : ' $waiting people are invited when you set the date.')
      : invited == 0
      ? ''
      : invited == 1
      ? ' 1 invitation sent.'
      : ' $invited invitations sent.';
  final where = switch (shape) {
    null => ', ready to set a date.',
    'tbd' => ', ready for everyone to pick the day.',
    _ => '.',
  };
  messenger.showSnackBarCapped(
    SnackBar(content: Text('Copied – "$title" is on your home$where$who')),
  );
  return true;
}

/// The server's confirm for a change: `{title, body, ok, lines}`, each line
/// `{label, from, to}`.
class FactChangeConfirmDialog extends StatelessWidget {
  const FactChangeConfirmDialog({super.key, required this.confirm});

  final Map<String, dynamic> confirm;

  @override
  Widget build(BuildContext context) {
    final body = confirm['body']?.toString();
    final lines = [
      for (final l
          in (confirm['lines'] is List ? confirm['lines'] as List : const []))
        if (l is Map) l,
    ];

    return AlertDialog(
      title: Text(confirm['title']?.toString() ?? 'Change the event?'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (body != null && body.isNotEmpty)
              Text(body, style: const TextStyle(fontSize: MimiType.body, height: 1.35)),
            for (final l in lines) ...[
              const SizedBox(height: 8),
              Text(
                '${l['label']}: ${l['from']} → ${l['to']}',
                style: const TextStyle(fontSize: MimiType.rowLine, color: Colors.black54),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirm['ok']?.toString() ?? 'Change it'),
        ),
      ],
    );
  }
}

/// How often it repeats, and (for this event, not a copy) until when. The
/// rhythms come from the server when the event has a day to keep; otherwise
/// the full cadence picker.
class RepeatPickerDialog extends StatefulWidget {
  const RepeatPickerDialog({
    super.key,
    required this.cadences,
    required this.askEnd,
    required this.title,
  });

  final List<Map<String, dynamic>> cadences;
  final bool askEnd;
  final String title;

  @override
  State<RepeatPickerDialog> createState() => _RepeatPickerDialogState();
}

class _RepeatPickerDialogState extends State<RepeatPickerDialog> {
  late String? _cadence = widget.cadences.isEmpty
      ? null
      : widget.cadences.first['cadence'] as String;
  DateTime? _end;

  Future<void> _pickEnd() async {
    final picked = await pickShapeDay(
      context,
      help: 'The last one is on or before',
    );
    if (picked == null || !mounted) return;
    setState(() => _end = picked);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // HOW OFTEN: the server's rhythms as the one choice control
              // (pattern 3, UX-AUDIT-13 X2) – two or three short ones are the
              // switch, longer ones a value row that opens the list. It was a
              // chip each.
              if (widget.cadences.isNotEmpty)
                EventPanelChoice<String>(
                  platform: true,
                  question: 'How often',
                  value: _cadence,
                  options: [
                    for (final c in widget.cadences)
                      PanelOption('${c['cadence']}', '${c['label'] ?? c['cadence']}', key: ValueKey('repeat-${c['cadence']}')),
                  ],
                  onChanged: (v) => setState(() => _cadence = v),
                )
              else
                CadencePicker(
                  value: _cadence,
                  compact: true,
                  onChanged: (v) => setState(() => _cadence = v),
                ),
              // THE LAST ONE: a value row that opens the day, with its ✕ to
              // take it back to "keeps going" (pattern 3) – it was two
              // action chips.
              if (widget.askEnd) ...[
                const SizedBox(height: 14),
                EventPanelCard(
                  platform: true,
                  children: [
                    EventPanelRow(
                      key: const ValueKey('repeat-last-one'),
                      platform: true,
                      icon: Icons.event_busy_outlined,
                      title: _end == null ? 'Last one · Keeps going' : 'Last one · ${longDay(isoDay(_end!))}',
                      subtitle: _end == null
                          ? 'It runs until you call it off – give it a last day if the series has an end in sight.'
                          : 'The last one is on or before this day.',
                      onTap: _pickEnd,
                      trailing: _end == null
                          ? null
                          : EventPanelCircleButton(
                              icon: Icons.close,
                              tooltip: 'Keep going',
                              size: 30,
                              onPressed: () => setState(() => _end = null),
                            ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _cadence == null || _cadence!.isEmpty
              ? null
              : () => Navigator.of(context).pop((
                  cadence: _cadence!,
                  endsOn: _end == null ? null : isoDay(_end!),
                )),
          child: const Text('Next'),
        ),
      ],
    );
  }
}
