// CREATE-PLAN §5 — WHAT MIMI READ, and how the host fixes it.
//
// SetupFacts, not EventFacts: `Autogenesis.EventFacts` is taken and is the
// alerts pipeline's flat `event` topic. One name for one mechanic, and this
// widget draws `Autogenesis.SetupFacts`.
//
// The create sheet asks for a sentence and nothing else. Everything that used
// to be a step is either read out of that sentence by intake or set HERE,
// while the page is still being built, on time the host was spending anyway.
//
// THE CHIPS ARE THE FORM, and the difference between this and the four-step
// walkthrough it replaces is that most of them arrive already answered. A chip
// with a value is a statement to check; a chip without one is an invitation.
// Neither is a question the host has to get past to make their event.
//
// THE SERVER OWNS THE TABLE. Which chips exist for this event, what each is
// called, how a date is spelled and what to say when it is empty all come from
// `Autogenesis.EventFacts` — the same table the desk's "No day yet" row reads.
// This file draws them and knows how to edit each `kind`; it never decides
// which facts an event has. Adding a fact is one entry in one Elixir table.
//
// EVERY EDIT IS A WRITE, IMMEDIATELY. Nothing is buffered here, so there is no
// save state to carry when this screen goes away and the event page comes up —
// the page, the desk and the invite are all reading the row these chips just
// wrote.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'cadence_picker.dart';
import 'event_panel.dart'
    show EventPanel, EventPanelPage, EventPanelScope, eventPanelCardColor, eventPanelInk, eventPanelPillStyle, eventPanelPrimaryStyle, showEventPanel;
import 'mimi_ui.dart';
import 'time_shape_flows.dart' show ShapeOptions;
import '../services/user_channel_service.dart';
import 'where_editor.dart';
import 'house_palette.dart';

/// One correction, in the shape `set_build_facts` takes.
class FactEdit {
  const FactEdit({
    this.timeShape,
    this.audience,
    this.details,
    this.placeVote,
    this.cohostEmails = const [],
    this.clear = const [],
    this.createCall = false,
    this.placeId,
    this.placeHow,
    this.savePlace,
    this.name,
  });

  /// THE NAME (owner, Sep 26 2026): what the event is called – on the rail,
  /// the share card, every message. The page's big title follows it.
  final String? name;

  /// SAVED PLACES (owner, Sep 26 2026): one of the host's own places, by id.
  /// The server fills in its name, street, pin and getting-in note from their
  /// list – nothing about it rides from here.
  final int? placeId;

  /// How the place was set, for the funnel: saved | suggested | recent |
  /// search | typed.
  final String? placeHow;

  /// "Save to my places": `{name, address, lat?, lon?}`.
  final Map<String, dynamic>? savePlace;

  final Map<String, dynamic>? timeShape;
  final String? audience;
  final Map<String, dynamic>? details;

  /// Co-hosts to invite. Only the NEW ones — an address already invited is
  /// not sent twice.
  final List<String> cohostEmails;

  /// Facts to take back, by the names `set_build_facts` clears.
  final List<String> clear;

  /// GROUP-PICKS: true when the group picks the place, false when the host
  /// has named one. The platform puts the vote on the page (or takes its own
  /// back) — nothing here draws a vote.
  final bool? placeVote;

  /// CALLS-PLAN §3.2: have Mimi make the event's Zoom meeting and put its link
  /// on the event, instead of the host typing one.
  final bool createCall;
}

/// Asked before a fact change throws away answers people have given. Shared
/// by every surface that edits facts, so the words are the same everywhere.
Future<bool> confirmVoteRemoval(BuildContext context, String kind, int votes) async {
  final what = switch (kind) {
    'place' => 'the place',
    'night' => 'the night',
    _ => 'the day',
  };
  final people = votes == 1 ? '1 vote' : '$votes votes';

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Remove the vote on $what?'),
      content: Text(
        'It already has $people. Taking it off the page throws those answers away.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Keep the vote'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Remove it'),
        ),
      ],
    ),
  );

  return ok == true;
}

class SetupFactsBlock extends StatelessWidget {
  const SetupFactsBlock({
    super.key,
    required this.facts,
    required this.onEdit,
    this.busyKey,
    this.onEditorOpen,
    this.onEditorClose,
    this.dense = false,
    this.allowShapeChange = true,
    this.loadShapeOptions,
    this.title,
    this.hint,
    this.showHeader = true,
    this.places,
    this.searchPlaces,
    this.openSettings,
    this.tokens,
  });

  /// ONE QUESTION, ONE EDITOR (pattern 8): inside an event, a chip whose
  /// question has a Settings page opens that page instead of a sheet of its
  /// own. Returns false when the key has no page, and the chip's own editor
  /// opens as before (the name, co-hosts – and everything on the wait
  /// screen, where there is no event yet).
  final Future<bool> Function(BuildContext context, String key)? openSettings;

  /// The event's palette: inside an event the chips wear it (everything
  /// inside an event is the event's). Null: the house colours.
  final DesignTokens? tokens;

  /// SAVED PLACES (owner, Sep 26 2026): the host's places and recent streets,
  /// offered first in the Where editor. Null leaves them out.
  final UserChannelService? places;

  /// The address search behind the Where editor's address field. Null: the
  /// field is a plain field.
  final PlaceSearch? searchPlaces;

  /// The server's own list, in the server's own order.
  final List<Map<String, dynamic>> facts;

  /// Runs the write. Returns when the server has answered.
  final Future<void> Function(String key, FactEdit edit) onEdit;

  /// The fact currently being written, so its chip can say so.
  final String? busyKey;

  /// THE POP IS HELD WHILE AN EDITOR IS OPEN. The wait screen leaves 900ms
  /// after the page lands, and a host typing an address when that happens
  /// would have the screen taken out from under them mid-word.
  final VoidCallback? onEditorOpen;
  final VoidCallback? onEditorClose;

  /// On a page rather than on the wait screen: no leading air, and the header
  /// carries whatever that surface needs to say instead of "tap to change".
  final bool dense;

  /// MAY THE `when` CHIP CHANGE THE TIME SHAPE, or only its parameter?
  ///
  /// TRUE on the wait screen, where intake has just GUESSED the shape out of a
  /// sentence and correcting the guess is the whole job of the confirm.
  ///
  /// FALSE on the event page, and this is the line that keeps a ruling: a
  /// gallery clone's shape comes from the TEMPLATE ("one day / repeats / goal
  /// shape what the occasion is, even if it is not in the WHAT section"), and
  /// nothing on the build row says an event came from one — so the page cannot
  /// tell a clone's shape from a guessed one and must not offer to change
  /// either. Changing the shape of an event that already exists is an Event
  /// details decision, where the cadence picker already lives; the strip edits
  /// the day.
  ///
  /// TIME-SHAPE-PLAN §3: now only the FALLBACK. When [loadShapeOptions] is
  /// given, the When sheet asks the server (`shape_options`) and offers
  /// exactly the shapes this door can still write: every shape while the event
  /// is fresh (nobody told, nobody but the host answered), and "the group
  /// picks" either way. This flag answers only while that read is out or when
  /// it fails – which is why the wait screen, where there is no event channel
  /// to ask, still passes it.
  final bool allowShapeChange;

  /// Reads `shape_options` for this event (`BuildChannelService.shapeOptions`).
  /// Null keeps [allowShapeChange] as the whole answer.
  final Future<Map<String, dynamic>?> Function()? loadShapeOptions;

  /// "What Mimi read" is true on the wait screen and a lie on a gallery clone,
  /// where nothing was read because there was no sentence. The surface says
  /// what it can honestly say.
  final String? title;
  final String? hint;

  /// Off when the surface around the chips already says what they are (the
  /// desk's "No time or place yet" row).
  final bool showHeader;

  bool get _anyKnown => facts.any((f) => f['value'] != null);

  @override
  Widget build(BuildContext context) {
    if (facts.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!dense) const SizedBox(height: 22),
        if (showHeader) Row(
          children: [
            Text(
              // Honest in every state. Before intake answers there is nothing
              // to have read, and on a clone there never was a sentence to
              // read one out of — claiming otherwise would be the first thing
              // the surface says being untrue.
              title ?? (_anyKnown ? 'What Mimi read' : 'Add the details'),
              style: TextStyle(
                fontSize: MimiType.body,
                fontWeight: FontWeight.w800,
                color: context.house.text,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hint ?? 'Tap to change – it all keeps building',
                style: TextStyle(fontSize: MimiType.caption, color: Colors.grey.shade600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (showHeader) const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final f in facts) ...[
              _chip(context, f),
              // THE ONE SUGGESTION (owner, Sep 26 2026): the sentence could
              // have meant two of the host's saved places, so neither was
              // written – the likelier is offered here, one tap to use.
              if (f['suggest'] is Map) _suggestChip(context, f),
            ],
          ],
        ),
      ],
    );
  }

  // A SET CHIP AND AN EMPTY ONE ARE DIFFERENT THINGS AND LOOK IT: one is a
  // fact wearing its own value, the other is an invitation wearing a plus.
  Widget _chip(BuildContext context, Map<String, dynamic> f) {
    final key = '${f['key']}';
    final label = f['label'] as String?;
    final known = label != null && label.isNotEmpty;
    final busy = busyKey == key;

    final t = tokens;
    final ink = t == null ? context.house.text : eventPanelInk(t, house: context.house);
    final quiet = t?.textMuted ?? Colors.grey.shade700;
    return Material(
      color: known ? (t?.accentSoft ?? context.house.soft) : (t == null ? Colors.white : eventPanelCardColor(t, house: context.house)),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: busy ? null : () => _open(context, f),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: known ? (t?.border ?? context.house.hairline) : (t?.hairline ?? context.house.field),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  known ? _icon(key) : Icons.add,
                  size: 15,
                  color: known ? ink : quiet,
                ),
              const SizedBox(width: 7),
              // Flexible so a long value wraps inside the chip instead of
              // running off the side of the surface at large text — the same
              // fix `additions_rail` carries, and for the same reason. Not an
              // ellipsis: "The rooftop place on Wil…" is a chip that has
              // stopped saying what it is for.
              Flexible(
                child: Text(
                  known ? label : '${f['prompt']}',
                  style: TextStyle(
                    fontSize: MimiType.rowLine,
                    fontWeight: known ? FontWeight.w600 : FontWeight.w500,
                    color: known ? ink : quiet,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static IconData _icon(String key) {
    switch (key) {
      case 'when':
        return Icons.event_outlined;
      case 'time':
        return Icons.schedule_outlined;
      case 'place':
        return Icons.place_outlined;
      case 'link':
        return Icons.videocam_outlined;
      case 'cost':
        return Icons.payments_outlined;
      case 'capacity':
        return Icons.event_seat_outlined;
      case 'audience':
        return Icons.lock_open_outlined;
      case 'name':
        return Icons.title_rounded;
      default:
        return Icons.edit_outlined;
    }
  }

  Widget _suggestChip(BuildContext context, Map<String, dynamic> f) {
    final s = Map<String, dynamic>.from(f['suggest'] as Map);
    final id = s['id'];
    final key = '${f['key']}';
    final t = tokens;
    final ink = t == null ? context.house.text : eventPanelInk(t, house: context.house);
    return Material(
      key: ValueKey('place-suggestion-$id'),
      color: t?.accentSoft ?? context.house.soft,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: busyKey == key || id is! int
            ? null
            : () => onEdit(key, FactEdit(placeId: id, placeHow: 'suggested', placeVote: false)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: ink.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bookmark_outline, size: 15, color: ink),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  'Use ${s['name']}',
                  style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600, color: ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, Map<String, dynamic> f) async {
    final settings = openSettings;
    if (settings != null && await settings(context, '${f['key']}')) return;
    if (!context.mounted) return;
    onEditorOpen?.call();

    try {
      final edit = await _editorFor(context, f);
      if (edit != null) await onEdit('${f['key']}', edit);
    } finally {
      onEditorClose?.call();
    }
  }

  Future<FactEdit?> _editorFor(BuildContext context, Map<String, dynamic> f) =>
      openFactEditor(
        context,
        f,
        facts: facts,
        allowShapeChange: allowShapeChange,
        loadShapeOptions: loadShapeOptions,
        places: places,
        searchPlaces: searchPlaces,
        tokens: tokens,
      );

  static Widget _grabber(BuildContext context) => _factSheetGrabber(context);
}

/// THE WAIT SCREEN'S FORM (2026-09-13, owner) — every detail an event can
/// take, grouped the way a person says an event out loud: when, where, who.
///
/// It replaces the create sheet's "Add the details". The difference is the
/// order things happen in: the host writes one sentence, intake reads what it
/// can, and this opens ALREADY FILLED IN — so it is a form to check, not a
/// form to fill. A row with an answer shows it; a row without one says what
/// tapping adds. Every row opens the same editor the chips use
/// ([openFactEditor]), and every save is a write, immediately.
///
/// The server decides which rows exist (`SetupFacts.form/2`) and in what
/// order; this draws them.
class SetupFactsForm extends StatelessWidget {
  const SetupFactsForm({
    super.key,
    required this.form,
    required this.onEdit,
    this.busyKey,
    this.onEditorOpen,
    this.onEditorClose,
  });

  final List<Map<String, dynamic>> form;
  final Future<void> Function(String key, FactEdit edit) onEdit;
  final String? busyKey;
  final VoidCallback? onEditorOpen;
  final VoidCallback? onEditorClose;

  static const _groupTitles = {'when': 'When', 'where': 'Where', 'who': 'Who'};

  static IconData _icon(String key) {
    switch (key) {
      case 'when':
        return Icons.event_outlined;
      case 'time':
        return Icons.schedule_outlined;
      case 'series_end':
        return Icons.event_busy_outlined;
      case 'last_day':
        return Icons.last_page;
      case 'rsvp_by':
        return Icons.how_to_reg_outlined;
      case 'channel':
        return Icons.devices_outlined;
      case 'place':
        return Icons.place_outlined;
      case 'address':
        return Icons.map_outlined;
      case 'link':
        return Icons.videocam_outlined;
      case 'setting':
        return Icons.park_outlined;
      case 'audience':
        return Icons.lock_open_outlined;
      case 'plus_ones':
        return Icons.person_add_alt_outlined;
      case 'capacity':
        return Icons.event_seat_outlined;
      case 'cost':
        return Icons.payments_outlined;
      case 'cohosts':
        return Icons.group_add_outlined;
      default:
        return Icons.edit_outlined;
    }
  }

  Future<void> _open(BuildContext context, Map<String, dynamic> f) async {
    onEditorOpen?.call();
    try {
      final edit = await openFactEditor(context, f, facts: form);
      if (edit != null) await onEdit('${f['key']}', edit);
    } finally {
      onEditorClose?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (form.isEmpty) return const SizedBox.shrink();

    final groups = <String, List<Map<String, dynamic>>>{};
    for (final f in form) {
      groups.putIfAbsent('${f['group']}', () => []).add(f);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in groups.entries) ...[
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              _groupTitles[entry.key] ?? entry.key,
              style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: context.house.text),
            ),
          ),
          MimiCard.rows(
            rows: [
              for (final f in entry.value) _row(context, f),
            ],
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> f) {
    final key = '${f['key']}';
    final label = f['label'] as String?;
    final known = label != null && label.isNotEmpty;
    final busy = busyKey == key;

    return MimiRow(
      icon: _icon(key),
      title: '${f['name']}',
      subtitle: known ? label : '${f['prompt']}',
      onTap: busy ? null : () => _open(context, f),
      trailing: busy
          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(known ? Icons.chevron_right : Icons.add, size: 20, color: context.house.muted),
    );
  }
}

Widget _factSheetGrabber(BuildContext context) => Container(
  width: 38,
  height: 4,
  decoration: BoxDecoration(
    color: context.house.field,
    borderRadius: BorderRadius.circular(999),
  ),
);

/// THE ONE EDITOR PER FACT KIND, for every surface that edits facts — the
/// chip strip on the page and the desk, and the wait screen's form. `facts`
/// is the whole list the fact came from: a series end is a second answer
/// about the repeat, and saving it has to resend the cadence beside it.
///
/// [tokens] says the editor opens INSIDE AN EVENT: there, every second layer
/// is the event panel in the event's colours (DESIGN-SYSTEM, UX-AUDIT-13 X1),
/// so the name and the co-hosts – the two facts with no Settings page, the
/// only ones an event still opens here – are panel pages. Null (the wait
/// screen, before there is an event) keeps the sheets.
Future<FactEdit?> openFactEditor(
  BuildContext context,
  Map<String, dynamic> f, {
  List<Map<String, dynamic>> facts = const [],
  bool allowShapeChange = true,
  Future<Map<String, dynamic>?> Function()? loadShapeOptions,
  UserChannelService? places,
  PlaceSearch? searchPlaces,
  DesignTokens? tokens,
}) {
  final value = f['value'] as String?;

  if (tokens != null) {
    switch ('${f['kind']}') {
      case 'people':
        return showEventPanel<FactEdit>(
          context: context,
          tokens: tokens,
          builder: (_) => const _CohostSheet(panel: true),
        );
      case 'when' || 'where' || 'time' || 'date' || 'choice':
        break;
      default:
        return showEventPanel<FactEdit>(
          context: context,
          tokens: tokens,
          builder: (_) => _TextSheet(fact: f, initial: value, panel: true),
        );
    }
  }

  switch ('${f['kind']}') {
    case 'when':
      return _whenSheet(context, f, allowShapeChange, loadShapeOptions);

    // THE WHERE EDITOR (owner, Sep 26 2026): the place chip and the link chip
    // both – A place · Online · The group picks.
    case 'where':
      return showWhereEditor(context, f, places: places, search: searchPlaces);

    case 'time':
      return showModalBottomSheet<FactEdit>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => _TimeRangeSheet(start: value, end: f['end'] as String?),
      );

    case 'date':
      return _dateSheet(context, f, facts);

    case 'choice':
      return _choiceSheet(context, f, value);

    case 'people':
      return showModalBottomSheet<FactEdit>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => const _CohostSheet(),
      );

    default:
      return showModalBottomSheet<FactEdit>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => _TextSheet(fact: f, initial: value),
      );
  }
}

// ── WHEN ────────────────────────────────────────────────────────────────
//
// The create page's whole When step, compressed into the one sheet a
// correction needs. It is the same three answers, because they are the three
// an occasion actually has: a day, a rhythm, or a decision still to make.
// The two shapes it does NOT offer are `goal` and `ongoing`, which are not
// things a host picks by tapping a date chip — an event that is one of those
// already says so, and the chip shows it.
Future<FactEdit?> _whenSheet(
  BuildContext context,
  Map<String, dynamic> f,
  bool allowShapeChange,
  Future<Map<String, dynamic>?> Function()? loadShapeOptions,
) {
    final value = f['value'] as String?;
    // THE SHAPE COMES FROM THE SERVER, never from the parameter's punctuation:
    // "daily" is a cadence with no colon in it, and guessing would open a date
    // picker on a daily standup.
    final shape = '${f['shape'] ?? ''}';

    return showModalBottomSheet<FactEdit>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _WhenSheet(
        shape: shape,
        allowShapeChange: allowShapeChange,
        loadShapeOptions: loadShapeOptions,
        initialCadence: shape == 'recurring' ? value : null,
        initialDate: shape == 'dated' ? DateTime.tryParse(value ?? '') : null,
      ),
    );
  }

// A CHOICE lands in a different place per fact — the audience rung is its own
// declaration, the rest are details — so the fact's key says where.
FactEdit? _choiceEdit(String key, String v) {
  switch (key) {
    case 'audience':
      return FactEdit(audience: v);
    case 'channel':
      return FactEdit(details: {'channel': v});
    case 'setting':
      return FactEdit(details: {'setting': v});
    case 'plus_ones':
      // "Any" is the absence of a limit, which is a clear, not a value.
      return v == 'any'
          ? const FactEdit(clear: ['plus_ones_max'])
          : FactEdit(details: {'plus_ones_max': int.tryParse(v) ?? 0});
    default:
      return null;
  }
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

// A DATE THAT MAY BE NONE: an RSVP deadline, a series end, or a several-day
// event's last day. Picking one sets it; the row's prompt ("No deadline",
// "One day") takes it back.
Future<FactEdit?> _dateSheet(
  BuildContext context,
  Map<String, dynamic> f,
  List<Map<String, dynamic>> facts,
) {
  final key = '${f['key']}';
  final value = f['value'] as String?;
  final has = value != null && value.isNotEmpty;
  final when = facts.firstWhere((x) => x['key'] == 'when', orElse: () => const {});

  // BY NAME, EVERY ONE. The RSVP deadline used to be the `else`, so any date
  // row the server added later saved as the RSVP deadline – picking a trip's
  // Last day would have closed its RSVPs that day. A key this does not know
  // saves nothing.
  FactEdit? edit(DateTime? d) {
    switch (key) {
      case 'series_end':
        // The end is a second answer about the repeat, so it rides the time
        // shape with the cadence beside it.
        if (d == null) return const FactEdit(clear: ['series_end']);
        return FactEdit(timeShape: {
          'lifecycle': 'recurring',
          if (when['value'] != null) 'param': when['value'],
          'ends_on': _isoDay(d),
        });
      case 'last_day':
        // MULTIDAY-PLAN: the same shape for a dated event – its first day
        // beside its last, and `clear` makes it one day again.
        if (d == null) return const FactEdit(clear: ['last_day']);
        return FactEdit(timeShape: {
          'lifecycle': 'dated',
          if (when['value'] != null) 'param': when['value'],
          'ends_on': _isoDay(d),
        });
      case 'rsvp_by':
        return d == null
            ? const FactEdit(clear: ['rsvp_deadline'])
            : FactEdit(details: {'rsvp_deadline': _isoDay(d)});
      default:
        return null;
    }
  }

  // A LAST DAY is counted from the first: the day after it, up to the
  // platform's longest span (62 days, first to last inclusive). Not clamped
  // to today – the server keeps the row on an event added afterwards, and a
  // trip recorded on Monday still ran Friday to Sunday.
  final now = DateTime.now();
  final first = key == 'last_day' ? DateTime.tryParse('${when['value'] ?? ''}') : null;
  final firstDate = first != null ? DateTime(first.year, first.month, first.day + 1) : now;
  final lastDate = first != null ? DateTime(first.year, first.month, first.day + 61) : DateTime(now.year + 3);
  var initialDate = DateTime.tryParse(value ?? '') ??
      (first != null ? DateTime(first.year, first.month, first.day + 2) : now.add(const Duration(days: 7)));
  if (initialDate.isBefore(firstDate)) initialDate = firstDate;
  if (initialDate.isAfter(lastDate)) initialDate = lastDate;

  return showModalBottomSheet<FactEdit>(
    context: context,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _factSheetGrabber(context)),
            const SizedBox(height: 16),
            Text('${f['name']}', style: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            FilledButton.icon(
              icon: const Icon(Icons.event_outlined, size: 17),
              label: Text(has ? '${f['label']}' : 'Pick a day'),
              onPressed: () async {
                final picked = await showDatePicker(
                  context: ctx,
                  initialDate: initialDate,
                  firstDate: firstDate,
                  lastDate: lastDate,
                  helpText: key == 'last_day' ? 'The last day is' : null,
                );
                if (picked != null && ctx.mounted) Navigator.of(ctx).pop(edit(picked));
              },
            ),
            if (has) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(edit(null)),
                child: Text('${f['prompt']}'),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

Future<FactEdit?> _choiceSheet(
    BuildContext context,
    Map<String, dynamic> f,
    String? value,
  ) {
    final options = (f['options'] as List?) ?? const [];
    final key = '${f['key']}';

    return showModalBottomSheet<FactEdit>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            _factSheetGrabber(context),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${f['name']}',
                  style: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            for (final o in options)
              RadioListTile<String>(
                value: '${(o as Map)['value']}',
                groupValue: value,
                title: Text('${o['label']}', style: const TextStyle(fontSize: MimiType.body)),
                onChanged: (v) => Navigator.of(ctx).pop(v == null ? null : _choiceEdit(key, v)),
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

// ── TIME: a start and, optionally, an end ─────────────────────────────────

class _TimeRangeSheet extends StatefulWidget {
  const _TimeRangeSheet({this.start, this.end});

  final String? start;
  final String? end;

  @override
  State<_TimeRangeSheet> createState() => _TimeRangeSheetState();
}

class _TimeRangeSheetState extends State<_TimeRangeSheet> {
  static TimeOfDay? _parse(String? v) {
    final parts = (v ?? '').split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    return (h == null || m == null) ? null : TimeOfDay(hour: h, minute: m);
  }

  static String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  late TimeOfDay? _start = _parse(widget.start);
  late TimeOfDay? _end = _parse(widget.end);

  Future<void> _pick(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: (start ? _start : _end) ??
          (start ? const TimeOfDay(hour: 19, minute: 0) : (_start ?? const TimeOfDay(hour: 21, minute: 0))),
    );
    if (picked != null) setState(() => start ? _start = picked : _end = picked);
  }

  void _save() {
    final s = _start;
    if (s == null) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop(
      FactEdit(
        details: {
          'start_time': _hhmm(s),
          if (_end != null) 'end_time': _hhmm(_end!),
        },
        // An end the host took off is a clear; one never set is not.
        clear: (_end == null && widget.end != null) ? const ['end_time'] : const [],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _factSheetGrabber(context)),
            const SizedBox(height: 16),
            const Text('Time', style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.schedule, size: 17),
                    label: Text(_start == null ? 'Starts' : 'Starts ${_start!.format(context)}'),
                    onPressed: () => _pick(true),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.schedule_outlined, size: 17),
                    label: Text(_end == null ? 'Ends (optional)' : 'Ends ${_end!.format(context)}'),
                    onPressed: _start == null ? null : () => _pick(false),
                  ),
                ),
              ],
            ),
            if (_end != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => setState(() => _end = null),
                  child: const Text('No end time'),
                ),
              ),
            const SizedBox(height: 12),
            FilledButton(onPressed: _start == null ? null : _save, child: const Text('Save')),
          ],
        ),
      ),
    );
  }
}

// ── CO-HOSTS: add one ─────────────────────────────────────────────────────
//
// Adding, not managing. The wait screen is minutes old and the only co-host
// question worth asking there is "who else is running this"; changing the
// list afterwards is the guest list's job.
class _CohostSheet extends StatefulWidget {
  const _CohostSheet({this.panel = false});

  /// A page of the event panel (inside an event) rather than a sheet.
  final bool panel;

  @override
  State<_CohostSheet> createState() => _CohostSheetState();
}

class _CohostSheetState extends State<_CohostSheet> {
  final _ctrl = TextEditingController();

  void _invite() => EventPanel.popper(context)(FactEdit(cohostEmails: _emails));

  String get _inviteLabel => _emails.length > 1 ? 'Invite ${_emails.length} co-hosts' : 'Invite as co-host';

  static const _what = 'They run it with you – blasts, the guest list, the event itself, calling it off. Only you choose co-hosts, run it again or delete it.';

  /// Inside an event: the panel's page, in the event's colours and roles.
  Widget _page(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    return EventPanelPage(
      title: 'Co-hosts',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_what, style: roleStyle(TextRole.body, tokens: t, color: t?.textMuted, house: context.house)),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _emails.isEmpty ? null : _invite(),
            decoration: const InputDecoration(hintText: 'Their email', border: OutlineInputBorder(), isDense: true),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              style: eventPanelPrimaryStyle(t, house: context.house),
              onPressed: _emails.isEmpty ? null : _invite,
              child: Text(_inviteLabel),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  List<String> get _emails => _ctrl.text
      .split(RegExp(r'[,\s;]+'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.contains('@'))
      .toSet()
      .take(5)
      .toList();

  @override
  Widget build(BuildContext context) {
    if (widget.panel) return _page(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 10,
          bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _factSheetGrabber(context)),
            const SizedBox(height: 16),
            const Text('Co-hosts', style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              _what,
              style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Their email',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: _emails.isEmpty ? null : _invite,
              child: Text(_inviteLabel),
            ),
          ],
        ),
      ),
    );
  }
}

// ── the two sheets that need state ────────────────────────────────────────

class _WhenSheet extends StatefulWidget {
  const _WhenSheet({
    required this.shape,
    required this.allowShapeChange,
    this.loadShapeOptions,
    this.initialDate,
    this.initialCadence,
  });

  /// The event's CURRENT time shape ("" when it has none yet).
  final String shape;
  final bool allowShapeChange;
  final Future<Map<String, dynamic>?> Function()? loadShapeOptions;
  final DateTime? initialDate;
  final String? initialCadence;

  @override
  State<_WhenSheet> createState() => _WhenSheetState();
}

class _WhenSheetState extends State<_WhenSheet> {
  // An event with no shape yet is being given one, and `dated` is the answer
  // nine occasions in ten want. One that HAS a shape opens on its own.
  late String _mode = widget.shape.isEmpty ? 'dated' : widget.shape;
  late DateTime? _date = widget.initialDate;
  late String? _cadence = widget.initialCadence;

  // TIME-SHAPE-PLAN §3: what the server says this event's shape can become.
  // Null until it answers (or when there is nobody to ask), and then
  // `allowShapeChange` stands in.
  ShapeOptions? _options;

  @override
  void initState() {
    super.initState();
    final load = widget.loadShapeOptions;
    if (load != null) {
      load().then((m) {
        if (!mounted) return;
        final o = ShapeOptions.from(m);
        if (o != null) setState(() => _options = o);
      });
    }
  }

  /// The shapes this sheet may offer. The chips write through
  /// `set_build_facts`, which re-declares a shape only while the event is
  /// still FRESH, and hands a day to the group (or takes it back) either way.
  /// A one-day event people already know becoming a regular thing closes a
  /// round and rebuilds the page, which is Settings' move, not this door's.
  List<String> get _offered {
    final o = _options;
    if (o == null) {
      return widget.allowShapeChange ? const ['dated', 'recurring', 'tbd'] : const [];
    }
    // Fresh is "any shape", whatever the move would be called on an event
    // people know (one day → repeats is `in_place` either way).
    if (o.fresh) return const ['dated', 'recurring', 'tbd'];
    return [
      for (final s in const ['dated', 'recurring', 'tbd'])
        if (s == widget.shape || o.move(s) == 'fresh' || o.move(s) == 'group') s,
    ];
  }

  /// Its day already happened and it was not added as a past event: the
  /// date is the memory's and does not move from here.
  bool get _dayLocked => _options?.dayPassed == true && _mode == 'dated' && widget.shape == 'dated';

  String get _dayLabel {
    final d = _date;
    if (d == null) return 'Pick a day';
    return '${d.month}/${d.day}/${d.year}';
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now.add(const Duration(days: 7)),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 3),
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _save() {
    switch (_mode) {
      case 'recurring':
        final c = _cadence;
        if (c == null || c.isEmpty) return;
        Navigator.of(context).pop(
          FactEdit(timeShape: {'lifecycle': 'recurring', 'param': c}),
        );
        return;

      case 'tbd':
        Navigator.of(context).pop(
          FactEdit(timeShape: const {'lifecycle': 'tbd'}),
        );
        return;

      default:
        final d = _date;
        if (d == null) return;
        final iso =
            '${d.year.toString().padLeft(4, '0')}-'
            '${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}';
        Navigator.of(context).pop(
          FactEdit(timeShape: {'lifecycle': 'dated', 'param': iso}),
        );
    }
  }

  Widget _option(String value, String label) {
    final on = _mode == value;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: MimiType.rowLine)),
      selected: on,
      onSelected: (_) => setState(() => _mode = value),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 10,
          bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: SetupFactsBlock._grabber(context)),
            const SizedBox(height: 16),
            const Text(
              'When',
              style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            if (_offered.length > 1) ...[
              Wrap(
                spacing: 8,
                children: [
                  if (_offered.contains('dated')) _option('dated', 'One day'),
                  if (_offered.contains('recurring')) _option('recurring', 'It repeats'),
                  if (_offered.contains('tbd')) _option('tbd', 'The group picks'),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (_dayLocked)
              Text(
                'That day already happened, so it stays what its memories are about. '
                'To go again, run it again or make it repeat – both are in Settings, under When.',
                style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
              )
            else if (_mode == 'dated')
              OutlinedButton.icon(
                onPressed: _pickDay,
                icon: const Icon(Icons.event_outlined, size: 17),
                label: Text(_dayLabel),
              ),
            if (_mode == 'recurring')
              CadencePicker(
                value: _cadence,
                compact: true,
                onChanged: (v) => setState(() => _cadence = v),
              ),
            if (_mode == 'tbd')
              Text(
                'Everyone votes on a day and you lock one in.',
                style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
              ),
            // A goal counts to a target and an always-on event counts to
            // nothing, so neither has a day for this sheet to set. Saying so
            // beats a sheet that opens on nothing — and Event details is where
            // an event changes what KIND of thing it is.
            if (_mode != 'dated' && _mode != 'recurring' && _mode != 'tbd')
              Text(
                'This one has no single day. You can change how it runs in '
                'Event details.',
                style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
              ),
            // One day → repeats on an event people already know is a real
            // move, just not one this door can make: say where it is.
            if (_options != null &&
                widget.shape == 'dated' &&
                _options!.move('recurring') == 'in_place' &&
                !_offered.contains('recurring')) ...[
              const SizedBox(height: 12),
              Text(
                'To make it a regular thing, open Settings, under When.',
                style: TextStyle(fontSize: MimiType.caption, color: Colors.grey.shade600),
              ),
            ],
            const SizedBox(height: 18),
            if (!_dayLocked && (_mode == 'dated' || _mode == 'recurring' || _mode == 'tbd'))
              FilledButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
      ),
    );
  }
}

class _TextSheet extends StatefulWidget {
  const _TextSheet({required this.fact, this.initial, this.panel = false});

  final Map<String, dynamic> fact;
  final String? initial;

  /// A page of the event panel (inside an event) rather than a sheet.
  final bool panel;

  @override
  State<_TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends State<_TextSheet> {
  /// Close with the answer – the panel page's way out, or the sheet's.
  void _done([FactEdit? edit]) => EventPanel.popper(context)(edit);
  // GROUP-PICKS: the server spells "the group is voting on the place" as the
  // value "vote" — it is an answer, not a venue name, so it never prefills the
  // field.
  bool get _isPlace => '${widget.fact['key']}' == 'place';
  late bool _groupPicks = _isPlace && widget.initial == 'vote';

  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial == 'vote' ? '' : (widget.initial ?? ''),
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String get _kind => '${widget.fact['kind']}';

  TextInputType get _keyboard {
    switch (_kind) {
      case 'money':
        return const TextInputType.numberWithOptions(decimal: true);
      case 'number':
        return TextInputType.number;
      case 'url':
        return TextInputType.url;
      default:
        return TextInputType.text;
    }
  }

  String? get _hint {
    switch (_kind) {
      case 'url':
        return 'https://…';
      case 'money':
        return 'Per person';
      case 'number':
        return 'How many can come';
      default:
        if ('${widget.fact['key']}' == 'address') return 'What a map app opens';
        if ('${widget.fact['key']}' == 'name') return 'What everyone will see it called';
        return "Sam's place, Prospect Park…";
    }
  }

  // AN EMPTY SUBMIT IS A CANCEL, NOT A CLEAR. The whitelist drops empty values
  // by design, so sending one would look like a change and be a no-op — the
  // chip would come back saying what it said before with no explanation.
  // Clearing a fact is what Event details is for, once the event exists.
  void _save() {
    if (_isPlace && _groupPicks) {
      _done(const FactEdit(placeVote: true));
      return;
    }

    final v = _ctrl.text.trim();
    if (v.isEmpty) {
      // EMPTYING A FIELD THAT HAD SOMETHING IS TAKING IT BACK — the form can
      // say "no address after all". A place is not clearable here: naming
      // nobody-knows-where is what "The group picks" is for.
      const clears = {
        'address': 'address',
        'link': 'join_url',
        'cost': 'cost_per_person',
        'capacity': 'capacity',
      };
      final had = (widget.initial ?? '').isNotEmpty && widget.initial != 'vote';
      final clear = clears['${widget.fact['key']}'];
      _done(had && clear != null ? FactEdit(clear: [clear]) : null);
      return;
    }

    switch ('${widget.fact['key']}') {
      case 'address':
        _done(
          FactEdit(details: {
            'location': {'address': v},
          }),
        );
        return;

      case 'place':
        _done(
          FactEdit(
            details: {
              'location': {'name': v},
            },
            // Naming the place ends the vote — the platform takes its block
            // back off while nobody has answered it.
            placeVote: false,
          ),
        );
        return;

      case 'link':
        _done(FactEdit(details: {'join_url': v}));
        return;

      case 'name':
        _done(v == widget.initial ? null : FactEdit(name: v));
        return;

      case 'cost':
        _done(FactEdit(details: {'cost_per_person': v}));
        return;

      case 'capacity':
        final n = int.tryParse(v);
        if (n == null || n <= 0) {
          _done();
          return;
        }
        _done(FactEdit(details: {'capacity': n}));
        return;

      default:
        _done();
    }
  }

  Widget _field() => TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: _keyboard,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(
          hintText: _hint,
          prefixText: _kind == 'money' ? '\$ ' : null,
          border: const OutlineInputBorder(),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        ),
      );

  /// Inside an event: the same editor as a page of the panel, in the event's
  /// colours and roles – the one switch for the place's two answers, the
  /// event's accent on Save.
  Widget _page(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    final note = roleStyle(TextRole.caption, tokens: t, color: t?.textMuted, house: context.house);
    return EventPanelPage(
      title: '${widget.fact['name']}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isPlace) ...[
            MimiSwitch<bool>(
              value: _groupPicks,
              expand: true,
              tokens: t,
              onChanged: (v) => setState(() => _groupPicks = v),
              segments: const [
                MimiSegment(false, 'I know where'),
                MimiSegment(true, 'The group picks'),
              ],
            ),
            const SizedBox(height: 14),
          ],
          if (widget.fact['zoom'] == 'create') ...[
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                style: eventPanelPillStyle(t, house: context.house),
                onPressed: () => _done(const FactEdit(createCall: true)),
                icon: const Icon(Icons.videocam_outlined, size: 18),
                label: const Text('Create the Zoom meeting'),
              ),
            ),
            const SizedBox(height: 6),
            Text('Mimi makes it on your Zoom and keeps it in step. Recordings land in Memories. Or paste any link:', style: note),
            const SizedBox(height: 10),
          ] else if (widget.fact['zoom'] == 'connect') ...[
            Text('Connect Zoom in Profile settings and Mimi makes the meeting for you. Or paste any link:', style: note),
            const SizedBox(height: 10),
          ],
          if (_isPlace && _groupPicks)
            Text('Everyone suggests places and votes, and you lock one in.', style: roleStyle(TextRole.body, tokens: t, color: t?.textMuted, house: context.house))
          else
            _field(),
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(style: eventPanelPrimaryStyle(t, house: context.house), onPressed: _save, child: const Text('Save')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.panel) return _page(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 10,
          bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: SetupFactsBlock._grabber(context)),
            const SizedBox(height: 16),
            Text(
              '${widget.fact['name']}',
              style: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            // The same two answers the When sheet gives the day: the host knows,
            // or the group decides.
            if (_isPlace) ...[
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('I know where', style: TextStyle(fontSize: MimiType.rowLine)),
                    selected: !_groupPicks,
                    onSelected: (_) => setState(() => _groupPicks = false),
                  ),
                  ChoiceChip(
                    label: const Text('The group picks', style: TextStyle(fontSize: MimiType.rowLine)),
                    selected: _groupPicks,
                    onSelected: (_) => setState(() => _groupPicks = true),
                  ),
                ],
              ),
              const SizedBox(height: 14),
            ],
            // CALLS-PLAN §3.2: Zoom first, with its reason in one line.
            if (widget.fact['zoom'] == 'create') ...[
              OutlinedButton.icon(
                onPressed: () => _done(const FactEdit(createCall: true)),
                icon: const Icon(Icons.videocam_outlined, size: 18),
                label: const Text('Create the Zoom meeting'),
              ),
              const SizedBox(height: 4),
              Text(
                'Mimi makes it on your Zoom and keeps it in step. Recordings land in Memories. Or paste any link:',
                style: TextStyle(fontSize: MimiType.caption, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 10),
            ] else if (widget.fact['zoom'] == 'connect') ...[
              Text(
                'Connect Zoom in Profile settings and Mimi makes the meeting for you. Or paste any link:',
                style: TextStyle(fontSize: MimiType.caption, color: Colors.grey.shade700),
              ),
              const SizedBox(height: 10),
            ],
            if (_isPlace && _groupPicks)
              Text(
                'Everyone suggests places and votes, and you lock one in.',
                style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
              )
            else
              _field(),
            const SizedBox(height: 18),
            FilledButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
      ),
    );
  }
}
