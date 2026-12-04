// lib/widgets/make_it_yours/panel_fixes.dart
//
// THE FIXES in Make it yours (owner, Sep 26 2026; ONE-PANEL-PLAN §2) – the
// page changes Mimi found, as their own row on the panel's first screen
// whenever there are any, not only on a new event's first open.
//
// The desk's own rows (`deskPageFixes`), so a fix answered here and a desk
// row an hour later can never disagree. A fix WAITS FOR SAVE like everything
// in the panel (the save rule): it shows on the event at once, and closing
// without saving throws it away with the rest – after which the desk asks
// again. "Leave it" (the row's ✕, as on the desk) is an answer, and puts the
// row down on the desk too.
//
// THE MAP ASKS WHERE FIRST. "Hide the map?" treats the symptom; the question
// is where it is. A fix that stands in for the address (`asks: "address"`)
// offers the address first – the Where editor, held for Save like every
// detail – and hiding the map as the answer for an event with none.
//
// What the host did with each fix lives in [PanelFixesMemory], which the
// panel owns: the page comes and goes, the answers stay while the panel is
// open. (Moved here from the Make it yours dock, which this panel replaced.)

import 'dart:async';

import 'package:flutter/material.dart';

import '../../renderer/design_tokens.dart';
import '../../services/build_channel_service.dart';
import '../../services/funnel_client.dart';
import '../../services/user_channel_service.dart';
import '../../snackbar_ext.dart';
import '../event_details_sheet.dart' show EventSettingsSection, showEventSettingsSection;
import '../event_panel.dart';
import '../host_desk_sheet.dart' show deskPageFixes;
import '../setup_facts_block.dart' show FactEdit;
import '../mimi_ui.dart';
import '../house_palette.dart';

/// What the host did with each fix while the panel is open.
class PanelFixesMemory extends ChangeNotifier {
  /// Every fix seen, by id, in the desk's order.
  final Map<String, Map<String, dynamic>> rows = {};

  /// `staged`, `kept` or `address`.
  final Map<String, String> state = {};

  /// What a staged fix replaced, for its Undo.
  final Map<String, dynamic> was = {};

  String? busy;

  /// Answers given (for the panel's close telemetry).
  int answered = 0;

  /// The fixes to show: the desk's, plus any answered here (a kept one leaves
  /// the desk, and the panel still says what became of it).
  List<Map<String, dynamic>> fixes(Map<String, dynamic>? desk) {
    final onDesk = <String>{};
    for (final r in deskPageFixes(desk)) {
      final id = '${r['id']}';
      onDesk.add(id);
      rows[id] = r;
    }
    return [
      for (final e in rows.entries)
        if (onDesk.contains(e.key) || state.containsKey(e.key)) e.value,
    ];
  }

  /// The fixes nobody has answered yet – the Fixes row's count.
  int open(Map<String, dynamic>? desk) => fixes(desk).where((r) => !state.containsKey('${r['id']}')).length;

  void touch() => notifyListeners();
}

class PanelFixes extends StatelessWidget {
  const PanelFixes({
    super.key,
    required this.svc,
    required this.tokens,
    required this.memory,
    required this.facts,
    this.onEditFact,
    this.places,
  });

  final BuildChannelService svc;
  final DesignTokens tokens;
  final PanelFixesMemory memory;

  /// The details' own table, for the Where editor the map fix opens.
  final List<Map<String, dynamic>> facts;

  /// The details' write (held for Save). Null: the map fix offers only Hide.
  final Future<void> Function(String key, FactEdit edit)? onEditFact;

  /// The host's saved places, first in the Where editor.
  final UserChannelService? places;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([svc, memory]),
      builder: (context, _) {
        final rows = memory.fixes(svc.desk);
        if (rows.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Nothing to fix – Mimi tells you here when she spots something.',
              style: TextStyle(fontSize: MimiType.body, color: tokens.textMuted),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                'Small changes Mimi spotted – tap one and it shows on your event. Guests see it once you save.',
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: tokens.textMuted),
              ),
            ),
            EventPanelCard(
              indent: 0,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              children: [for (final r in rows) _FixRow(parent: this, row: r)],
            ),
          ],
        );
      },
    );
  }
}

class _FixRow extends StatelessWidget {
  const _FixRow({required this.parent, required this.row});

  final PanelFixes parent;
  final Map<String, dynamic> row;

  BuildChannelService get svc => parent.svc;
  PanelFixesMemory get memory => parent.memory;
  DesignTokens get t => parent.tokens;

  Map<String, dynamic> get _action =>
      row['action'] is Map ? Map<String, dynamic>.from(row['action'] as Map) : const <String, dynamic>{};

  String get _id => '${row['id']}';

  void _track(String answer) => FunnelClient.instance.track('make_it_yours_fix', buildId: svc.buildId, props: {
        'prop': '${_action['prop'] ?? ''}',
        'answer': answer,
      });

  Future<void> _stage(BuildContext context) async {
    final a = _action;
    final messenger = ScaffoldMessenger.maybeOf(context);
    memory
      ..busy = _id
      ..touch();
    try {
      await svc.managerShape(
        nid: '${a['nid'] ?? ''}',
        prop: '${a['prop'] ?? ''}',
        value: a['value'],
        stage: true,
        door: 'make_it_yours',
      );
      memory.state[_id] = 'staged';
      memory.was[_id] = svc.lastTidyWas;
      memory.answered++;
      _track('staged');
    } catch (e) {
      messenger?.showSnackBarCapped(SnackBar(content: Text('$e')));
    } finally {
      memory
        ..busy = null
        ..touch();
    }
  }

  Future<void> _undo(BuildContext context) async {
    final a = _action;
    final messenger = ScaffoldMessenger.maybeOf(context);
    memory
      ..busy = _id
      ..touch();
    try {
      await svc.managerShape(
        nid: '${a['nid'] ?? ''}',
        prop: '${a['prop'] ?? ''}',
        value: a['value'],
        was: memory.was[_id],
        undo: true,
        stage: true,
        door: 'make_it_yours',
      );
      memory.state.remove(_id);
      memory.was.remove(_id);
      memory.answered--;
      _track('undone');
    } catch (e) {
      messenger?.showSnackBarCapped(SnackBar(content: Text('$e')));
    } finally {
      memory
        ..busy = null
        ..touch();
    }
  }

  /// "Leave it": the desk's own Not now, so the row does not come back there.
  Future<void> _keep(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    memory
      ..busy = _id
      ..touch();
    final err = await svc.dismissConcern(_id, severity: '${row['severity'] ?? 'attention'}');
    memory.busy = null;
    if (err != null) {
      memory.touch();
      messenger?.showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }
    memory.state[_id] = 'kept';
    memory.answered++;
    memory.touch();
    _track('kept');
    // The desk read is also what the home's count and the bell's "needs you"
    // are written from, so the fix stops being counted there too.
    unawaited(svc.hostDesk());
  }

  /// The address, through Settings' Where page – the one Where editor
  /// (pattern 8): held for Save like every detail, and the page beside the
  /// panel shows the map with it at once. The fix counts as answered when
  /// the event comes back with a street it did not have.
  Future<void> _address(BuildContext context) async {
    if (parent.onEditFact == null) return;
    bool hasStreet() {
      final facts = svc.stagedSetupFacts ?? parent.facts;
      final a = facts.where((f) => f['key'] == 'address');
      if (a.isNotEmpty) return a.first['value'] != null;
      final loc = svc.eventDetails['location'];
      return loc is Map && '${loc['address'] ?? ''}'.trim().isNotEmpty;
    }

    final before = hasStreet();
    memory
      ..busy = _id
      ..touch();
    try {
      await showEventSettingsSection(context, svc, EventSettingsSection.where, places: parent.places);
      if (before || !hasStreet()) return;
      memory.state[_id] = 'address';
      memory.answered++;
      _track('address');
    } finally {
      memory
        ..busy = null
        ..touch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _action;
    final state = memory.state[_id];
    final busy = memory.busy == _id;
    final address = a['asks'] == 'address';
    final title = address && state != 'staged' ? 'Where is it?' : '${row['title'] ?? ''}';
    final detail = switch (state) {
      'staged' => 'Done – it shows on your event now, and guests see it once you save.',
      'kept' => 'Left as it is.',
      'address' => 'Address added – the map shows guests the way once you save.',
      _ => address
          ? 'Add the address and the map shows guests the way. No address? Hide the map instead.'
          : '${row['detail'] ?? ''}',
    };

    final buttons = <Widget>[
      if (state == null && address) ...[
        FilledButton(
          style: eventPanelPillStyle(t, compact: true, house: context.house),
          onPressed: busy || parent.onEditFact == null ? null : () => _address(context),
          child: const Text('Add the address'),
        ),
        TextButton(
          style: eventPanelLinkStyle(t, compact: true, house: context.house),
          onPressed: busy ? null : () => _stage(context),
          child: const Text('Hide the map'),
        ),
      ] else if (state == null)
        FilledButton(
          style: eventPanelPillStyle(t, compact: true, house: context.house),
          onPressed: busy ? null : () => _stage(context),
          child: Text('${row['label'] ?? 'Do it'}'),
        )
      else if (state == 'staged')
        TextButton(
          style: eventPanelLinkStyle(t, compact: true, house: context.house),
          onPressed: busy ? null : () => _undo(context),
          child: const Text('Undo'),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                state != null ? Icons.check_circle_outline : (address ? Icons.place_outlined : Icons.tune),
                size: 18,
                color: t.textMuted,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: t.text)),
                if (detail.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(detail, style: TextStyle(fontSize: MimiType.rowLine, height: 1.3, color: t.textMuted)),
                  ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else if (buttons.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  OverflowBar(spacing: 6, overflowSpacing: 4, children: buttons),
                ],
              ],
            ),
          ),
          // LEAVE IT is the ✕ the desk's own row wears (pattern 6, UX-AUDIT-13
          // X5): one fix, drawn one way on both surfaces. It was a text link
          // here beside the desk's ✕.
          if (state == null)
            EventPanelCircleButton(
              key: ValueKey('fix-leave-$_id'),
              tokens: t,
              icon: Icons.close,
              size: 30,
              tooltip: 'Leave it',
              onPressed: busy ? null : () => _keep(context),
            ),
        ],
      ),
    );
  }
}
