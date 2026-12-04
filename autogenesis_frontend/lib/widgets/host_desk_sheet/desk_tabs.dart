part of '../host_desk_sheet.dart';

// ── THE DESK: NEEDS YOU · COMING UP · DONE (ASSISTANT-BLUEPRINT §3.3) ───────
//
// Approved draft A (desk-drafts.html, "A · tabs"; the wide screens in
// desk-wide-drafts.html). How much Mimi is handling sits on top whichever tab
// is open; under it one switch with three tabs; the desk opens on Needs you
// when something waits and on Coming up when nothing does. Ideas, the host's
// alerts and Reported and flagged are one line of links at the foot.
//
// THE SERVER DECIDES, THE DESK DRAWS. Every count, position, time and control
// below is read off the desk reply (`needs`, `coming`, `done`, `jobs`,
// `handling`); nothing is worked out here. "Open" on a wide window draws the
// same three as columns (`console`).

/// The number beside Needs you, and on the desk button: the rows that ask the
/// host to DO something – the bell's rule (`OpenDecisions.remember`). One
/// function, so the button, the tab and the bell say one number (WALK-LOG
/// journey 6: the button said 1 beside the tab's 2).
///
/// [holding]: Make it yours is up, and the rows it asks are not counted here
/// ([deskRowHeldBySetup]).
int deskNeedsCount(Map<String, dynamic>? desk, {bool holding = false}) {
  final needs = desk?['needs'];
  if (needs is! List) return (desk?['badge'] as num?)?.toInt() ?? 0;
  return needs.where((r) => r is Map && r['action'] is Map && !(holding && deskRowHeldBySetup(r))).length;
}

/// MAKE IT YOURS ASKS THESE FIRST (owner, Sep 26 2026): the page fixes Mimi
/// found and the details still missing. While the panel is up the desk leaves
/// them out ([BuildChannelService.setupHolds]); closing it hands back the ones
/// left unanswered. The ideas are held too, by their own section.
bool deskRowHeldBySetup(Map row) {
  final id = '${row['id'] ?? ''}';
  return id == 'details' || isDeskPageFix(row);
}

/// A page fix: one deterministic change to one block ("Stop asking about food
/// at RSVP?", "Hide the map?").
bool isDeskPageFix(Map row) {
  final a = row['action'];
  return '${row['id'] ?? ''}'.startsWith('shape:tidy:') && a is Map && a['kind'] == 'tidy';
}

/// The page fixes on the desk right now, in the desk's order – what Make it
/// yours shows under Fixes.
List<Map<String, dynamic>> deskPageFixes(Map<String, dynamic>? desk) {
  final needs = desk?['needs'];
  if (needs is! List) return const [];
  return [for (final r in needs) if (r is Map && isDeskPageFix(r)) Map<String, dynamic>.from(r)];
}

extension _DeskTabs on _HostDeskSheetState {
  // ── the reply, read ─────────────────────────────────────────────────────

  /// Less what Make it yours is asking while it is up ([deskRowHeldBySetup]).
  List<Map<String, dynamic>> _needs(Map<String, dynamic> desk) {
    final all = _mapList(desk['needs'] is List ? desk['needs'] : desk['rows']);
    if (!widget.svc.setupHolds) return all;
    return [for (final r in all) if (!deskRowHeldBySetup(r)) r];
  }

  /// The tab's number: the rows that ask the host to do something – the same
  /// rule the bell's "N things need you" counts by (the server's
  /// `OpenDecisions.remember`). WALK-LOG journey 4: the tab said 5 beside the
  /// bell's 3, counting Mimi's hello and an alert that had already told them.
  int _needsCount(Map<String, dynamic> desk) => desk['needs'] is List
      ? deskNeedsCount(desk, holding: widget.svc.setupHolds)
      : _needs(desk).where((r) => r['action'] is Map).length;

  List<Map<String, dynamic>> _dated(Map<String, dynamic> desk) => _mapList(_deskMap(desk, 'coming')['dated']);

  List<Map<String, dynamic>> _ifs(Map<String, dynamic> desk) => _mapList(_deskMap(desk, 'coming')['if']);

  List<Map<String, dynamic>> _doneLines(Map<String, dynamic> desk) => _mapList(desk['done']);

  /// How it went, with Run it again: Done's lead row, not a thing that needs
  /// the host (owner, Sep 29 2026).
  List<Map<String, dynamic>> _wrap(Map<String, dynamic> desk) => _mapList(desk['wrap']);

  /// A series' rounds line: what happens after each one, by itself.
  Map<String, dynamic>? _rounds(Map<String, dynamic> desk) =>
      desk['rounds'] is Map ? Map<String, dynamic>.from(desk['rounds'] as Map) : null;

  List<Map<String, dynamic>> _jobsOf(Map<String, dynamic> desk) => _mapList(desk['jobs']);

  /// The tab showing: the host's pick, else Needs you when anything waits,
  /// else Done while it leads with how the event went.
  String _currentTab(Map<String, dynamic> desk) =>
      _tab ?? (_needs(desk).isNotEmpty ? 'needs' : (_wrap(desk).isNotEmpty ? 'done' : 'coming'));

  void _selectTab(String tab) {
    if (_desk == null) return;
    if (tab == _currentTab(_desk!)) return;
    _update(() {
      _tab = tab;
      _editingRow = null;
      _focusRow = null;
    });
    FunnelClient.instance.track('desk_tab_opened', buildId: widget.svc.buildId, props: {'tab': tab});
  }

  /// Once per desk, when it first has something to show.
  void _trackOpened() {
    if (_openedTracked || _desk == null) return;
    _openedTracked = true;
    FunnelClient.instance.track('desk_opened', buildId: widget.svc.buildId, props: {
      'tab': _currentTab(_desk!),
      'frame': widget.console ? 'full' : (widget.onDismiss == null ? 'pane' : 'sheet'),
    });
  }

  void _push(Map<String, dynamic> page) => _update(() {
        _asking = false;
        _editingLine = null;
        _pages.add(page);
      });

  void _pop() => _update(() {
        _editingLine = null;
        if (_pages.isNotEmpty) _pages.removeLast();
      });

  // ── the frame ───────────────────────────────────────────────────────────

  /// Everything above the ask box: a page opened inside the desk, or the
  /// desk itself (tabs, or three columns when it is the whole desk).
  Widget _deskView(Map<String, dynamic>? desk, ScrollController? scroll) {
    if (desk == null) {
      if (_loading) {
        return const Center(
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("The desk didn't load.", style: _role(TextRole.body, color: _muted)),
            TextButton(style: _linkStyle(), onPressed: _load, child: const Text('Try again')),
          ],
        ),
      );
    }
    if (_pages.isNotEmpty) return _pageView(desk, scroll);
    if (widget.console) return _consoleView(desk);

    final tab = _currentTab(desk);
    return ListView(
      // A NEW VIEW OPENS AT ITS TOP: each tab keeps its own scroll.
      key: ValueKey('desk-tab:$tab'),
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
      children: [
        // THE TABS, AND MIMI'S JOBS ON THE SAME ROW (owner, Sep 21 2026): the
        // handling card went; its one door is the Jobs button, which reads
        // "Auto" in its own colour while every job is Mimi's. Handle it all
        // lives inside the jobs screen – it is not an everyday move.
        // ICON ONLY on this desk (owner, Sep 25 2026): this is the narrow
        // desk – the panel, the column beside a wide event – whose header
        // buttons are icons too, and every button in a frame is drawn the
        // same way. Named only on the whole desk (deskToolButton). The word
        // stays for a screen reader and in the tooltip.
        //
        // THE COLUMN BESIDE A WIDE EVENT carries it in its header instead
        // (owner, Sep 28 2026 – up a row, where the header had room), and the
        // switch runs the full width.
        if (widget.autopilotInHeader)
          _tabBar(desk)
        else
          Row(
            children: [
              Expanded(child: _tabBar(desk)),
              const SizedBox(width: 8),
              _JobsPill(
                tokens: _t,
                auto: _allMimi(desk),
                compact: true,
                onTap: () => _push(const {'kind': 'jobs'}),
              ),
            ],
          ),
        const SizedBox(height: 12),
        ...switch (tab) {
          'coming' => _comingBody(desk),
          'done' => _doneBody(desk),
          _ => _needsBody(desk),
        },
        const SizedBox(height: 8),
        _footLinks(desk),
      ],
    );
  }

  /// THE WHOLE DESK on a wide window: the three tabs as columns, so what Mimi
  /// plans and what waits on the host are read together.
  Widget _consoleView(Map<String, dynamic> desk) {
    // THREE LEVELS (DESIGN-SYSTEM pattern 1): the column's title, then its
    // one card's group labels, then rows – the Rundown's shape (draft A,
    // Sep 28 2026).
    Widget column(String title, int? count, List<Widget> body) => ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 12),
              child: Text(
                count != null && count > 0 ? '$title · $count' : title,
                style: _role(TextRole.section).copyWith(fontSize: MimiType.panelTitle, letterSpacing: -0.3),
              ),
            ),
            ...body,
          ],
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The Jobs button is on the title row above (showHostDeskFull).
          const SizedBox(height: 4),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Reported and flagged under the Needs you card, as Done's
                // link sits under its own (draft A, Sep 28 2026 – it sat at
                // the foot of the whole desk).
                Expanded(child: column('Needs you', _needsCount(desk), [..._needsBody(desk), _footLinks(desk)])),
                const SizedBox(width: 22),
                Expanded(child: column('Coming up', _dated(desk).where((l) => l['state'] != 'stopped').length, _comingBody(desk))),
                const SizedBox(width: 22),
                Expanded(child: column('Done', null, _doneBody(desk))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── how much Mimi is handling ─────────────────────────────────────────

  /// Is every job Mimi can do hers? (The Jobs button reads "Auto".)
  bool _allMimi(Map<String, dynamic> desk) => _deskMap(desk, 'handling')['all'] == true;

  /// "Mimi handles 3 jobs · asks you first about 5 · 1 off" – the top of the
  /// jobs screen, where the handling card's counts went.
  String _handlingLine(Map<String, dynamic> desk) {
    final h = _deskMap(desk, 'handling');
    final handle = (h['handle'] as num?)?.toInt() ?? 0;
    final ask = (h['ask'] as num?)?.toInt() ?? 0;
    final off = (h['off'] as num?)?.toInt() ?? 0;
    if (h['all'] == true) return "Mimi's handling every job she can";
    return [
      if (handle > 0) 'Mimi handles $handle',
      if (ask > 0) handle > 0 ? 'asks you first about $ask' : 'Mimi asks you first about $ask',
      if (off > 0) '$off off',
    ].join(' · ');
  }

  // ── the tabs ────────────────────────────────────────────────────────────

  /// THE HOUSE SWITCH in the event's colours ([MimiSwitch]). Every label
  /// always shows, with its count – a count with no name is a riddle – and at
  /// a large text size the strip scrolls rather than shrinking a label.
  Widget _tabBar(Map<String, dynamic> desk) {
    final needs = _needsCount(desk);
    final coming = _dated(desk).where((l) => l['state'] != 'stopped').length;
    return MimiSwitch<String>(
      value: _currentTab(desk),
      expand: true,
      tokens: _t,
      onChanged: _selectTab,
      segments: [
        MimiSegment('needs', 'Needs you', count: needs, dim: needs == 0, urgent: true),
        MimiSegment('coming', 'Coming up', count: coming),
        const MimiSegment('done', 'Done'),
      ],
    );
  }

  // ── Needs you ───────────────────────────────────────────────────────────

  /// Live on the service: ideas and accepted adds arrive after the desk has
  /// drawn, and which sections are empty – so their order – moves with them.
  List<Widget> _needsBody(Map<String, dynamic> desk) => [
        ListenableBuilder(
          listenable: widget.svc,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: _needsSections(desk),
          ),
        ),
      ];

  List<Widget> _needsSections(Map<String, dynamic> desk) {
    // Only what asks the host to DO something (the bell's rule, WALK-LOG
    // journey 4). The rows that were only worth knowing – an alert that
    // already told them, Mimi's hello, a holiday that day – had a "Good to
    // know" section of their own until the owner ruled it out (Sep 25 2026:
    // "it doesn't seem useful"); the server no longer sends them, and this
    // keeps them off the desk if an older reply does.
    final all = _needs(desk);
    final rows = [for (final r in all) if (r['action'] is Map) r];
    // Ideas are every host's (UX-AUDIT-12: co-hosts change the page too).
    final ideasOn = widget.svc.isHost;
    // Make it yours offered them while it was up (the section said "In Make
    // it yours for now"); since Sep 29 2026 it shows the catalogue alone
    // (owner: no add rows there), so the ideas stay here, the one list,
    // panel up or not.
    final hasIdeas = ideasOn && (widget.svc.additions.isNotEmpty || widget.svc.pendingAdds.isNotEmpty);
    final anything = rows.isNotEmpty || hasIdeas;

    // ONE CARD, EVERY GROUP ALWAYS IN IT (owner, Sep 25 2026: "all sections
    // on the desk should be like that"; one card, draft A, Sep 28 2026) – the
    // groups with something in them first, in the default order, the empty
    // ones after, each saying what would be there. The column's own title
    // names the first group, so what waits on the host leads unlabelled; a
    // group anywhere else wears its label. The same rule as Coming up.
    final groups = <(bool, List<Widget> Function(bool first))>[
      (
        rows.isNotEmpty,
        // Left out when the whole column is empty: the star says it.
        (first) => !anything ? const [] : [
          // "To decide" (owner, Sep 27 2026): under a column called Needs
          // you, "Waiting on you" read as the same title twice.
          if (!first) MimiGroupLabel('To decide', tokens: _t),
          if (rows.isEmpty)
            _emptyRow(Icons.check, 'Nothing needs you right now', 'Anything Mimi needs you to decide or send shows here.')
          else
            for (final r in rows) _needRow(context, desk, r),
        ],
      ),
      // IDEAS (owner, Sep 25 2026): in this column, not behind a link at the
      // foot. Filled, they keep their own group names ("Add to Plans", "Add
      // to Memories" – owner, Sep 25 2026).
      if (ideasOn)
        (
          hasIdeas,
          (first) => hasIdeas
              ? _ideaGroups(all)
              : [
                  MimiGroupLabel('Ideas', tokens: _t),
                  _emptyRow(Icons.auto_awesome_outlined, 'No ideas right now', 'Things Mimi thinks would fit this event show here, each one a tap to add.'),
                ],
        ),
    ];
    final ordered = [...groups.where((g) => g.$1), ...groups.where((g) => !g.$1)];
    // NOTHING NEEDS YOU is one of the star's three big moments: Mimi, calm,
    // breathing, over the line that says so. It is the whole column's moment,
    // so it is drawn when the WHOLE column is empty, and the decisions' own
    // empty row goes; beside anything else it is an ordinary empty row.
    final card = [for (final (i, g) in ordered.indexed) ...g.$2(i == 0)];

    return [
      if (!anything)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
          child: Column(
            children: [
              const MimiStar(size: 112),
              const SizedBox(height: 14),
              Text(
                'Nothing needs you right now',
                textAlign: TextAlign.center,
                style: _role(TextRole.section),
              ),
              const SizedBox(height: 4),
              Text(
                _dated(desk).isNotEmpty ? "What Mimi's doing next is under Coming up." : 'Mimi will tell you if anything changes.',
                textAlign: TextAlign.center,
                style: _role(TextRole.body, color: _muted),
              ),
            ],
          ),
        ),
      if (card.isNotEmpty) _houseCard(card),
      if (rows.isNotEmpty && desk['footnote'] != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text('${desk['footnote']}', style: _role(TextRole.rowLine)),
        ),
    ];
  }

  /// The row a notification turned the desk to, tinted in the event's ink.
  Widget _focused(Map<String, dynamic> r, Widget row) => '${r['id']}' == _focusRow
      ? DecoratedBox(key: ValueKey('desk-focus-${r['id']}'), decoration: BoxDecoration(color: _ink.withValues(alpha: 0.08)), child: row)
      : row;

  Widget _needRow(BuildContext context, Map<String, dynamic> desk, Map<String, dynamic> r) =>
      _focused(r, _needRowBody(context, desk, r));

  Widget _needRowBody(BuildContext context, Map<String, dynamic> desk, Map<String, dynamic> r) {
    if (deskRowQuestion(r)) return _questionRow(r);
    if (deskRowSendable(r)) return _sayRow(r);
    // THE SETUP STRIP LIVES HERE: a missing day or place is one tap to fill,
    // on the row that says it is missing.
    // THE PILL UNDER THE WORDS (draft A, Sep 28 2026): beside them, in a
    // third of a wide window, it cut the explanation to "the page reads the
    // sa…". The Send and Answer rows already carried theirs there.
    if (r['id'] == 'details' && _missingFacts(desk).isNotEmpty) {
      return _row(context, r, below: _factChips(_missingFacts(desk)), actionsBelow: true);
    }
    return _row(context, r, actionsBelow: true);
  }

  /// A row that SAYS something: its exact words and who gets them, sendable
  /// from here. ONE CONTROL AND A ✕ (pattern 6, Sep 27 2026): Send is the
  /// row's pill; the words are their own Edit (tap them, or the pencil on
  /// them); Not now is the ✕ every put-down row wears. It was a cluster of
  /// three buttons, one filled.
  Widget _sayRow(Map<String, dynamic> r) {
    final id = '${r['id']}';
    final editing = _editingRow == id;
    final busy = _busy.contains(id);
    final words = '${r['words'] ?? ''}';
    void edit() => _update(() {
          _editingRow = id;
          _rowEdit.text = words;
        });

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _iconBubble('${r['icon'] ?? ''}', primary: false),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${r['title'] ?? ''}', style: _role(TextRole.rowTitle)),
                const SizedBox(height: 8),
                if (editing)
                  _editField(_rowEdit)
                else
                  Semantics(
                    button: true,
                    label: 'Edit the words',
                    child: InkWell(
                      key: ValueKey('desk-say-edit-$id'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: busy ? null : edit,
                      child: Stack(
                        children: [
                          _wordsBox(words),
                          Positioned(
                            right: 6,
                            top: 6,
                            child: Icon(Icons.edit_outlined, size: 15, color: _muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                if ('${r['to'] ?? ''}'.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('To ${r['to']}', style: _role(TextRole.caption)),
                  ),
                // Named on the row already when there are a handful.
                if (!_namedOnRow(r)) _whoLine({...r, 'key': id}),
                const SizedBox(height: 9),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      style: _pillStyle(),
                      onPressed: busy ? null : () => _sendSay(r, editing ? _rowEdit.text : words, edited: editing && _rowEdit.text.trim() != words.trim()),
                      child: busy ? _spinner() : const Text('Send'),
                    ),
                    if (editing)
                      TextButton(style: _linkStyle(), onPressed: busy ? null : () => _update(() => _editingRow = null), child: const Text('Cancel')),
                  ],
                ),
              ],
            ),
          ),
          if (r['family'] != null && !editing)
            _circleButton(
              icon: Icons.close,
              size: 30,
              tooltip: 'Not now',
              onPressed: busy ? null : () => _dismiss(r),
            ),
        ],
      ),
    );
  }

  /// A guest's question: private (only the hosts can see it) or on the
  /// event's Q&A box. The host answers in their own words on its page.
  Widget _questionRow(Map<String, dynamic> r) {
    final who = deskRowAsker(r);
    final ready = '${r['words'] ?? ''}'.trim().isNotEmpty;
    final private = (_deskMap(r, 'action')['verb']) == 'reply_private';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _iconBubble('hand', primary: false),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  private ? '${who ?? 'A guest'} asked you: “${deskRowQuestionText(r)}”' : 'Asked on your event: “${deskRowQuestionText(r)}”',
                  maxLines: _lines(4),
                  overflow: TextOverflow.ellipsis,
                  style: _role(TextRole.rowTitle),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (private && _viaLabel(_deskMap(_deskMap(r, 'action'), 'args')['via']).isNotEmpty)
                      _viaLabel(_deskMap(_deskMap(r, 'action'), 'args')['via']),
                    if (private)
                      _viaLabel(_deskMap(_deskMap(r, 'action'), 'args')['via']).isEmpty ? 'Only you can see it' : 'only you can see it'
                    else
                      'Everyone who opens the event sees the answer',
                    if (ready) 'your saved answer is ready',
                  ].join(' · '),
                  style: _role(TextRole.rowLine),
                ),
                const SizedBox(height: 9),
                FilledButton(
                  style: _pillStyle(),
                  onPressed: () => _openAnswer(r),
                  child: Text(who == null ? 'Answer' : 'Answer $who'),
                ),
              ],
            ),
          ),
          // Not now: the ✕ every put-down row wears (pattern 6).
          if (r['family'] != null)
            _circleButton(icon: Icons.close, size: 30, tooltip: 'Not now', onPressed: () => _dismiss(r)),
        ],
      ),
    );
  }

  void _openAnswer(Map<String, dynamic> r) {
    _answerEdit.text = '${r['words'] ?? ''}';
    // Words that came from a saved answer are saved already – and on the
    // event's Q&A box they are in Mimi's voice, which saving would wrap twice.
    _saveAnswer = '${r['words'] ?? ''}'.trim().isEmpty;
    _push({'kind': 'answer', 'row': r});
  }

  /// Send a Needs-you row (its words, or the host's rewrite). The confirms a
  /// server row carries (a date move, Run it again) still run here first.
  /// True when it went.
  Future<bool> _sendSay(Map<String, dynamic> r, String text, {bool edited = false, Map<String, String>? saveAnswer}) async {
    final id = '${r['id']}';
    final a = _deskMap(r, 'action');
    final messenger = ScaffoldMessenger.of(context);
    if (a['owner_only'] == true && !widget.svc.isOwner) {
      messenger.showSnackBarCapped(const SnackBar(content: Text('Only the owner can do that one.')));
      return false;
    }
    final confirm = a['confirm'];
    if (confirm is Map && confirm['choose_people'] != true) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${confirm['title'] ?? 'Are you sure?'}'),
          content: Text('${confirm['body'] ?? ''}', style: _role(TextRole.body)),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('${confirm['ok'] ?? 'Send'}')),
          ],
        ),
      );
      if (ok != true || !mounted) return false;
    }

    var sent = false;
    _update(() => _busy.add(id));
    try {
      final reply = await sendDeskRow(widget.svc, r, text, door: 'desk', edited: edited, saveAnswer: saveAnswer);
      sent = true;
      if (!mounted) return true;
      final next = reply['next'];
      final nextAction = (next is Map && next['action'] is Map) ? Map<String, dynamic>.from(next['action'] as Map) : null;
      messenger.showSnackBarCapped(
        SnackBar(
          content: Text(reply['summary']?.toString() ?? 'Sent.'),
          duration: Duration(seconds: nextAction == null ? 4 : 8),
          action: nextAction == null
              ? null
              : SnackBarAction(
                  label: '${(next as Map)['label'] ?? 'Next'}',
                  onPressed: () {
                    if (mounted) _tap({'id': r['id'], 'title': r['title'], 'action': nextAction});
                  },
                ),
        ),
      );
      _update(() {
        if (_editingRow == id) _editingRow = null;
      });
    } catch (e) {
      if (!mounted) return false;
      messenger.showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
    } finally {
      _update(() => _busy.remove(id));
    }
    _load();
    return sent;
  }

  // ── Coming up ───────────────────────────────────────────────────────────

  /// THE SAME SHAPE AS NEEDS YOU AND THE RUNDOWN (draft A, Sep 28 2026): one
  /// card, its groups small-caps labels at ONE level – the host's own alerts
  /// and automations first (owner, Sep 29 2026), then the days, then "If it
  /// happens". (Until Sep 27 it was GOING OUT › TOMORROW,
  /// two levels of small caps; then section titles over a card each, which
  /// read as a second title under the column's.) Each rule opens its job,
  /// where the host picks what Mimi does and changes her words.
  List<Widget> _comingBody(Map<String, dynamic> desk) {
    final dated = _dated(desk);
    final ifs = _ifs(desk);
    final mine = _mine(desk);
    final rounds = _rounds(desk);
    final later = _deskMap(desk, 'coming')['first_later'];
    final firstLater = later is Map ? DateTime.tryParse('${later['at'] ?? ''}')?.toLocal() : null;

    // THREE GROUPS, ALWAYS SHOWN, IN ONE CARD (owner, Sep 25 2026; one card,
    // draft A, Sep 28 2026): an empty one says what would be there, so a host
    // learns what the column is for before anything is in it. The ones with
    // something in them come first, in the default order; the empty ones
    // follow, in the same order. What goes out is named by its days, the
    // same level as "If it happens" – there is no "Going out" over them
    // unless nothing is dated yet. (The Preview row that led this card is the
    // header's Preview button now – DeskPreviewButton.)
    final byDay = dated.isNotEmpty && desk['writing_words'] != true;
    final sections = <(bool, List<Widget>)>[
      (
        dated.isNotEmpty,
        [
          if (byDay)
            for (final (day, lines) in _byDay(dated, 'at')) ...[
              _dayLabel(day),
              for (final l in lines) _lineRow(l),
            ]
          else ...[
            MimiGroupLabel('Going out', tokens: _t),
            // LLM-CALLS-PLAN D: Mimi is still writing this event's messages in
            // its own voice – the group waits under one line until she is
            // done (the `words_voiced` push re-reads the desk).
            if (desk['writing_words'] == true)
              _emptyRow(
                Icons.edit_note,
                "Mimi is writing this event's messages",
                "In your event's own voice – what goes out, and when, shows here in a few seconds.",
              )
            // WALK-LOG journey 7: "Nothing scheduled yet" sat above a Preview
            // of four scheduled messages – they were past this list's two
            // weeks. The server sends the first one when the fortnight is empty.
            else if (firstLater != null)
              _emptyRow(
                Icons.event_available,
                'Nothing in the next two weeks',
                'The first message goes ${deskDayLabel(firstLater)} – it shows here with its time before it goes.',
              )
            else
              _emptyRow(
                Icons.event_available,
                'Nothing scheduled yet',
                'When Mimi or the countdown has something to send, it shows here with its time – before it goes.',
              ),
          ],
        ],
      ),
      (
        ifs.isNotEmpty,
        [
          MimiGroupLabel('If it happens', tokens: _t),
          if (ifs.isEmpty)
            _emptyRow(
              Icons.tune,
              'Nothing waiting on something to happen',
              "What Mimi does when something happens – a seat opening, rain on the day – shows here once one of her jobs is on.",
              onTap: () => _push(const {'kind': 'jobs'}),
            )
          else
            for (final i in ifs) _ifRow(i),
        ],
      ),
      // THE SERIES' ROUNDS (Sep 29 2026): what the platform does after each
      // one happens by itself, so it is Coming up's – it sat in Needs you as
      // "Meeting 3 · Change" and reached the home as a thing to decide.
      if (rounds != null)
        (
          true,
          [
            MimiGroupLabel('${rounds['group'] ?? 'Rounds'}', tokens: _t),
            _row(context, rounds, actionsBelow: true),
          ],
        ),
    ];

    // AUTOMATIONS LEAD (owner, Sep 29 2026): what the host set up is the
    // group they come here to change, so it is first whether or not it has
    // anything in it – and its Add is on its title, the group's main action,
    // not a row of the list. Empty, it teaches the box: its example goes in
    // the box.
    final mineGroup = <Widget>[
      MimiGroupLabel(
        'Your alerts and automations',
        tokens: _t,
        trailing: TextButton.icon(
          key: const ValueKey('desk-add-automation'),
          style: _linkStyle(padding: const EdgeInsets.symmetric(horizontal: 8)),
          onPressed: _startWatch,
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add'),
        ),
      ),
      if (mine.isEmpty)
        _emptyRow(
          Icons.add_alert_outlined,
          'Nothing set up yet',
          'Try “${_setUpExample(desk)}”.',
        )
      else
        for (final r in mine) _mineRow(r),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          style: _linkStyle(),
          onPressed: () async {
            final saved = await pushEventPanelPage<bool>(
              context, (_) => EventAlertForm(svc: widget.svc),
            );
            if (saved == true && mounted) await _load();
          },
          child: const Text('Set up an alert manually'),
        ),
      ),
    ];

    return [
      _houseCard([
        ...mineGroup,
        for (final s in sections.where((s) => s.$1)) ...s.$2,
        for (final s in sections.where((s) => !s.$1)) ...s.$2,
      ]),
    ];
  }

  /// This event's own "when…" example from the box's rotation, when it has
  /// one, so the empty row and the box teach the same sentence.
  String _setUpExample(Map<String, dynamic> desk) {
    final hints = desk['hints'] is List ? (desk['hints'] as List).map((e) => '$e') : const Iterable<String>.empty();
    return hints.firstWhere((h) => h.startsWith('When '), orElse: () => hints.firstWhere((h) => h.startsWith('Tell me '), orElse: () => 'When 20 people are going, close RSVPs'));
  }

  /// A section's empty state: what would be here. Tappable only where the tap
  /// leads somewhere useful.
  Widget _emptyRow(IconData icon, String title, String detail, {VoidCallback? onTap}) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _dot(icon, size: 30),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: _role(TextRole.rowTitle, color: _muted)),
                    const SizedBox(height: 2),
                    Text(detail, style: _role(TextRole.rowLine)),
                  ],
                ),
              ),
              if (onTap != null) Icon(Icons.chevron_right, size: 18, color: _outline),
            ],
          ),
        ),
      );


  Widget _ifRow(Map<String, dynamic> i) {
    final job = '${i['job'] ?? ''}';
    return InkWell(
      onTap: job.isEmpty ? null : () => _push({'kind': 'job', 'id': 'watch:$job', 'when': '${i['when'] ?? ''}'}),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _dot(_jobIcon(job), size: 30),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${i['when'] ?? ''}', style: _role(TextRole.rowTitle)),
                  const SizedBox(height: 2),
                  Text(
                    job == 'questions' && _desk?['answers_saved'] is num
                        ? '${i['then'] ?? ''} · ${_desk!['answers_saved']} saved'
                        : '${i['then'] ?? ''}',
                    style: _role(TextRole.rowLine),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: _outline),
          ],
        ),
      ),
    );
  }

  /// Lines grouped under their day, in the order given (the server sorts).
  List<(DateTime, List<Map<String, dynamic>>)> _byDay(List<Map<String, dynamic>> lines, String field) {
    final out = <(DateTime, List<Map<String, dynamic>>)>[];
    for (final l in lines) {
      final t = DateTime.tryParse('${l[field] ?? ''}')?.toLocal();
      if (t == null) continue;
      final day = DateTime(t.year, t.month, t.day);
      if (out.isNotEmpty && out.last.$1 == day) {
        out.last.$2.add(l);
      } else {
        out.add((day, [l]));
      }
    }
    return out;
  }

  /// A day, written as the Rundown writes it ("Mon 5 Oct").
  Widget _dayLabel(DateTime day) => MimiGroupLabel(listDayLabel(day), tokens: _t);

  /// Who a line goes to and who sends it, in the host's words.
  String _lineSub(Map<String, dynamic> l) {
    final n = l['recipients'];
    final audience = '${l['audience'] ?? ''}';
    final to = n is num && n > 0
        ? (audience == 'everyone coming' ? 'To the ${n.toInt()} coming' : 'To ${n.toInt()} ${n == 1 ? 'person' : 'people'}')
        : (audience.isEmpty ? '' : 'To $audience');
    final by = switch ('${l['by'] ?? ''}') {
      'countdown' => 'the countdown',
      'you' => 'you wrote it',
      'host' => '${l['by_name'] ?? 'another host'} wrote it',
      // The page's own schedule (walk, Journey 36): built in, not Mimi's.
      'event' => 'built into your event',
      _ => 'Mimi sends it',
    };
    return [if (to.isNotEmpty) to, if (l['edited'] == true) 'your words' else by].join(' · ');
  }

  /// [_lineSub] for a Done row, whose sender is said once on its own.
  String _doneSub(Map<String, dynamic> l) {
    final s = _lineSub(l).replaceAll(' · Mimi sends it', '').replaceAll(' · the countdown', '');
    return (s == 'Mimi sends it' || s == 'the countdown') ? '' : s;
  }

  String _lineTitle(Map<String, dynamic> l) {
    if (l['kind'] == 'yours') {
      final w = '${l['words'] ?? ''}'.trim();
      final quoted = '“${w.length > 44 ? '${w.substring(0, 44).trimRight()}…' : w}”';
      // Scheduled from the chat: it lands there, as the host.
      // A co-host's reads as theirs – it goes under their name.
      final whose = l['by'] == 'host' ? "${l['by_name'] ?? 'Another host'}'s message" : 'Your message';
      return l['channel'] == 'chat' ? '$whose in the chat: $quoted' : '$whose: $quoted';
    }
    return withoutLeadingEmoji('${l['title'] ?? 'A message'}');
  }

  /// ONE ROW EVERYWHERE (draft A, Sep 28 2026): the job's icon, the title,
  /// and the time first on the muted line – as the Rundown's Coming up and
  /// this desk's Done draw theirs. It led with the time in a gutter of its
  /// own.
  Widget _lineRow(Map<String, dynamic> l) {
    final at = DateTime.tryParse('${l['at'] ?? ''}');
    final stopped = l['state'] == 'stopped';
    return InkWell(
      onTap: () => _push({'kind': 'line', 'key': '${l['key']}'}),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A message a host wrote is theirs – the megaphone it came from.
            _dot(l['kind'] == 'yours' ? Icons.campaign_outlined : _jobIcon('${l['job'] ?? ''}'), size: 30),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _lineTitle(l),
                    style: _role(TextRole.rowTitle, color: stopped ? _muted : null).copyWith(
                      decoration: stopped ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    [if (at != null) listClock(at), stopped ? "Stopped – it won't go this time" : _lineSub(l)].where((s) => s.isNotEmpty).join(' · '),
                    style: _role(TextRole.rowLine),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: _outline),
          ],
        ),
      ),
    );
  }

  // ── Done ────────────────────────────────────────────────────────────────

  List<Widget> _doneBody(Map<String, dynamic> desk) {
    final lines = _doneLines(desk);
    final wrap = _wrap(desk);
    return [
      // ONE CARD, its days as labels – the other two columns' shape (draft
      // A, Sep 28 2026; it sat under a "Sent" title that repeated "Done").
      _houseCard([
        // HOW IT WENT LEADS (owner, Sep 29 2026): what the event came to, and
        // Run it again – it was a Needs you row, and so a thing to decide on
        // the home, days after the event.
        for (final r in wrap) _focused(r, _row(context, r, actionsBelow: true)),
        if (lines.isEmpty)
          _emptyRow(
            Icons.check,
            'Nothing yet',
            'Everything that goes out shows here – what Mimi sends, and what you and your co-hosts send – with who sent it.',
          )
        else
          for (final (day, group) in _byDay(lines, 'sent_at')) ...[
            _dayLabel(day),
            for (final l in group) _doneRow(l),
          ],
      ]),
      // On the left, as the foot's other link is (walk, Sep 28 2026: one sat
      // centred under Done, the other left under Needs you).
      Align(
        alignment: Alignment.centerLeft,
        child: _footLink('Everything that happened on this event', _openActivity),
      ),
      // A HOST'S OWN SENDS ARE ROWS ABOVE (MESSAGES-PLAN, owner Sep 25 2026),
      // beside Mimi's and marked with who sent them – not a separate "sent to
      // some guests" list behind a link.
    ];
  }

  Widget _doneRow(Map<String, dynamic> l) {
    final at = DateTime.tryParse('${l['sent_at'] ?? ''}');
    final result = '${l['result'] ?? ''}'.trim();
    final measured = '${l['measured'] ?? ''}'.trim();
    final undo = l['undo'] is Map ? Map<String, dynamic>.from(l['undo'] as Map) : null;
    final fixable = l['fixable'] == true && widget.svc.isHost;
    // WHO SENT IT, on every row (MESSAGES-PLAN): a host's own send says so
    // in its result ("Sent by Sam"); Mimi's and the countdown's say theirs.
    final byWho = switch ('${l['by'] ?? ''}') {
      'mimi' => 'by Mimi',
      'countdown' => 'by the countdown',
      _ => null,
    };
    // The time first, as on Coming up (draft A, Sep 28 2026).
    final sub = [
      if (at != null) listClock(at),
      // Who sent it is said once, by [byWho] (walk, Journey 35: "To everyone
      // coming · the countdown · by the countdown").
      if (result.isNotEmpty) result else if (_doneSub(l).isNotEmpty) _doneSub(l),
      ?byWho,
      if (l['edited'] == true) l['by'] == 'host' ? 'edited' : 'fixed',
    ].join(' · ');

    // Every line opens what Mimi did (the words, to whom, what came of it);
    // Fix goes straight to the words.
    return InkWell(
      onTap: l['state'] == 'sent' && l['job'] != 'shape' ? () => _push({'kind': 'fix', 'line': l, 'fixing': false}) : null,
      child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _dot(_jobIcon('${l['job'] ?? ''}'), size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${l['title'] ?? ''}', style: _role(TextRole.rowTitle)),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(sub, style: _role(TextRole.rowLine)),
                ],
                // CHECKBACK: what came of it, where the platform can count an
                // answer – never a verdict.
                if (measured.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    // The status green: a meaning, so not the event's colour.
                    child: Text(measured, style: _role(TextRole.caption, color: _JobsPill._autoGreen).copyWith(fontWeight: FontWeight.w700)),
                  ),
              ],
            ),
          ),
          if (fixable)
            FilledButton(style: _pillStyle(height: 32), onPressed: () => _push({'kind': 'fix', 'line': l, 'fixing': true}), child: const Text('Fix'))
          else if (undo != null && widget.svc.isHost)
            TextButton(style: _linkStyle(), onPressed: () => _undo(undo), child: const Text('Undo')),
        ],
      ),
      ),
    );
  }

  // ── the foot ────────────────────────────────────────────────────────────

  /// Everything reported or flagged, at the foot of every tab. (Until Sep 25
  /// 2026 this line also held "Ideas", now in Needs you, and "Your alerts",
  /// now a group under Coming up with the host's automations.)
  Widget _footLinks(Map<String, dynamic> desk) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.svc.reviewCount,
      // Only while something waits (owner, Oct 1 2026): the review sheet
      // holds what is still to decide and nothing else, so on a new event the
      // link opened an empty sheet under every tab.
      builder: (context, reported, _) => reported <= 0 ? const SizedBox.shrink() : Wrap(
        spacing: 14,
        runSpacing: 0,
        children: [
          _footLink('Reported and flagged ($reported)', () async {
            await showReviewSheet(context, widget.svc, tokens: widget.tokens);
            if (mounted) _load();
          }),
        ],
      ),
    );
  }

  // ── small pieces ────────────────────────────────────────────────────────

  /// A link that sits beside its neighbours (the house `_jobLink` aligns
  /// itself left, which takes a whole line inside a Wrap).
  Widget _footLink(String label, VoidCallback onTap) => TextButton(
        style: _linkStyle(padding: EdgeInsets.zero).copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 32))),
        onPressed: onTap,
        child: Text(label),
      );

  Widget _wordsBox(String words) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
        decoration: BoxDecoration(
          color: _ground.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _border),
        ),
        child: Text('“$words”', style: _role(TextRole.body)),
      );

  Widget _editField(TextEditingController c, {String? hint}) => TextField(
        controller: c,
        autofocus: true,
        minLines: 2,
        maxLines: 7,
        maxLength: 1000,
        textCapitalization: TextCapitalization.sentences,
        style: _role(TextRole.body),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          filled: true,
          fillColor: _cardFill,
          counterText: '',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _field)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: _field)),
        ),
      );

  /// "with their RSVP" / "in reply to your email" – how a private question
  /// reached the host (the drafts say it; the server sends `via`).
  String _viaWords(Object? via) => switch ('$via') {
        'rsvp_note' => ', with their RSVP',
        'email_reply' => ', replying to your email',
        _ => '',
      };

  String _viaLabel(Object? via) => switch ('$via') {
        'rsvp_note' => 'With their RSVP',
        'email_reply' => 'Replying to your email',
        _ => '',
      };

  /// The row's "To …" already names everyone (a handful, from the server).
  bool _namedOnRow(Map<String, dynamic> r) {
    final who = _deskMap(r, 'who');
    final names = who['names'] is List ? (who['names'] as List) : const [];
    return names.isNotEmpty && names.length <= 4 && (who['more'] as num? ?? 0) == 0;
  }

  Widget _spinner() => SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: _onInk));

  /// A job's icon, for Coming up's "if it happens" and Done.
  IconData _jobIcon(String job) => switch (job) {
        'chase' || 'maybes' || 'guests' || 'invites' => Icons.people_outline,
        'arrival' => Icons.place_outlined,
        'waitlist' => Icons.event_seat_outlined,
        'questions' => Icons.chat_bubble_outline,
        // A host's own message (MESSAGES-PLAN): the megaphone it came from.
        'host_send' => Icons.campaign_outlined,
        'transport' => Icons.directions_car_outlined,
        'coverage' || 'nudge' => Icons.restaurant_outlined,
        'weather' => Icons.umbrella_outlined,
        'arc' || 'roundup' => Icons.event_available,
        'announce' => Icons.campaign_outlined,
        'asks' => Icons.help_outline,
        'met' || 'shortfall' => Icons.flag_outlined,
        // The page itself – the star says WHO elsewhere, not what.
        'shape' => Icons.dashboard_customize_outlined,
        'yours' => Icons.send_outlined,
        _ => Icons.send_outlined,
      };
}

/// MIMI'S JOBS, AS ONE BUTTON: an everyday pill with the jobs glyph – it only
/// opens a page, so it does not wear the fill of a main action (DESIGN-SYSTEM
/// rule 3, Sep 27 2026) – or, while every job is Mimi's, green and saying
/// "Auto": that fill is a status, and a status is worth the weight. The same
/// button on the desk's tab row and on the whole desk's title row.
class _JobsPill extends StatelessWidget {
  const _JobsPill({required this.tokens, required this.auto, required this.onTap, this.compact = false, this.size = 36});

  /// The round button's size, compact.
  final double size;

  final DesignTokens? tokens;
  final bool auto;
  final VoidCallback onTap;

  /// Just the glyph in the round button, for a narrow desk. The word stays
  /// for a screen reader and in the tooltip.
  final bool compact;

  // The status green the desk already uses for "on track" – a meaning, so it
  // does not take the event's colours.
  static const _autoGreen = kMimiGood;

  @override
  Widget build(BuildContext context) {
    var style = eventPanelPillStyle(tokens, compact: true, house: context.house);
    if (auto) {
      style = style.copyWith(
        backgroundColor: const WidgetStatePropertyAll(_autoGreen),
        foregroundColor: const WidgetStatePropertyAll(Colors.white),
      );
    }
    // Every job Mimi's: her face on the button. Otherwise the jobs glyph.
    final Widget icon = auto ? const MimiStar(size: 20) : const Icon(Icons.tune, size: 16);
    // AUTOPILOT (owner, Sep 27 2026 – "Jobs" wasn't a word a host looks for).
    final word = auto ? 'Auto' : 'Autopilot';
    return Tooltip(
      message: auto ? 'Autopilot is handling everything – tap to change' : 'Autopilot',
      child: compact
          ? Semantics(
              button: true,
              label: word,
              excludeSemantics: true,
              // The node carries the tap itself (WALK-LOG journey 7).
              onTap: onTap,
              child: FilledButton(
                style: style.copyWith(
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  minimumSize: WidgetStatePropertyAll(Size(size, size)),
                  fixedSize: WidgetStatePropertyAll(Size(size, size)),
                  // In a header it is the round buttons' true size, not the
                  // row density's.
                  visualDensity: size == 36 ? null : VisualDensity.standard,
                  tapTargetSize: size == 36 ? null : MaterialTapTargetSize.shrinkWrap,
                  shape: const WidgetStatePropertyAll(CircleBorder()),
                ),
                onPressed: onTap,
                child: icon,
              ),
            )
          : FilledButton.icon(style: style, onPressed: onTap, icon: icon, label: Text(word)),
    );
  }
}
