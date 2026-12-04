part of '../host_desk_sheet.dart';

// ── WHAT OPENS INSIDE THE DESK ──────────────────────────────────────────────
//
// A planned send, something Mimi did, a question being answered, the jobs,
// the saved answers: each opens IN the desk,
// with a back arrow to where the host was (desk-wide-drafts.html). On a
// device the desk is already a panel, so this reads as a page pushed onto
// it; on a wide window it keeps the event in view, where a panel from the
// right landed on top of the column it came from and dimmed everything else.

extension _DeskPages on _HostDeskSheetState {
  Widget _pageView(Map<String, dynamic> desk, ScrollController? scroll) {
    final page = _pages.last;
    final kind = '${page['kind']}';
    final back = switch (kind) {
      'line' => 'Coming up',
      'fix' => 'Done',
      'answer' => 'Needs you',
      'answers' => 'Autopilot',
      'job' => 'Coming up',
      _ => _pages.length > 1 ? 'Back' : 'The desk',
    };

    final List<Widget> body = switch (kind) {
      'line' => _linePage(desk, '${page['key']}'),
      'fix' => _fixPage(page),
      'answer' => _answerPage(_deskMap(page, 'row')),
      'jobs' => _jobsPage(desk),
      'job' => _oneJobPage(desk, '${page['id']}', '${page['when'] ?? ''}'),
      'answers' => [_SavedAnswersPage(svc: widget.svc, tokens: _t)],
      _ => const <Widget>[],
    };

    final list = ListView(
      key: ValueKey('desk-page:${_pages.length}:$kind'),
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: _linkStyle(padding: const EdgeInsets.symmetric(horizontal: 4)),
            onPressed: _pop,
            icon: const Icon(Icons.arrow_back, size: 16),
            label: Text(back, style: const TextStyle(fontSize: MimiType.body)),
          ),
        ),
        const SizedBox(height: 6),
        ...body,
      ],
    );
    // THE WHOLE DESK: a page is one column, not stretched across the window.
    return widget.console
        ? Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: list))
        : list;
  }

  Widget _pageTitle(String title, {String? sub, IconData? icon, Widget? lead}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            if (lead != null) ...[lead, const SizedBox(width: 12)] else if (icon != null) ...[_dot(icon), const SizedBox(width: 12)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: (_t?.headingStyle('h3') ?? const TextStyle()).copyWith(fontSize: MimiType.section, fontWeight: FontWeight.w800, height: 1.25, color: _body),
                  ),
                  if (sub != null && sub.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(sub, style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
                  ],
                ],
              ),
            ),
          ],
        ),
      );

  Widget _buttons(List<Widget> buttons) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
      );

  // ── one job, from an "if it happens" line ───────────────────────────────

  /// The rule a Coming-up line stands for, with the same controls the jobs
  /// screen gives it: what Mimi does (Off · Ask me · Handle it) and her words.
  List<Widget> _oneJobPage(Map<String, dynamic> desk, String id, String when) {
    final hit = _jobsOf(desk).where((j) => '${j['id']}' == id);
    if (hit.isEmpty) {
      return [
        _pageTitle("That job isn't on this event any more"),
        _jobLink('All of Autopilot', () => _update(() => _pages..removeLast()..add(const {'kind': 'jobs'}))),
      ];
    }
    final j = hit.first;
    return [
      // Titled by the rule the host tapped; the job's own name is on its row.
      _pageTitle(when.isNotEmpty ? 'If ${when[0].toLowerCase()}${when.substring(1)}' : '${j['title']}', sub: 'On Autopilot', icon: _jobIcon(id.replaceFirst('watch:', ''))),
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(
          'Ask me – Mimi gets it ready and asks you first. Handle it – she does it, and it shows in Coming up before it goes.',
          style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.4),
        ),
      ),
      _houseCard(indent: 0, [_job(desk, j)]),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _jobLink('All of Autopilot', () => _push(const {'kind': 'jobs'})),
      ),
    ];
  }

  // ── a planned send ──────────────────────────────────────────────────────

  /// One Coming-up line: when, the exact words, to whom, and the ways out
  /// the server says it has (`can`: stop | edit | send_now | resume).
  List<Widget> _linePage(Map<String, dynamic> desk, String key) {
    final hit = _dated(desk).where((l) => '${l['key']}' == key);
    if (hit.isEmpty) {
      return [
        _pageTitle("That one's already gone"),
        Text('It went, or it is no longer needed. Done shows everything Mimi sent.', style: TextStyle(fontSize: MimiType.body, color: _muted, height: 1.4)),
      ];
    }
    final l = hit.first;
    final can = (l['can'] is List ? l['can'] as List : const []).map((e) => '$e').toSet();
    final at = DateTime.tryParse('${l['at'] ?? ''}');
    final stopped = l['state'] == 'stopped';
    final words = '${l['words'] ?? ''}'.trim();
    final editing = _editingLine == key;
    final busy = _busy.contains('line:$key');
    final by = switch ('${l['by'] ?? ''}') {
      'countdown' => 'The countdown',
      'you' => 'You wrote it',
      // A co-host's scheduled message (review, Sep 25 2026): theirs to
      // change, so this page offers only Stop.
      'host' => '${l['by_name'] ?? 'Another host'} wrote it',
      'event' => 'Built into your event',
      _ => 'Mimi sends it',
    };

    return [
      _pageTitle(_lineTitle(l), sub: 'Coming up · $by', icon: Icons.schedule),
      if (at != null)
        Text(
          stopped ? "Stopped – it won't go this time" : 'Goes ${deskWhen(at)}',
          style: _role(TextRole.section, color: _body),
        ),
      if (!stopped && can.contains('stop'))
        Text('unless you stop it', style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
      const SizedBox(height: 12),
      if (editing)
        _editField(_lineEdit)
      else if (words.isNotEmpty)
        _wordsBox(words),
      if ('${l['note'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('${l['note']}', style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.4)),
        ),
      if (_lineSub(l).isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_lineSub(l), style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
        ),
      _whoLine(l),
      if (editing && l['always'] == true) ...[
        _section('If you edit', padding: const EdgeInsets.only(top: 18, bottom: 8)),
        _houseCard(indent: 0, [
          _choice('Just this time', 'This message goes as you wrote it', !_lineAlways, () => _update(() => _lineAlways = false)),
          _choice('Always say it this way', 'Your words for this message on this event from now on', _lineAlways, () => _update(() => _lineAlways = true)),
        ]),
      ],
      if (widget.svc.isHost)
        _lineButtons(editing
            ? [
                ('Save', busy ? null : () => _lineOp(l, 'edit'), true),
                ('Cancel', busy ? null : () => _update(() => _editingLine = null), false),
              ]
            : [
                if (can.contains('send_now')) ('Send now', busy ? null : () => _lineOp(l, 'send_now'), true),
                if (can.contains('resume')) ('Send it after all', busy ? null : () => _lineOp(l, 'resume'), true),
                if (can.contains('edit'))
                  (
                    'Edit',
                    busy
                        ? null
                        : () => _update(() {
                              _editingLine = key;
                              _lineEdit.text = words;
                              _lineAlways = false;
                            }),
                    false,
                  ),
                // WHEN IT GOES, by hand (owner, Sep 25 2026) – on every
                // message: the host's own, Mimi's queued ones, and since
                // Sep 26 (UX-AUDIT-12) the countdown's lines and the asks,
                // kept relative to the event.
                if (can.contains('move')) ('Change the time', busy ? null : () => _moveLine(l, at), false),
                if (can.contains('unmove')) ("Back to Mimi's time", busy ? null : () => _lineOp(l, 'unmove'), false),
                if (can.contains('stop')) ('Stop this once', busy ? null : () => _lineOp(l, 'stop'), false),
              ], spinning: busy && editing),
    ];
  }

  /// A LINE'S CONTROLS (pattern 7, UX-AUDIT-13 X5/X6): the one main action
  /// filled, everything else a quiet link beside it – they were a fill and up
  /// to four pills. With no main action, the first is the pill.
  Widget _lineButtons(List<(String, VoidCallback?, bool)> ops, {bool spinning = false}) {
    final main = ops.indexWhere((o) => o.$3);
    final lead = main >= 0 ? main : 0;
    return _buttons([
      for (var i = 0; i < ops.length; i++)
        if (i == lead)
          FilledButton(
            style: main >= 0 ? _primaryStyle() : _pillStyle(),
            onPressed: ops[i].$2,
            child: spinning && main >= 0 ? _spinner() : Text(ops[i].$1),
          ),
      for (var i = 0; i < ops.length; i++)
        if (i != lead) TextButton(style: _linkStyle(), onPressed: ops[i].$2, child: Text(ops[i].$1)),
    ]);
  }
  Widget _choice(String title, String detail, bool on, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(on ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20, color: on ? _ink : _outline),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: _body)),
                    const SizedBox(height: 1),
                    Text(detail, style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.35)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  /// Pick a new day and time for a line, then move it there.
  Future<void> _moveLine(Map<String, dynamic> l, DateTime? at) async {
    final messenger = ScaffoldMessenger.of(context);
    final picked = await pickSendTime(
      context,
      initial: at,
      helpText: 'When should it go?',
      onPast: () => messenger.showSnackBarCapped(const SnackBar(content: Text('That time has already passed – pick a later one.'))),
    );
    if (picked == null || !mounted) return;
    await _lineOp(l, 'move', at: picked);
  }

  Future<void> _lineOp(Map<String, dynamic> l, String op, {DateTime? at}) async {
    final key = '${l['key']}';
    final messenger = ScaffoldMessenger.of(context);
    _update(() => _busy.add('line:$key'));
    final err = await widget.svc.mimiIntent(
      op,
      key,
      words: op == 'edit' ? _lineEdit.text.trim() : null,
      always: op == 'edit' && _lineAlways,
      at: at,
    );
    if (!mounted) return;
    _update(() {
      _busy.remove('line:$key');
      if (err == null) _editingLine = null;
    });
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }
    messenger.showSnackBarCapped(SnackBar(
      content: Text(switch (op) {
        'stop' => "Stopped – it won't go this time.",
        'resume' => "Back on – it goes at its time.",
        'send_now' => 'Sent.',
        'move' => 'Moved – it goes ${sendTimeLabel(at!)}.',
        'unmove' => "Back on Mimi's time.",
        _ => _lineAlways ? 'Saved – and it says it this way from now on.' : 'Saved – it goes with your words.',
      }),
    ));
    // Sent now: the line is Done's, so back to the tab.
    if (op == 'send_now') _pop();
    await _load();
  }

  // ── something Mimi did ──────────────────────────────────────────────────

  /// SOMETHING MIMI DID (desk-drafts, "Shared pieces"): what, when, to whom,
  /// her words and what came of it – and, when the words reached people's
  /// inboxes or the chat, "Fix the wording", which corrects them wherever
  /// they landed (`mimi_fix`; nothing is sent again).
  List<Widget> _fixPage(Map<String, dynamic> page) {
    final l = _deskMap(page, 'line');
    final fixing = page['fixing'] == true;
    final at = DateTime.tryParse('${l['sent_at'] ?? ''}');
    final id = l['id'];
    final busy = _busy.contains('fix:$id');
    final words = '${l['words'] ?? ''}'.trim();
    final result = '${l['result'] ?? ''}'.trim();
    final measured = '${l['measured'] ?? ''}'.trim();
    final fixable = l['fixable'] == true && widget.svc.isHost && id != null;
    // A host's own send (MESSAGES-PLAN): their words, marked with who sent
    // them; only the sender may change them.
    final hostSend = l['by'] == 'host';
    final whoSaid = hostSend
        ? (l['result'] == 'Sent by you' ? 'What you said' : 'What ${l['by_name'] ?? 'they'} said')
        : 'What she said';
    if (fixing && _editingLine != 'fix:$id') {
      // First draw: the field starts from what went.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _editingLine == 'fix:$id') return;
        _update(() {
          _editingLine = 'fix:$id';
          _lineEdit.text = words;
        });
      });
    }
    return [
      _pageTitle('${l['title'] ?? 'Something Mimi sent'}', sub: at == null ? null : 'Sent ${deskWhen(at)}', icon: _jobIcon('${l['job'] ?? ''}')),
      if (result.isNotEmpty) Text(result, style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
      if (_lineSub(l).isNotEmpty && l['by'] != 'countdown')
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(_lineSub(l).replaceAll(' · Mimi sends it', ''), style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
        ),
      if (measured.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(measured, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: context.house.good)),
        ),
      if (words.isNotEmpty || fixing) ...[
        const SizedBox(height: 14),
        Text(whoSaid, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body)),
        const SizedBox(height: 6),
        if (fixing) _editField(_lineEdit) else _wordsBox(words),
      ],
      _whoLine(l),
      if (fixing) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Everyone who got it sees the new words, marked edited. Nobody is notified again.',
            style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.4),
          ),
        ),
        _buttons([
          FilledButton(
            style: _primaryStyle(),
            onPressed: busy
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    _update(() => _busy.add('fix:$id'));
                    final err = await widget.svc.mimiFix(id as Object, _lineEdit.text.trim());
                    if (!mounted) return;
                    _update(() => _busy.remove('fix:$id'));
                    if (err != null) {
                      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
                      return;
                    }
                    messenger.showSnackBarCapped(const SnackBar(content: Text('Fixed – everyone sees the new words.')));
                    _pop();
                    _load();
                  },
            child: busy ? _spinner() : const Text('Fix the wording'),
          ),
          TextButton(style: _linkStyle(), onPressed: busy ? null : () => _update(() => page['fixing'] = false), child: const Text('Cancel')),
        ]),
      ] else if (fixable)
        _buttons([
          FilledButton(
            style: _pillStyle(),
            onPressed: () => _update(() => page['fixing'] = true),
            child: const Text('Fix the wording'),
          ),
        ]),
    ];
  }

  /// "To the 18 coming · See who": the names, a tap away, on anything that
  /// says who it reaches (the server's `who`). Nothing when it cannot say.
  Widget _whoLine(Map<String, dynamic> l) {
    final who = _deskMap(l, 'who');
    final names = who['names'] is List ? (who['names'] as List).map((e) => '$e').toList() : const <String>[];
    if (names.isEmpty) return const SizedBox.shrink();
    final key = '${l['key'] ?? l['id']}';
    final open = _seeWho.contains(key);
    final more = (who['more'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton(
            style: _linkStyle(padding: EdgeInsets.zero).copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 28))),
            onPressed: () => _update(() => open ? _seeWho.remove(key) : _seeWho.add(key)),
            child: Text(open ? 'Hide who' : 'See who (${names.length + more})', style: const TextStyle(fontSize: MimiType.rowLine)),
          ),
          if (open)
            Text(
              names.join(', ') + (more > 0 ? ' and $more more' : ''),
              style: TextStyle(fontSize: MimiType.body, color: _body, height: 1.4),
            ),
        ],
      ),
    );
  }

  // ── a guest's question ──────────────────────────────────────────────────

  /// The host's answer, in their words, going back where the question was
  /// asked – privately, or on the event's Q&A box. "Save as an answer" keeps
  /// these words for the next person who asks (`saveAnswerPromise` says what
  /// happens then).
  List<Widget> _answerPage(Map<String, dynamic> r) {
    final who = deskRowAsker(r);
    final args = _deskMap(_deskMap(r, 'action'), 'args');
    final private = _deskMap(r, 'action')['verb'] == 'reply_private';
    final id = '${r['id']}';
    final busy = _busy.contains(id);
    return [
      _pageTitle(
        private ? '${who ?? 'A guest'} asked you${_viaWords(args['via'])}' : 'Asked on your event',
        sub: private ? 'Only you and your co-hosts can see it' : 'Everyone who opens the event sees your answer',
        icon: Icons.front_hand_outlined,
      ),
      _wordsBox(deskRowQuestionText(r)),
      const SizedBox(height: 14),
      Text('Your answer', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body)),
      const SizedBox(height: 6),
      _editField(_answerEdit, hint: 'Write your answer'),
      const SizedBox(height: 4),
      // A yes/no setting: a switch on its row (pattern 3, UX-AUDIT-13 X3) –
      // it was a hand-drawn checkbox on the left.
      const SizedBox(height: 6),
      _houseCard(indent: 0, [
        EventPanelSwitchRow(
          key: const ValueKey('answer-save'),
          tokens: _t,
          title: 'Save as an answer',
          subtitle: saveAnswerPromise(_desk, where: private ? 'private' : 'page'),
          value: _saveAnswer,
          onChanged: (v) => _update(() => _saveAnswer = v),
        ),
      ]),
      _buttons([
        FilledButton(
          style: _primaryStyle(),
          onPressed: busy
              ? null
              : () async {
                  final text = _answerEdit.text.trim();
                  if (text.isEmpty) return;
                  final sent = await _sendSay(
                    r,
                    text,
                    edited: text != '${r['words'] ?? ''}'.trim(),
                    saveAnswer: _saveAnswer ? {'q': deskRowQuestionText(r), 'a': text} : null,
                  );
                  if (mounted && sent) _pop();
                },
          child: busy ? _spinner() : Text(who == null ? 'Answer' : 'Answer $who'),
        ),
        if (r['family'] != null)
          TextButton(
            style: _linkStyle(),
            onPressed: busy
                ? null
                : () async {
                    await _dismiss(r);
                    if (mounted) _pop();
                  },
            child: const Text('Not now'),
          ),
      ]),
      if (private && '${args['key'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: _jobLink('See your whole conversation with ${who ?? 'them'}', () async {
            await showHostThread(context, widget.svc, memberKey: '${args['key']}', name: who);
            if (mounted) _load();
          }),
        ),
    ];
  }
}
