// lib/widgets/run_it_again_sheet.dart
//
// RUN IT AGAIN — the one question before a copy is made: who comes along?
//
// Two doors reach `Reuse.fork` — Settings' "Run it again" and the desk's last
// word, "Do it again" — and both open THIS page, so they cannot ask different
// questions about the same act. One page, one decision, then create.
//
// UX-AUDIT-6 H1/H2: the people still WAITING for a spot can come along too –
// the keenest people the event had, and the only ones Mimi's words promised a
// next one – and the page says, in plain words, what the copy keeps and what
// starts fresh (the server's own list, `carries`), so nothing is a surprise.
//
// The three answers are OFFERED, never pushed: nothing is picked until the
// host picks it. Carried people are INVITED to the copy through the normal
// invite path; nobody is made a member by this. Each answer shows its count
// and the rule behind it, both from the server (`fork_people`), so "4 came"
// always says what "came" means on this event.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// What the host picked: who comes along, whether the waitlist does too,
/// on a shop that knows what it started with whether the copy starts full
/// again ("full", the default) or keeps what was left ("left"), and on an
/// auction whether the unsold lots come along ("unsold", the default) or the
/// copy starts with none ("none").
typedef RunItAgainPick = ({String people, bool waitlist, String stock, String lots});

/// Ask who comes along. Returns the pick, or null when the host backs out. [title], [body] and [ok] are the server's confirm words when
/// a desk row carries them; Settings passes none and gets the same defaults.
///
/// TIME-SHAPE-PLAN §3: [shape] is the time shape the COPY will take when it is
/// a different kind of event from this one ("run it again as a regular
/// thing"), and [shapeLine] what the caller already picked for it ("every
/// Saturday", "on Saturday, Oct 3"). The caller collects both and passes them
/// to `forkEvent`; this page only says what the copy will be.
Future<RunItAgainPick?> showRunItAgainSheet(
  BuildContext context,
  BuildChannelService svc, {
  String? title,
  String? body,
  String? ok,
  DesignTokens? tokens,
  String? shape,
  String? shapeLine,
}) {
  return showEventPanel<RunItAgainPick>(
    context: context,
    tokens: tokens,
    builder: (_) => _RunItAgainPage(
      svc: svc,
      title: title,
      body: body,
      ok: ok,
      shape: shape,
      shapeLine: shapeLine,
    ),
  );
}

class _RunItAgainPage extends StatefulWidget {
  const _RunItAgainPage({
    required this.svc,
    this.title,
    this.body,
    this.ok,
    this.shape,
    this.shapeLine,
  });

  final BuildChannelService svc;
  final String? title;
  final String? body;
  final String? ok;
  final String? shape;
  final String? shapeLine;

  /// The page's title when the copy is a different kind of event.
  String get shapeTitle => switch (shape) {
        'dated' => 'Run it again on a new day?',
        'recurring' => 'Run it again as a regular thing?',
        'tbd' => 'Run it again, day to be picked?',
        _ => 'Run it again?',
      };

  /// What the copy will be, in a sentence.
  String get shapeBody {
    final what = switch (shape) {
      'dated' => 'a one-day event',
      'recurring' => 'a regular thing',
      'tbd' => 'an event where everyone picks the day',
      _ => null,
    };
    if (what == null) {
      return 'Makes a fresh copy on your home – the same page, its words and details – no answers yet, and the people you bring are invited once it has a date. This event is left exactly as it is.';
    }
    final line = (shapeLine ?? '').trim();
    return 'Makes a fresh copy on your home as $what${line.isEmpty ? '' : ' – $line'}: the same page, its words and details – no answers yet, and the people you bring are invited once it has a date. This event and its memories are left exactly as they are.';
  }

  @override
  State<_RunItAgainPage> createState() => _RunItAgainPageState();
}

class _RunItAgainPageState extends State<_RunItAgainPage> {
  Map<String, dynamic>? _options;
  bool _loading = true;
  String? _choice;
  bool _waitlist = false;

  // The host's option on a shop (Oct 10 2026): start full again, or keep
  // what was left.
  String _stock = 'full';

  // The host's option on an auction (Oct 11 2026): bring the unsold lots,
  // or start with none. Sold lots never come along.
  String _lots = 'unsold';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final options = await widget.svc.forkPeople();
    if (!mounted) return;
    setState(() {
      _options = options;
      _loading = false;
    });
  }

  Map<String, dynamic> _option(String key) {
    final o = _options?[key];
    return o is Map ? Map<String, dynamic>.from(o) : const {};
  }

  int _count(String key) {
    final n = _option(key)['count'];
    return n is int ? n : 0;
  }

  /// Unread counts (a failed read) leave every answer open: the server still
  /// decides who is invited, and a copy with nobody on it is always possible.
  bool _enabled(String key) {
    if (key == 'none' || _options == null) return true;
    return _option(key)['available'] != false && _count(key) > 0;
  }

  String _title(String key) {
    final known = _options != null;
    final n = _count(key);
    switch (key) {
      case 'came':
        return known
            ? (n == 1 ? '1 person who came' : '$n people who came')
            : 'The people who came';
      case 'yes':
        return known
            ? (n == 1 ? '1 person who said yes' : '$n people who said yes')
            : 'Everyone who said yes';
      case 'ordered':
        return known
            ? (n == 1 ? '1 person who ordered' : '$n people who ordered')
            : 'The people who ordered';
      default:
        return 'Nobody';
    }
  }

  String? _subtitle(String key) {
    final o = _option(key);
    final rule = (o['rule'] ?? '').toString();
    final missing = o['unreachable'] is int ? o['unreachable'] as int : 0;
    final gap = missing == 0
        ? ''
        : missing == 1
        ? ' 1 more has no address to invite.'
        : ' $missing more have no address to invite.';
    final line = '$rule$gap'.trim();
    return line.isEmpty ? null : line;
  }

  /// The server's own list of what the copy keeps and what starts fresh.
  List<String> _carry(String key) {
    final c = _options?['carries'];
    final v = c is Map ? c[key] : null;
    return v is List ? v.map((e) => '$e').toList() : const [];
  }

  @override
  Widget build(BuildContext context) {
    final t =
        EventPanelScope.maybeOf(context)?.tokens ??
        DesignTokens.fallback(Theme.of(context).brightness);
    final waiting = _count('waitlist');
    final kept = _carry('kept');
    final reset = _carry('reset');

    Widget row(String key, IconData icon) {
      final on = _choice == key;
      final enabled = _enabled(key);
      return Opacity(
        opacity: enabled ? 1 : 0.5,
        child: Semantics(
          selected: on,
          button: true,
          child: EventPanelRow(
            icon: icon,
            title: _title(key),
            subtitle: _subtitle(key),
            onTap: enabled ? () => setState(() => _choice = key) : null,
            trailing: Icon(
              on ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              size: 22,
              color: on ? eventPanelInk(t, house: context.house) : t.textFaint,
            ),
          ),
        ),
      );
    }

    return EventPanelPage(
      title: widget.title ?? widget.shapeTitle,
      footer: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _choice == null
                      ? 'Pick who comes along.'
                      : 'Anyone you bring gets an invitation to accept.',
                  style: TextStyle(
                    fontSize: MimiType.rowLine,
                    height: 1.3,
                    color: t.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                style: eventPanelPrimaryStyle(t, house: context.house),
                onPressed: _choice == null
                    ? null
                    : () => EventPanel.popper(context)((people: _choice!, waitlist: _waitlist && waiting > 0, stock: _stock, lots: _lots)),
                child: Text(widget.ok ?? 'Make a copy'),
              ),
            ],
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.body ?? widget.shapeBody,
            style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t.text),
          ),
          const SizedBox(height: 6),
          const EventPanelSection('Who comes along?'),
          EventPanelCard(
            children: [
              // WALKS-37-40-PLAN §4: on a shop the people are its buyers –
              // "who came" means nothing at a bake sale. "Said yes" stays
              // only where somebody did.
              if (_option('ordered')['available'] == true) ...[
                row('ordered', Icons.shopping_bag_outlined),
                if (_count('yes') > 0) row('yes', Icons.check_circle_outline),
              ] else ...[
                row('came', Icons.celebration_outlined),
                row('yes', Icons.check_circle_outline),
              ],
              row('none', Icons.person_outline),
            ],
          ),
          // UX-AUDIT-6 H1: on top of whichever answer – only when somebody
          // is actually waiting.
          if (waiting > 0) ...[
            const SizedBox(height: 10),
            EventPanelCard(
              children: [
                Semantics(
                  toggled: _waitlist,
                  child: EventPanelRow(
                    icon: Icons.hourglass_empty,
                    title: waiting == 1 ? 'And the 1 person who waited' : 'And the $waiting people who waited',
                    subtitle: _subtitle('waitlist'),
                    onTap: () => setState(() => _waitlist = !_waitlist),
                    trailing: MimiToggle(
                      value: _waitlist,
                      onChanged: (v) => setState(() => _waitlist = v),
                      tokens: t,
                    ),
                  ),
                ),
              ],
            ),
          ],
          // A shop whose things remember what they started with: the copy
          // starts full again, or keeps what was left.
          if (_option('restock')['available'] == true) ...[
            const SizedBox(height: 6),
            const EventPanelSection('What\u2019s for sale'),
            EventPanelChoice<String>(
              question: 'What\u2019s for sale',
              options: const [
                PanelOption('full', 'Start full again', meaning: 'Everything back at what it started with.'),
                PanelOption('left', 'Keep what\u2019s left', meaning: 'Each thing at what was left of it.'),
              ],
              value: _stock,
              onChanged: (v) => setState(() => _stock = v),
            ),
          ],
          // An auction with lots still unsold: they come along as posted,
          // or the copy starts with none.
          if (_option('lots')['available'] == true) ...[
            const SizedBox(height: 6),
            const EventPanelSection('The lots'),
            EventPanelChoice<String>(
              question: 'The lots',
              options: [
                PanelOption(
                  'unsold',
                  'Bring the unsold',
                  meaning: _count('lots') == 1
                      ? 'The 1 lot nobody won, open again with no bids. Sold lots stay behind.'
                      : 'The ${_count('lots')} lots nobody won, open again with no bids. Sold lots stay behind.',
                ),
                const PanelOption('none', 'Start with none', meaning: 'Post new lots on the copy.'),
              ],
              value: _lots,
              onChanged: (v) => setState(() => _lots = v),
            ),
          ],
          if (kept.isNotEmpty) ...[
            const SizedBox(height: 6),
            const EventPanelSection('What comes along'),
            for (final line in kept) _carryLine(t, Icons.check, line),
            for (final line in reset) _carryLine(t, Icons.refresh, line),
          ],
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(minHeight: 2),
            ),
        ],
      ),
    );
  }

  Widget _carryLine(DesignTokens t, IconData icon, String line) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 16, color: t.textMuted),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(line, style: TextStyle(fontSize: MimiType.body, height: 1.35, color: t.text)),
            ),
          ],
        ),
      );
}
