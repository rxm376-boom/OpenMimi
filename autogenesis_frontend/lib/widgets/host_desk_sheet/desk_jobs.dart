part of '../host_desk_sheet.dart';

// ── MIMI'S JOBS (ASSISTANT-BLUEPRINT §3.1, the jobs screen in desk-drafts) ──
//
// Every job on its own row, grouped by topic, with its position – Off · Ask
// me · Handle it – beside its name and what it does next under it. A job Mimi
// only watches or runs as it stands keeps a plain switch; a guard is locked.
//
// THE POSITIONS ARE THE SERVER'S. `jobs[].position` is where a job stands and
// `jobs[].positions` is what THIS viewer may pick (a co-host the owner has not
// allowed sees no Handle it; the page is the owner's). One call moves a job
// (`mimi_job_set`), with the rules `Autogenesis.Jobs.set/4` holds. The app
// used to work each position out from four settings rows and move it in up to
// four calls, with its own copy of the family list.

const _positionNames = {'off': 'Off', 'ask': 'Ask me', 'handle': 'Handle it', 'on': 'On'};

extension _DeskJobs on _HostDeskSheetState {
  List<Widget> _jobsPage(Map<String, dynamic> desk) {
    final jobs = _jobsOf(desk);
    final handling = _deskMap(desk, 'handling');
    final all = handling['all'] == true;
    final mayHand = jobs.any((j) => (j['positions'] is List) && (j['positions'] as List).contains('handle'));
    final anyHandled = jobs.any((j) => j['position'] == 'handle');
    final manager = _deskMap(desk, 'manager');
    final owner = widget.svc.isOwner;

    // Topics in the server's order; a job in no known topic still shows.
    final areas = _mapList(desk['areas']).where((a) => a['id'] != 'yours').toList();
    final known = {for (final a in areas) '${a['id']}'};
    final loose = jobs.where((j) => !known.contains('${j['area'] ?? 'built'}')).toList();

    return [
      _pageTitle(
        'Autopilot',
        sub: widget.svc.isHost ? _handlingLine(desk) : 'A host sets these',
        // Asleep while every job is off – Mimi is doing nothing here yet.
        lead: MimiStar(
          pose: jobs.isNotEmpty && jobs.every((j) => (j['position'] ?? 'off') == 'off') ? MimiPose.asleep : MimiPose.calm,
          size: 36,
        ),
      ),
      // THE KEY TO EVERY JOB'S CONTROL, as the page's lead line (UX-AUDIT-13):
      // it floated between the "handle it all" card and the first group.
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Text(
          'Ask me – Mimi gets it ready and asks you first. Handle it – she does it, and it shows in Coming up before it goes.',
          style: _role(TextRole.rowLine),
        ),
      ),
      if (widget.svc.isHost && mayHand)
        _houseCard([
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(
              children: [
                const MimiStar(size: 36),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Let Mimi handle it all', style: _role(TextRole.rowTitle)),
                      const SizedBox(height: 2),
                      Text("You'll see every message in Coming up before it goes.", style: _role(TextRole.rowLine)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _toggle(value: all, onChanged: _jobsBusy ? null : (v) => v ? _openHandleAll() : _stopHandling()),
              ],
            ),
          ),
        ]),

      if (!owner && widget.svc.isHost && !mayHand && jobs.any((j) => j['position'] != 'off'))
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: Text(
            'The owner decides whether co-hosts can hand jobs to Mimi. You can still take one back.',
            style: _role(TextRole.caption, color: _outline),
          ),
        ),
      for (final a in areas)
        if (jobs.any((j) => '${j['area'] ?? 'built'}' == '${a['id']}')) ...[
          _section('${a['title']}', padding: const EdgeInsets.only(top: 18, bottom: 8)),
          _houseCard(indent: 0, [
            for (final j in jobs.where((j) => '${j['area'] ?? 'built'}' == '${a['id']}')) _job(desk, j),
          ]),
        ],
      if (loose.isNotEmpty) ...[
        _section('Everything else', padding: const EdgeInsets.only(top: 18, bottom: 8)),
        _houseCard(indent: 0, [for (final j in loose) _job(desk, j)]),
      ],
      if (widget.svc.isHost) ...[
        const SizedBox(height: 18),
        _usualCard(desk),
      ],
      // THE OWNER CONTROLS CO-HOSTS (Sep 16 2026): one switch for every
      // co-host, shown only when there is a co-host for it to be about.
      if (owner && manager['has_cohosts'] == true) ...[
        // Every group titled (the owner, twice).
        _section('Co-hosts', padding: const EdgeInsets.only(top: 18, bottom: 8)),
        _houseCard(indent: 0, [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Co-hosts can hand jobs to Mimi', style: _role(TextRole.rowTitle)),
                      const SizedBox(height: 2),
                      Text(
                        manager['cohosts'] == true
                            ? 'On – any co-host can set a job to Handle it. The event stays yours.'
                            : 'Off – co-hosts see every job and can take one back from Mimi, but only you hand one over.',
                        style: _role(TextRole.rowLine),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _jobSwitch(on: manager['cohosts'] == true, onChanged: (v) => _setManager({'cohosts': v})),
              ],
            ),
          ),
        ]),
      ],
      if (anyHandled && widget.svc.isHost)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _jobLink('Stop Mimi handling anything', _stopHandling),
        ),
      // EVERY MESSAGE A GUEST CAN RECEIVE IS EDITABLE (owner, Sep 17 2026).
      // These belong to no job – they go out because the host did something.
      if (widget.svc.isHost) ...[
        _section('Other messages guests get', padding: const EdgeInsets.only(top: 18, bottom: 8)),
        _houseCard(indent: 0, [
          for (final (row, title, detail) in const [
            ('notice:invite', 'Invitations', 'The email and the in-app invite'),
            ('notice:joining', 'When you let someone in', 'After they asked to join'),
            ('notice:off', 'Calling it off, and back on', 'Your reason stays word for word'),
            ('notice:mimi', "Mimi's hello", 'Once, the first time she messages someone'),
          ])
            _wordsRow(row, title, detail),
        ]),
      ],
      // UX-AUDIT-10 M1: the sentences the event's own buttons send.
      if (widget.svc.isHost && _pageWords(desk).isNotEmpty) ...[
        _section('Words your event sends', padding: const EdgeInsets.only(top: 18, bottom: 8)),
        _houseCard(indent: 0, [
          for (final w in _pageWords(desk)) _wordsRow('${w['id']}', '${w['title'] ?? 'A message'}', '${w['detail'] ?? ''}'),
        ]),
      ],
    ];
  }

  /// One job: its name, its control, and what it does next.
  Widget _job(Map<String, dynamic> desk, Map<String, dynamic> j) {
    final id = '${j['id']}';
    final family = id.startsWith('watch:') ? id.substring(6) : null;
    final position = '${j['position'] ?? 'off'}';
    final positions = (j['positions'] is List ? j['positions'] as List : const []).map((e) => '$e').toList();
    final busy = _busy.contains('job:$id');
    final off = position == 'off';

    final Widget control;
    if (positions.contains('ask') || positions.contains('handle')) {
      control = _positionPicker(position, positions, busy ? null : (to) => _moveJob(id, to));
    } else if (positions.length == 2 && positions.contains('on')) {
      control = _jobSwitch(on: position == 'on', onChanged: busy ? null : (v) => _moveJob(id, v ? 'on' : 'off'));
    } else if (j['cancellable'] == true && widget.svc.isHost) {
      // UX-AUDIT-10 H1: a reminder the event queued for one moment – it
      // happens once, so the honest control is calling it off.
      control = TextButton(
        style: _linkStyle(),
        onPressed: () => _cancelJob(id, '${j['title'] ?? 'this reminder'}'),
        child: const Text('Call it off'),
      );
    } else {
      control = Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Tooltip(
          message: 'Always on – you would miss something without it',
          child: Icon(Icons.lock_outline, size: 14, color: _outline),
        ),
      );
    }

    final next = _nextFor(desk, family ?? id);
    final meta = [
      if (j['author'] == 'you') 'You asked for this',
      // Not on a row already under the "Built into your event" heading – it
      // said it three times over (WALK-LOG journey 4).
      if (j['author'] == 'mimi' && j['area'] != 'built') 'Built into your event',
      if (j['audience'] == 'guests') 'guests hear this',
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, c) {
              final scale = MediaQuery.textScalerOf(context).scale(1);
              // desk-drafts: "Tapping a job opens its words."
              final opensWords = j['words'] == true && widget.svc.isHost;
              final label = Text('${j['title']}', style: _role(TextRole.rowTitle, color: off ? _muted : null));
              final title = opensWords
                  ? InkWell(onTap: () => showWordsSheet(context, widget.svc, rowId: id, title: '${j['title']}'), child: label)
                  : label;
              if (c.maxWidth < 300 * scale) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [title, const SizedBox(height: 6), control],
                );
              }
              return Row(children: [Expanded(child: title), const SizedBox(width: 8), control]);
            },
          ),
          const SizedBox(height: 2),
          Text(
            next ??
                (family == 'questions'
                    ? 'Answers from your saved answers · ${(desk['answers_saved'] as num?)?.toInt() ?? 0} saved'
                    // WALK-LOG journey 4: a send the page runs by itself said
                    // only "Built into your event" – never WHEN it goes out
                    // ("Mondays at 9:00 AM"), which the server sends as cadence.
                    : id.startsWith('auto:') && '${j['cadence'] ?? ''}'.isNotEmpty
                    ? '${j['cadence']}'
                    : '${j['detail'] ?? ''}'),
            style: _role(TextRole.rowLine),
          ),
          if (meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(meta, style: _role(TextRole.caption, color: _outline)),
            ),
          Wrap(
            spacing: 10,
            children: [
              // WORDS-PLAN: a host reads the words BEFORE deciding to let Mimi
              // send them, so the link shows whatever the position.
              if (j['words'] == true && widget.svc.isHost)
                _jobLink('What guests get', () => showWordsSheet(context, widget.svc, rowId: id, title: '${j['title']}')),
              if (family == 'questions' && widget.svc.isHost) _jobLink('Your saved answers', () => _push(const {'kind': 'answers'})),
              // ASKING-PLAN: the asks are part of the countdown; their days
              // are in their own sheet.
              if (id == 'arc' && position == 'on' && widget.svc.isHost) _jobLink('When Mimi asks', _openAsking),
            ],
          ),
          if (family == 'screen' && widget.svc.isHost) ...[_screenRulesLink(), _screenBlurRow()],
          if (family == 'shape' && position == 'handle') ...[
            const SizedBox(height: 4),
            _shapeKind('Add what the event needs (a bring list, a poll, a split)', 'add', _shape(desk)),
            _shapeKind("Hide what this event doesn't need", 'tidy', _shape(desk)),
          ],
        ],
      ),
    );
  }

  /// THE HOUSE SWITCH for a job's position ([MimiSwitch], compact – it sits
  /// in a row). Scales down rather than running off a narrow desk at large
  /// text.
  Widget _positionPicker(String position, List<String> options, ValueChanged<String>? onPick) {
    final enabled = widget.svc.isHost && onPick != null && !_jobsBusy;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: MimiSwitch<String>(
        value: position,
        compact: true,
        tokens: _t,
        onChanged: enabled ? onPick : null,
        segments: [for (final o in options) MimiSegment(o, _positionNames[o] ?? o)],
      ),
    );
  }

  /// "Next: Mon 10:00 AM, to 9 people" – the job's first line in Coming up.
  String? _nextFor(Map<String, dynamic> desk, String job) {
    for (final l in _dated(desk)) {
      // The countdown's next send may be one of its asks (ASKING-PLAN).
      final lineJob = '${l['job']}';
      if ((lineJob != job && !(job == 'arc' && lineJob == 'chase')) || l['state'] == 'stopped') continue;
      final at = DateTime.tryParse('${l['at'] ?? ''}');
      if (at == null) continue;
      final n = l['recipients'];
      final day = deskDayLabel(at);
      return 'Next: ${day == 'Today' || day == 'Tomorrow' ? day.toLowerCase() : day} ${deskClock(at)}'
          '${n is num && n > 0 ? ', to ${n.toInt()} ${n == 1 ? 'person' : 'people'}' : ''}';
    }
    return null;
  }

  Future<void> _moveJob(String id, String to) async {
    if (_jobsBusy || !widget.svc.isHost) return;
    final messenger = ScaffoldMessenger.of(context);
    _update(() {
      _jobsBusy = true;
      _busy.add('job:$id');
    });
    final err = await widget.svc.mimiJobSet(id, to);
    if (!mounted) return;
    _update(() {
      _jobsBusy = false;
      _busy.remove('job:$id');
    });
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    // Coming up and Needs you move with a job, so the whole desk is re-read.
    await _load();
  }

  // ── Mimi answering the host's own RSVP alerts ───────────────────────────
  //
  // The one act family with no row of its own (its rows are the alerts), so
  // its switch lives on each alert's page. It moves through the same one
  // server door as every other job (`watch:alerts`).

  bool get _alertsActs {
    final act = _act(_desk);
    return act['on'] == true && act['alerts'] == true;
  }

  Future<void> _setAlertsActs(bool on) async {
    final err = await widget.svc.mimiJobSet('watch:alerts', on ? 'handle' : 'ask');
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    await _load();
  }

  // ── "Use on new events" ─────────────────────────────────────────────────

  /// §3.7: this event's jobs, rewritten words and saved answers as the host's
  /// usual, the way saved looks work. Every event they create starts from it.
  Widget _usualCard(Map<String, dynamic> desk) {
    final usual = desk['usual'] is Map ? Map<String, dynamic>.from(desk['usual'] as Map) : null;
    final busy = _busy.contains('usual');
    final handled = (usual?['handled'] as num?)?.toInt() ?? 0;
    final answers = (usual?['answers'] as num?)?.toInt() ?? 0;
    final words = (usual?['words'] as num?)?.toInt() ?? 0;

    Future<void> run(String op) async {
      final messenger = ScaffoldMessenger.of(context);
      _update(() => _busy.add('usual'));
      final r = await widget.svc.mimiDefaults(op);
      if (!mounted) return;
      _update(() => _busy.remove('usual'));
      messenger.showSnackBarCapped(SnackBar(
        content: Text(r.error ??
            (op == 'clear' ? 'New events start fresh again.' : 'Saved – your new events start this way.')),
        backgroundColor: r.error == null ? null : Colors.red,
      ));
    }

    return _houseCard([
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _dot(Icons.tune),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Use on new events', style: _role(TextRole.rowTitle)),
                  const SizedBox(height: 2),
                  Text(
                    usual == null
                        ? 'Start every new event with these jobs, your words and your saved answers.'
                        : [
                            'New events start your way',
                            if (handled > 0) '$handled on Handle it',
                            if (words > 0) '$words of your wordings',
                            if (answers > 0) '$answers saved answers',
                          ].join(' · '),
                    style: _role(TextRole.rowLine),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      FilledButton(
                        style: _pillStyle(),
                        onPressed: busy ? null : () => run('save'),
                        child: Text(usual == null ? 'Use these' : 'Update from this event'),
                      ),
                      if (usual != null)
                        TextButton(style: _linkStyle(), onPressed: busy ? null : () => run('clear'), child: const Text('Stop using')),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ]);
  }
}

// ── THE SAVED ANSWERS (ASSISTANT-BLUEPRINT §3.4) ────────────────────────────
//
// Short question → answer pairs the host approved. Mimi answers a guest ONLY
// with one of these: a model picks one by id or none, and never writes a word
// a guest reads. Opening the list first suggests what the event can already
// answer (its details, its Q&A box), marked for the host to check.

class _SavedAnswersPage extends StatefulWidget {
  const _SavedAnswersPage({required this.svc, this.tokens});

  final BuildChannelService svc;
  final DesignTokens? tokens;

  @override
  State<_SavedAnswersPage> createState() => _SavedAnswersPageState();
}

class _SavedAnswersPageState extends State<_SavedAnswersPage> {
  List<Map<String, dynamic>>? _items;
  String? _error;
  bool _busy = false;

  DesignTokens? get _t => widget.tokens;
  Color get _muted => _t?.textMuted ?? context.house.muted;
  TextStyle _role(TextRole role, {Color? color}) => roleStyle(role, tokens: _t, color: color, house: context.house);

  @override
  void initState() {
    super.initState();
    _run(() => widget.svc.answers());
  }

  Future<void> _run(Future<List<Map<String, dynamic>>> Function() call) async {
    setState(() => _busy = true);
    try {
      final items = await call();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (_items == null) {
        setState(() => _error = '$e');
      } else {
        ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([Map<String, dynamic>? item]) async {
    final live = item?['live'] != null && '${item?['live']}'.isNotEmpty;
    final q = TextEditingController(text: '${item?['q'] ?? ''}');
    final a = TextEditingController(text: live ? '' : '${item?['text'] ?? ''}');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item == null ? 'A new answer' : (live ? 'Check this answer' : 'Change this answer')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: q,
                maxLength: 200,
                decoration: const InputDecoration(labelText: 'When a guest asks', hintText: 'Can I bring my dog?'),
              ),
              if (live)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'Mimi answers: “${item!['text']}”\nThese words follow your event details, so they stay right if the details change.',
                    style: _role(TextRole.body),
                  ),
                )
              else
                TextField(
                  controller: a,
                  minLines: 2,
                  maxLines: 6,
                  maxLength: 600,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Mimi answers', hintText: 'Dogs are welcome in the garden.'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(item?['state'] == 'suggested' ? 'Approve' : 'Save')),
        ],
      ),
    );
    final question = q.text.trim();
    final answer = a.text.trim();
    q.dispose();
    a.dispose();
    if (saved != true || !mounted) return;
    if (question.isEmpty || (!live && answer.isEmpty)) return;
    await _run(() => widget.svc.answers(
          op: 'save',
          answer: {if (item != null) 'id': item['id'], 'q': question, if (!live) 'a': answer},
          source: 'jobs',
        ));
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    if (items == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Center(
          child: _error != null
              ? Text(_error!, style: TextStyle(color: _muted))
              : const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );
    }
    final suggested = items.where((i) => i['state'] == 'suggested').length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Questions guests ask', style: _role(TextRole.section)),
        const SizedBox(height: 4),
        Text(
          'When a guest asks one of these, Mimi answers with your words – never her own. Anything else waits for you.',
          style: _role(TextRole.rowLine),
        ),
        const SizedBox(height: 12),
        if (suggested > 0) ...[
          EventPanelCard(
            tokens: _t,
            platform: _t == null,
            divided: false,
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Mimi drafted $suggested ${suggested == 1 ? 'answer' : 'answers'} from your event – check ${suggested == 1 ? 'it' : 'them'}',
                      style: _role(TextRole.rowTitle),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: eventPanelPrimaryStyle(_t, compact: true, house: context.house),
                    onPressed: _busy ? null : () => _run(() => widget.svc.answers(op: 'approve_all')),
                    child: const Text('Approve all'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        EventPanelCard(
          tokens: _t,
          platform: _t == null,
          indent: 0,
          children: [
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text('No saved answers yet.', style: _role(TextRole.body, color: _muted)),
              ),
            for (final i in items)
              InkWell(
                onTap: _busy ? null : () => _edit(i),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 6, 11),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${i['q']}', style: _role(TextRole.rowTitle)),
                            const SizedBox(height: 2),
                            Text('${i['text'] ?? ''}', style: _role(TextRole.rowLine)),
                            if (i['state'] == 'suggested' || i['live'] != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  [
                                    if (i['state'] == 'suggested') 'Suggested – tap to check',
                                    if (i['live'] != null) 'Follows your event details',
                                  ].join(' · '),
                                  style: _role(TextRole.caption, color: eventPanelInk(_t, house: context.house)).copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                          ],
                        ),
                      ),
                      EventPanelCircleButton(
                        tokens: _t,
                        icon: Icons.close,
                        size: 30,
                        tooltip: 'Remove this answer',
                        onPressed: _busy ? null : () => _run(() => widget.svc.answers(op: 'delete', id: '${i['id']}')),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            style: eventPanelPillStyle(_t, compact: true, house: context.house),
            onPressed: _busy ? null : () => _edit(),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Add an answer'),
          ),
        ),
      ],
    );
  }
}
