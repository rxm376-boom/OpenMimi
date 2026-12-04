// ONE DECISION, WHEREVER THE HOST IS (ASSISTANT-BLUEPRINT §3.6, Sep 21 2026).
//
// A notification about something Mimi needs from the host opens straight to
// that one thing – a popup over the event, not the desk (owner ruling: no
// buttons on the notification itself; the tap is the door). Two kinds:
//
//   * a QUEUED SEND (`intent`): Mimi is about to send something on a job the
//     host handed her. The popup shows it as Coming up does – when, the exact
//     words, to whom – with Send now, Edit and Stop this once.
//   * a NEEDS-YOU ROW (`concern`): something Mimi got ready and is asking
//     about. The popup is that row – its words and Send, or the question and
//     the host's answer.
//
// The send itself is shared with the desk (`sendDeskRow`), so a row sent from
// the popup and the same row sent from the desk are one act.

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_star.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

// ── the shared row send ─────────────────────────────────────────────────────

Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// Does this Needs-you row send words in one tap? A heads-up (`blast`) or a
/// chat post with its draft, or a send verb carrying its text.
bool deskRowSendable(Map<String, dynamic> row) {
  final words = '${row['words'] ?? ''}'.trim();
  if (words.isEmpty) return false;
  final a = _map(row['action']);
  return switch ('${a['kind'] ?? ''}') {
    'blast' || 'chat' => true,
    'act' => const {'send_blast', 'post_chat'}.contains('${a['verb'] ?? ''}'),
    _ => false,
  };
}

/// Is this row a guest's question the host answers in their own words?
bool deskRowQuestion(Map<String, dynamic> row) {
  final a = _map(row['action']);
  return a['kind'] == 'act' && const {'reply_private', 'answer_question'}.contains('${a['verb'] ?? ''}');
}

/// The question itself (the server sends it in the args), else the row's
/// sentence about it.
String deskRowQuestionText(Map<String, dynamic> row) {
  final q = '${_map(_map(row['action'])['args'])['question'] ?? ''}'.trim();
  return q.isNotEmpty ? q : '${row['detail'] ?? row['title'] ?? ''}';
}

/// WHAT "SAVE AS AN ANSWER" WILL DO, said as it is (WALK-LOG journey 3).
/// Every door promised "Mimi answers this herself next time", and that holds
/// only for a question asked in the open while the questions job is on
/// Handle it. A private reply is always the host's to send (Mimi has the
/// words ready), and under Ask me a question on the event comes back ready
/// rather than answered. [where] is "private", "page" or "chat".
String saveAnswerPromise(Map<String, dynamic>? desk, {required String where}) {
  if (where == 'private') return "next time someone asks, it's ready for you to send";
  final jobs = desk?['jobs'] is List ? desk!['jobs'] as List : const [];
  final handled = jobs.any((j) => j is Map && j['id'] == 'watch:questions' && j['position'] == 'handle');
  if (handled) return 'Mimi answers this herself next time';
  return where == 'chat'
      ? "Mimi answers with it once Questions guests asked is on Handle it"
      : "next time, it's ready for you to send";
}

/// WHAT PUTTING A ROW DOWN DOES, said as it is (WALK-LOG journey 3). A
/// suggestion is put down at info and can never get worse, so it does not
/// come back; a problem comes back if it grows. [label] is the × button's.
bool deskRowSuggestion(Map<String, dynamic> row) =>
    row['family'] == 'shape' || row['severity'] == 'info';

String deskPutDownLine(Map<String, dynamic> row) => deskRowSuggestion(row)
    ? "Won't suggest this again."
    : 'Put down – Mimi will bring it back if it gets worse.';

String deskPutDownLabel(Map<String, dynamic> row) => deskRowSuggestion(row) ? 'Not now' : 'Put down';

/// Who asked it, for "Answer Sam".
String? deskRowAsker(Map<String, dynamic> row) {
  final n = '${_map(_map(row['action'])['args'])['name'] ?? ''}'.trim();
  return n.isEmpty ? null : n;
}

/// Send one Needs-you row with [text] (its words, or the host's rewrite).
/// Returns the server's reply (`summary`, `next`), or throws a sentence.
///
/// A chat row with a draft is the HOST posting in their own chat, as it
/// always was; everything else is the row's own verb through `manager_act`,
/// which records the act as spent so Mimi does not queue it again.
Future<Map<String, dynamic>> sendDeskRow(
  BuildChannelService svc,
  Map<String, dynamic> row,
  String text, {
  String door = 'desk',
  bool edited = false,
  Map<String, String>? saveAnswer,
}) async {
  final a = _map(row['action']);
  final kind = '${a['kind'] ?? ''}';
  final words = text.trim();
  if (words.isEmpty) throw 'Write something first.';

  if (kind == 'chat') {
    final err = await svc.sendMessage(words);
    if (err != null) throw err;
    return {'summary': 'Posted to the chat.'};
  }

  final String verb;
  final Map<String, dynamic> args;
  if (kind == 'blast') {
    verb = 'send_blast';
    args = {
      'text': words,
      'audience': '${a['audience'] ?? 'everyone'}',
      if (a['voice'] == 'mimi') 'written_by': 'mimi',
    };
  } else {
    verb = '${a['verb'] ?? ''}';
    args = {..._map(a['args']), 'text': words};
  }
  if (verb.isEmpty) throw "That can't be sent from here.";

  return svc.managerActFull(
    verb,
    args,
    concern: row['id']?.toString(),
    family: row['family']?.toString(),
    door: door,
    edited: edited,
    saveAnswer: saveAnswer,
  );
}

// ── when, in the host's words ───────────────────────────────────────────────

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today", "Tomorrow", "Yesterday", a weekday within the week either side,
/// else "Mon, Oct 5". [t] is shown in the device's own time.
String deskDayLabel(DateTime t, {DateTime? now}) {
  final l = t.toLocal();
  final n = (now ?? DateTime.now()).toLocal();
  final days = DateTime(l.year, l.month, l.day).difference(DateTime(n.year, n.month, n.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Tomorrow';
  if (days == -1) return 'Yesterday';
  if (days.abs() < 7) return _weekdays[l.weekday - 1];
  return '${_wd[l.weekday - 1]}, ${_months[l.month - 1]} ${l.day}';
}

/// A LIST'S DAY – the group label over a day's rows on the desk and on the
/// Rundown alike (owner, Sep 28 2026: one way to write a day on both):
/// "Today", "Tomorrow", "Yesterday", else "Mon 5 Oct" ("Fri 1 Jan 2027" in
/// another year).
String listDayLabel(DateTime t, {DateTime? now}) {
  final l = t.toLocal();
  final n = (now ?? DateTime.now()).toLocal();
  final days = DateTime(l.year, l.month, l.day).difference(DateTime(n.year, n.month, n.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Tomorrow';
  if (days == -1) return 'Yesterday';
  final year = l.year == n.year ? '' : ' ${l.year}';
  return '${_wd[l.weekday - 1]} ${l.day} ${_months[l.month - 1]}$year';
}

/// A LIST'S TIME, first on a row's muted line on both lists: "9 AM",
/// "6:30 PM".
String listClock(DateTime t) {
  final l = t.toLocal();
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  final m = l.minute == 0 ? '' : ':${l.minute.toString().padLeft(2, '0')}';
  return '$h$m ${l.hour < 12 ? 'AM' : 'PM'}';
}

/// "5:00 PM", "10:05 AM", "Noon", "Midnight".
String deskClock(DateTime t) {
  final l = t.toLocal();
  if (l.minute == 0 && l.hour == 12) return 'Noon';
  if (l.minute == 0 && l.hour == 0) return 'Midnight';
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  return '$h:${l.minute.toString().padLeft(2, '0')} ${l.hour < 12 ? 'AM' : 'PM'}';
}

/// "today at 5:00 PM", "tomorrow at Noon", "Sunday at 10:00 AM".
String deskWhen(DateTime t) {
  final day = deskDayLabel(t);
  final d = (day == 'Today' || day == 'Tomorrow') ? day.toLowerCase() : day;
  return '$d at ${deskClock(t)}';
}

// ── the popup ───────────────────────────────────────────────────────────────

/// Open the one decision a notification is about, over the event. [intent] is
/// a queued send's id; [concern] a Needs-you row's id. [onOpenDesk] takes the
/// host to the desk when they would rather see everything.
Future<void> showMimiDecision(
  BuildContext context,
  BuildChannelService svc, {
  String? intent,
  String? concern,
  DesignTokens? tokens,
  VoidCallback? onOpenDesk,
}) async {
  if ((intent ?? '').isEmpty && (concern ?? '').isEmpty) return;
  FunnelClient.instance.track('decision_opened', buildId: svc.buildId, props: {'kind': (intent ?? '').isNotEmpty ? 'intent' : 'concern'});
  final messenger = ScaffoldMessenger.maybeOf(context);
  final t = tokens ?? EventPanel.ambientTokens;
  final said = await showAdaptiveSheet<String>(
    context: context,
    maxWidth: 440,
    maxHeight: 640,
    backgroundColor: t?.surface,
    builder: (ctx) => MimiDecisionCard(svc: svc, intent: intent, concern: concern, tokens: t),
  );
  if (said == 'desk') {
    onOpenDesk?.call();
  } else if (said != null && said.isNotEmpty) {
    messenger?.showSnackBarCapped(SnackBar(content: Text(said)));
  }
}

/// The popup's body. Pops with the line to show after (a snackbar), or
/// `'desk'` for "Open the desk", or nothing.
class MimiDecisionCard extends StatefulWidget {
  const MimiDecisionCard({super.key, required this.svc, this.intent, this.concern, this.tokens});

  final BuildChannelService svc;
  final String? intent;
  final String? concern;
  final DesignTokens? tokens;

  @override
  State<MimiDecisionCard> createState() => _MimiDecisionCardState();
}

class _MimiDecisionCardState extends State<MimiDecisionCard> {
  bool _loading = true;
  String? _gone;
  Map<String, dynamic>? _line; // a queued send
  Map<String, dynamic>? _row; // a Needs-you row
  bool _editing = false;
  bool _busy = false;
  bool _save = true;
  final _text = TextEditingController();

  DesignTokens? get _t => widget.tokens;
  Color get _body => _t?.textStrong ?? context.house.text;
  Color get _muted => _t?.textMuted ?? context.house.muted;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      if ((widget.intent ?? '').isNotEmpty) {
        final line = await widget.svc.mimiDecision(widget.intent!);
        if (!mounted) return;
        setState(() {
          if (line['gone'] == true) {
            _gone = line['state'] == 'sent'
                ? 'That went already – it\'s under Done on the desk.'
                : line['state'] == 'stopped'
                    ? 'You stopped that one – it won\'t go.'
                    : "That's already been dealt with.";
          } else {
            _line = line;
            _text.text = '${line['words'] ?? ''}';
          }
          _loading = false;
        });
        return;
      }
      final desk = await widget.svc.hostDesk();
      if (!mounted) return;
      // How it went sits under Done (`wrap`), not in Needs you – its alert
      // still opens it here.
      final needs = [
        if (desk?['needs'] is List) ...desk!['needs'] as List,
        if (desk?['wrap'] is List) ...desk!['wrap'] as List,
      ];
      final hit = needs.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).where((r) => '${r['id']}' == widget.concern);
      setState(() {
        if (hit.isEmpty) {
          _gone = "That's already been dealt with.";
        } else {
          _row = hit.first;
          _text.text = '${_row!['words'] ?? ''}';
          // A saved answer is saved already (see the desk's answer page).
          _save = _text.text.trim().isEmpty;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _gone = plainError(e);
        _loading = false;
      });
    }
  }

  Future<void> _run(Future<String?> Function() call) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? done;
    try {
      done = await call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(SnackBar(content: Text('$e')));
      return;
    }
    if (!mounted) return;
    FunnelClient.instance.track('decision_answered', buildId: widget.svc.buildId, props: {'door': 'decision', 'answer': done ?? ''});
    Navigator.of(context).pop(done);
  }

  // A queued send: the line's own controls, by what the server says it can do.
  Future<String?> _intentOp(String op) async {
    final key = '${_line!['key']}';
    final err = await widget.svc.mimiIntent(op, key, words: op == 'edit' ? _text.text.trim() : null);
    if (err != null) throw err;
    return switch (op) {
      'stop' => "Stopped – it won't go this time.",
      'send_now' => 'Sent.',
      'edit' => 'Saved – it goes with your words.',
      _ => 'Done.',
    };
  }

  Future<String?> _sendRow() async {
    final row = _row!;
    final question = deskRowQuestion(row);
    final reply = await sendDeskRow(
      widget.svc,
      row,
      _text.text,
      door: 'decision',
      edited: _text.text.trim() != '${row['words'] ?? ''}'.trim(),
      saveAnswer: question && _save ? {'q': deskRowQuestionText(row), 'a': _text.text.trim()} : null,
    );
    return reply['summary']?.toString() ?? 'Done.';
  }

  Future<String?> _notNow() async {
    final row = _row!;
    if (row['family'] == null) return null;
    final err = await widget.svc.dismissConcern('${row['id']}', severity: '${row['severity'] ?? 'attention'}');
    if (err != null) throw err;
    return deskPutDownLine(row);
  }

  Widget _wordsBox(String text) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: eventPanelCardColor(_t, house: context.house),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: eventPanelHairline(_t, house: context.house)),
        ),
        child: Text('“$text”', style: TextStyle(fontSize: MimiType.body, height: 1.4, color: _body)),
      );

  Widget _field({String? hint}) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(
          controller: _text,
          autofocus: true,
          minLines: 3,
          maxLines: 7,
          textCapitalization: TextCapitalization.sentences,
          style: TextStyle(fontSize: MimiType.body, height: 1.4, color: _body),
          decoration: InputDecoration(
            hintText: hint,
            filled: true,
            fillColor: eventPanelCardColor(_t, house: context.house),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );

  /// The one main action filled, the rest quiet links beside it (pattern 7,
  /// UX-AUDIT-13) – the same rule the desk's line page keeps. With no main
  /// action the first is the pill.
  Widget _buttons(List<(String, VoidCallback?, bool)> buttons) {
    final main = buttons.indexWhere((b) => b.$3);
    final lead = main >= 0 ? main : 0;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (var i = 0; i < buttons.length; i++)
            if (i == lead)
              FilledButton(
                style: main >= 0 ? eventPanelPrimaryStyle(_t, house: context.house) : eventPanelPillStyle(_t, house: context.house),
                onPressed: _busy ? null : buttons[i].$2,
                child: Text(buttons[i].$1),
              ),
          for (var i = 0; i < buttons.length; i++)
            if (i != lead)
              TextButton(
                style: eventPanelLinkStyle(_t, house: context.house),
                onPressed: _busy ? null : buttons[i].$2,
                child: Text(buttons[i].$1),
              ),
        ],
      ),
    );
  }

  List<Widget> _intentBody() {
    final l = _line!;
    final can = (l['can'] is List ? l['can'] as List : const []).map((e) => '$e').toSet();
    final at = DateTime.tryParse('${l['at'] ?? ''}');
    final words = '${l['words'] ?? ''}'.trim();
    return [
      Text(
        'Mimi will send: ${l['title'] ?? 'a message'}',
        style: roleStyle(TextRole.section, tokens: _t, color: _body, house: context.house).copyWith(height: 1.25),
      ),
      if (at != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('Goes ${deskWhen(at)}, unless you stop it', style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
        ),
      if (_editing) _field() else if (words.isNotEmpty) _wordsBox(words),
      if ('${l['audience'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('To ${l['audience']}', style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
        ),
      if (_editing)
        _buttons([
          ('Save', () => _run(() => _intentOp('edit')), true),
          ('Cancel', () => setState(() => _editing = false), false),
        ])
      else
        _buttons([
          if (can.contains('send_now')) ('Send now', () => _run(() => _intentOp('send_now')), true),
          if (can.contains('edit')) ('Edit', () => setState(() => _editing = true), false),
          if (can.contains('stop')) ('Stop this once', () => _run(() => _intentOp('stop')), !can.contains('send_now')),
        ]),
    ];
  }

  List<Widget> _rowBody() {
    final r = _row!;
    if (deskRowQuestion(r)) {
      final who = deskRowAsker(r);
      return [
        Text(
          r['action'] is Map && (r['action'] as Map)['verb'] == 'reply_private'
              ? '${who ?? 'A guest'} asked you${switch ('${_map(_map(r['action'])['args'])['via']}') {
                  'rsvp_note' => ', with their RSVP',
                  'email_reply' => ', replying to your email',
                  _ => '',
                }}'
              : 'A question on your event',
          style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
        ),
        _wordsBox(deskRowQuestionText(r)),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text('Your answer', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body)),
        ),
        _field(hint: 'Write your answer'),
        // A yes/no setting: a switch on its row (pattern 3) – it was a
        // leading checkbox.
        const SizedBox(height: 10),
        EventPanelCard(
          tokens: _t,
          indent: 0,
          children: [
            EventPanelSwitchRow(
              key: const ValueKey('decision-save-answer'),
              tokens: _t,
              title: 'Save as an answer',
              subtitle: saveAnswerPromise(widget.svc.desk, where: _map(r['action'])['verb'] == 'reply_private' ? 'private' : 'page'),
              value: _save,
              onChanged: (v) => setState(() => _save = v),
            ),
          ],
        ),
        _buttons([
          (who == null ? 'Answer' : 'Answer $who', () => _run(_sendRow), true),
          if (r['family'] != null) ('Not now', () => _run(_notNow), false),
        ]),
      ];
    }
    final sendable = deskRowSendable(r);
    return [
      Text('${r['title'] ?? ''}', style: roleStyle(TextRole.section, tokens: _t, color: _body, house: context.house).copyWith(height: 1.25)),
      if (!sendable && '${r['detail'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${r['detail']}', style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.35)),
        ),
      if (sendable) ...[
        if (_editing) _field() else _wordsBox('${r['words']}'),
        if ('${r['to'] ?? ''}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('To ${r['to']}', style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
          ),
        _buttons([
          ('Send', () => _run(_sendRow), true),
          if (!_editing) ('Edit', () => setState(() => _editing = true), false),
          if (r['family'] != null) ('Not now', () => _run(_notNow), false),
        ]),
      ] else if (_oneTap(r))
        _buttons([
          ('${r['label'] ?? 'Do it'}', () => _run(_doRow), true),
          if (r['family'] != null) ('Not now', () => _run(_notNow), false),
        ])
      else
        _buttons([('Open the desk', () => Navigator.of(context).pop('desk'), true)]),
    ];
  }

  /// A row whose own button is one tap here too: hiding a section Mimi says
  /// the event does not need, or a platform act with nothing to choose and no
  /// confirm. Anything that asks (a confirm, who comes along, words to write,
  /// the owner's alone for a co-host) goes to the desk, where it is drawn.
  bool _oneTap(Map<String, dynamic> r) {
    final a = r['action'] is Map ? Map<String, dynamic>.from(r['action'] as Map) : const <String, dynamic>{};
    return switch ('${a['kind'] ?? ''}') {
      // The map's row asks where first (owner, Oct 1 2026) – that is drawn on
      // the desk, so it goes there rather than hiding in one tap.
      'tidy' => widget.svc.isHost && '${a['nid'] ?? ''}'.isNotEmpty && a['asks'] != 'address',
      'act' => '${a['verb'] ?? ''}'.isNotEmpty &&
          a['confirm'] == null &&
          !(a['owner_only'] == true && !widget.svc.isOwner) &&
          !const {'send_blast', 'post_chat', 'reply_private', 'answer_question'}.contains('${a['verb']}'),
      _ => false,
    };
  }

  /// The row's own button already is "Open the desk" – a row that asks
  /// something only the desk draws. The foot's link would say it twice.
  bool get _bodyOpensDesk {
    final r = _row;
    return r != null && !deskRowQuestion(r) && !deskRowSendable(r) && !_oneTap(r);
  }

  Future<String?> _doRow() async {
    final r = _row!;
    final a = Map<String, dynamic>.from(r['action'] as Map);
    if (a['kind'] == 'tidy') {
      // Waits for Save, like every host's change to the page (the save rule).
      final summary = await widget.svc.managerShape(nid: '${a['nid']}', prop: '${a['prop'] ?? ''}', value: a['value'], stage: true, door: 'decision');
      return widget.svc.lastWriteWaiting ? '$summary – waiting in your edits, guests see it once you save' : summary;
    }
    final reply = await widget.svc.managerActFull(
      '${a['verb']}',
      a['args'] is Map ? Map<String, dynamic>.from(a['args'] as Map) : <String, dynamic>{},
      concern: r['id']?.toString(),
      family: r['family']?.toString(),
      door: 'decision',
    );
    return reply['summary']?.toString() ?? 'Done.';
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.svc.appTitle ?? 'Your event';
    final when = '${widget.svc.desk?['subtitle'] ?? ''}'.trim();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: roleStyle(TextRole.section, tokens: _t, color: _body, house: context.house)),
          if (when.isNotEmpty) Text(when, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
          Divider(height: 22, color: eventPanelHairline(_t, house: context.house)),
          Row(
            children: [
              const MimiStar(pose: MimiPose.headsUp, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Mimi · $title',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (_gone != null)
            Text(_gone!, style: TextStyle(fontSize: MimiType.lead, height: 1.4, color: _body))
          else if (_line != null)
            ..._intentBody()
          else if (_row != null)
            ..._rowBody(),
          const SizedBox(height: 6),
          if (!_bodyOpensDesk)
            Center(
              child: TextButton(
                style: eventPanelLinkStyle(_t, house: context.house),
                onPressed: () => Navigator.of(context).pop('desk'),
                child: const Text('Open the desk'),
              ),
            ),
        ],
      ),
    );
  }
}
