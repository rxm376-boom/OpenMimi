import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// ASKS-PLAN §1 — the host's own questions, edited by hand.
///
/// The builder can write `asks` and Mimi can propose one, but the host is the
/// person who actually knows what they need to know before the day, and a
/// question is the sort of thing you think of at 11pm ("wait — shirt sizes").
/// So it is editable without a regeneration, in the same sheet as every other
/// prop on the block.
///
/// This dialog is PURE: it edits a local copy and returns it. The caller
/// writes it through the ordinary `set_style` path, so the platform's
/// normalizer is still the thing that decides what is askable — a key this
/// editor lets slip is dropped server-side rather than stored broken.
///
/// Returns the new list, or null when the host backed out.
Future<List<Map<String, dynamic>>?> showAsksEditor(
  BuildContext context,
  DesignTokens tok,
  List<Map<String, dynamic>> current, {
  int maxQuestions = 12,
}) {
  // THE EVENT PANEL, in the event's colours (UX-AUDIT-13): inside an event
  // every second layer is the panel, and everything wears the event. It was a
  // house-coloured dialog. The tokens are handed IN rather than read from the
  // tree: the panel is built under the navigator's overlay, outside the
  // renderer's TokenScope.
  return showEventPanel<List<Map<String, dynamic>>>(
    context: context,
    tokens: tok,
    barrierLabel: 'What you ask guests',
    builder: (_) => _AsksEditor(tok: tok, initial: current, maxQuestions: maxQuestions),
  );
}

const _kinds = <String, String>{
  'choice': 'Pick one',
  'yes_no': 'Yes or no',
  'number': 'A number',
  'text': 'Free text',
};

class _AsksEditor extends StatefulWidget {
  final DesignTokens tok;
  final List<Map<String, dynamic>> initial;
  final int maxQuestions;

  const _AsksEditor({required this.tok, required this.initial, required this.maxQuestions});

  @override
  State<_AsksEditor> createState() => _AsksEditorState();
}

class _AsksEditorState extends State<_AsksEditor> {
  late List<Map<String, dynamic>> _draft;

  // A text field keeps its own words once drawn, so every row is keyed by
  // WHAT it is, never by where it stands: a question moved up or removed, or
  // an option removed from the middle, takes its words with it. Keyed by
  // position, the fields kept the old words in the old places while the saved
  // list moved on – and typing then wrote into the wrong question.
  final _optionKeys = Expando<List<Key>>();

  List<Key> _optionKeysFor(Map<String, dynamic> question, int count) {
    final keys = _optionKeys[question] ??= <Key>[];
    while (keys.length < count) {
      keys.add(UniqueKey());
    }
    if (keys.length > count) keys.removeRange(count, keys.length);
    return keys;
  }

  @override
  void initState() {
    super.initState();
    _draft = widget.initial.map((q) => Map<String, dynamic>.from(q)).toList();
  }

  /// The server wants a stable snake_case key and the host should never have
  /// to think about one, so it is derived from the label — with a numeric
  /// suffix if that collides. Once a question has been asked its key is
  /// FROZEN (renaming it would orphan every answer already given), which is
  /// why the key is only ever minted for a brand-new row.
  String _keyFor(String label, {String? except}) {
    var base = label
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (base.isEmpty || !RegExp(r'^[a-z]').hasMatch(base)) base = 'q_$base';
    base = base.length > 32 ? base.substring(0, 32) : base;

    final taken = _draft.map((q) => '${q['key']}').where((k) => k != except).toSet();
    if (!taken.contains(base)) return base;
    for (var i = 2; i < 20; i++) {
      if (!taken.contains('${base}_$i')) return '${base}_$i';
    }
    return '${base}_x';
  }

  void _add() {
    setState(() {
      _draft.add({
        'key': _keyFor('question ${_draft.length + 1}'),
        'label': '',
        'kind': 'text',
        'required': false,
      });
    });
  }

  void _move(int from, int to) {
    if (to < 0 || to >= _draft.length) return;
    setState(() {
      final row = _draft.removeAt(from);
      _draft.insert(to, row);
    });
  }

  /// A question with no label is not a question. Everything else the server
  /// will normalize, so this only stops the two things it would silently drop.
  bool get _valid => _draft.every((q) {
        final label = '${q['label'] ?? ''}'.trim();
        if (label.isEmpty) return false;
        if ('${q['kind']}' != 'choice') return true;
        final options = q['options'] is List ? (q['options'] as List) : const [];
        return options.where((o) => '$o'.trim().isNotEmpty).toSet().length >= 2;
      });

  List<Map<String, dynamic>> get _clean => _draft
      .map((q) => <String, dynamic>{
            'key': q['key'],
            'label': '${q['label'] ?? ''}'.trim(),
            'kind': q['kind'],
            if (q['required'] == true && '${q['answered_by']}' != 'host') 'required': true,
            if (q['hidden'] == true) 'hidden': true,
            // WALKS-37-40-PLAN §2: every person in the party answers it.
            if (q['each'] == true && '${q['answered_by']}' != 'host') 'each': true,
            if ('${q['answered_by']}' == 'host') 'answered_by': 'host',
            if ('${q['answered_by']}' == 'host' && q['private'] == true) 'private': true,
            if (q['show_tally'] == true && '${q['kind']}' != 'text')
              'show_tally': true,
            if ('${q['kind']}' == 'choice')
              'options': (q['options'] is List ? q['options'] as List : const [])
                  .map((o) => '$o'.trim())
                  .where((o) => o.isNotEmpty)
                  .toList(),
          })
      .toList();

  @override
  Widget build(BuildContext context) {
    final tok = EventPanelScope.maybeOf(context)?.tokens ?? widget.tok;

    return EventPanelPage(
      title: 'What you ask guests',
      // The one main action, across the foot; closing is Cancel.
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: FilledButton(
          key: const ValueKey('asks-save'),
          style: eventPanelPrimaryStyle(tok, house: context.house),
          onPressed: _valid ? () => EventPanel.popper(context)(_clean) : null,
          child: const Text('Save'),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Asked once, in the RSVP. Only you see the answers. '
            'Keep it short – every question is one more thing between a guest and yes.',
            style: roleStyle(TextRole.body, tokens: tok, color: tok.textMuted, house: context.house),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _draft.length; i++) ...[
            KeyedSubtree(key: ObjectKey(_draft[i]), child: _questionCard(tok, i)),
            const SizedBox(height: 12),
          ],
          // Past six the host's own call (Oct 10 2026), said once.
          if (_draft.length >= 6 && _draft.length < widget.maxQuestions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Past six, fewer guests finish answering.',
                style: roleStyle(TextRole.caption, tokens: tok, color: tok.textMuted, house: context.house),
              ),
            ),
          if (_draft.length < widget.maxQuestions)
            EventPanelCard(
              children: [
                EventPanelRow.add(
                  key: const ValueKey('asks-add'),
                  title: 'Add a question',
                  onTap: _add,
                ),
              ],
            )
          else
            Text(
              '${widget.maxQuestions} is the limit.',
              style: roleStyle(TextRole.caption, tokens: tok, color: tok.textMuted, house: context.house),
            ),
        ],
      ),
    );
  }

  /// ONE CARD PER QUESTION: its words, what kind of answer (a value row –
  /// four answers, so it opens the list; it was a chip each), its choices,
  /// and its two yes/nos as switches on the right of their words (they were
  /// switches on the LEFT).
  // WALKS-37-40-PLAN §2: "each" – a main course for Joe as well as Marta,
  // a start wave for every runner in a family.
  static const _whoLabels = <String, String>{
    'guest': 'They do',
    'each': 'Everyone coming – a +1 answers too',
    'host': 'I do – each guest sees theirs',
    'host_private': 'I do – only hosts see it',
  };

  static String _who(Map<String, dynamic> q) {
    if ('${q['answered_by']}' != 'host') return q['each'] == true ? 'each' : 'guest';
    return q['private'] == true ? 'host_private' : 'host';
  }

  Widget _questionCard(DesignTokens tok, int index) {
    final question = _draft[index];
    final kind = '${question['kind'] ?? 'text'}';
    final asked = '${question['label'] ?? ''}'.trim().isNotEmpty && widget.initial.any((q) => q['key'] == question['key']);

    return EventPanelCard(
      indent: 0,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 8),
          child: Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: '${question['label'] ?? ''}',
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Question',
                    hintText: 'Shirt size',
                    border: OutlineInputBorder(),
                  ),
                  style: tok.bodyStyle('sm'),
                  onChanged: (v) => setState(() {
                    question['label'] = v;
                    // The key is minted from the first label and then left
                    // alone — an answer already given is filed under it.
                    if (!asked) question['key'] = _keyFor(v, except: '${question['key']}');
                  }),
                ),
              ),
              IconButton(
                tooltip: 'Move up',
                onPressed: index == 0 ? null : () => _move(index, index - 1),
                icon: const Icon(Icons.arrow_upward, size: 18),
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                tooltip: 'Move down',
                onPressed: index == _draft.length - 1 ? null : () => _move(index, index + 1),
                icon: const Icon(Icons.arrow_downward, size: 18),
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                tooltip: 'Remove',
                onPressed: () => setState(() => _draft.removeAt(index)),
                icon: const Icon(Icons.close, size: 18),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        EventPanelRow(
          key: ValueKey('asks-kind-$index'),
          title: 'Answer',
          subtitle: _kinds[kind] ?? kind,
          onTap: () => pickPanelOption<String>(
            context,
            question: 'What kind of answer',
            value: kind,
            tokens: tok,
            options: [
              for (final entry in _kinds.entries) PanelOption(entry.key, entry.value, key: ValueKey('asks-kind-$index-${entry.key}')),
            ],
            onPicked: (k) => setState(() {
              question['kind'] = k;
              if (k == 'choice') {
                question['options'] ??= <String>['', ''];
              } else {
                question.remove('options');
              }
            }),
          ),
        ),
        if (kind == 'choice')
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 6, 8),
            child: _options(tok, question),
          ),
        // WHO ANSWERS (owner, Sep 30 2026): the guest, or the host – a race
        // number, a table, a cabin (each guest sees their own), or a note
        // only the hosts see ("paid").
        EventPanelRow(
          key: ValueKey('asks-who-$index'),
          title: 'Who answers',
          subtitle: _whoLabels[_who(question)],
          onTap: () => pickPanelOption<String>(
            context,
            question: 'Who answers',
            value: _who(question),
            tokens: tok,
            options: [
              for (final entry in _whoLabels.entries)
                PanelOption(entry.key, entry.value, key: ValueKey('asks-who-$index-${entry.key}')),
            ],
            onPicked: (w) => setState(() {
              if (w == 'guest' || w == 'each') {
                question.remove('answered_by');
                question.remove('private');
                if (w == 'each') {
                  question['each'] = true;
                } else {
                  question.remove('each');
                }
              } else {
                question['answered_by'] = 'host';
                question['private'] = w == 'host_private';
                question['required'] = false;
                question.remove('each');
              }
            }),
          ),
        ),
        if (_who(question) == 'guest' || _who(question) == 'each')
          EventPanelSwitchRow(
            title: 'They have to answer this one',
            value: question['required'] == true,
            onChanged: (v) => setState(() => question['required'] = v),
          ),
        // The host publishing their OWN question's counts to the page. Not
        // offered on free text, because five sentences are not a tally and
        // showing them would be showing the answers. Counts only either way:
        // who said what is never on the page.
        if (kind != 'text' && _who(question) != 'host_private')
          EventPanelSwitchRow(
            title: 'Show the running count on the page',
            subtitle: 'Numbers only, never names',
            value: question['show_tally'] == true,
            onChanged: (v) => setState(() => question['show_tally'] = v),
          ),
      ],
    );
  }
  Widget _options(DesignTokens tok, Map<String, dynamic> question) {
    // Read the list as it is NOW, never as it was at the last build: typing
    // in an option changes the question without a rebuild, so a copy taken
    // here went stale – "Add an option" wrote back the empty list the
    // fields started from and silently dropped every option typed so far,
    // while the fields kept showing them and Save stayed greyed with no
    // reason (walk, Journey 34: "A real bed", "Couch or air mattress").
    List<dynamic> current() => question['options'] is List
        ? List<dynamic>.from(question['options'] as List)
        : <dynamic>['', ''];
    final options = current();
    final keys = _optionKeysFor(question, options.length);

    void write(List<dynamic> next) => setState(() => question['options'] = next);

    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < options.length; i++)
            Padding(
              key: keys[i],
              padding: EdgeInsets.only(bottom: tok.space('xtight')),
              child: Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      initialValue: '${options[i]}',
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Option ${i + 1}',
                        border: const OutlineInputBorder(),
                      ),
                      style: tok.bodyStyle('sm'),
                      // A rebuild per keystroke so Save follows the
                      // options; the field keeps its own text.
                      onChanged: (v) {
                        final next = current();
                        while (next.length <= i) {
                          next.add('');
                        }
                        next[i] = v;
                        write(next);
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove option',
                    onPressed: options.length <= 2
                        ? null
                        : () {
                            keys.removeAt(i);
                            write(current()..removeAt(i));
                          },
                    icon: const Icon(Icons.close, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          if (options.length < 8)
            TextButton.icon(
              onPressed: () => write(current()..add('')),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add an option'),
            ),
        ],
      ),
    );
  }
}
