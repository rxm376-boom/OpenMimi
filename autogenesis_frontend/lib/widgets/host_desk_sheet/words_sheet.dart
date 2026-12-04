part of '../host_desk_sheet.dart';

// What guests get: the words sheet and its per-sentence cards.
// Split out of host_desk_sheet.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in host_desk_sheet.dart.

// ── What guests get (WORDS-PLAN) ────────────────────────────────────────────
//
// One "Runs by itself" row's messages: what a guest actually receives on this
// event, the words behind it, and the three things a host can do — change
// them, put Mimi's back, send themselves a test. The server renders every
// preview (`words_for_row`), so this sheet never guesses what goes out.

Future<void> showWordsSheet(BuildContext context, BuildChannelService svc, {required String rowId, required String title}) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => _WordsSheet(svc: svc, rowId: rowId, title: title),
  );
}

class _WordsSheet extends StatefulWidget {
  const _WordsSheet({required this.svc, required this.rowId, required this.title});
  final BuildChannelService svc;
  final String rowId;
  final String title;

  @override
  State<_WordsSheet> createState() => _WordsSheetState();
}

class _WordsSheetState extends State<_WordsSheet> {
  List<Map<String, dynamic>>? _messages;
  bool _failed = false;

  /// LLM-CALLS-PLAN D: Mimi is still writing this event's messages – the
  /// whole list waits under one line until she is done.
  bool _writing = false;
  int _voiced = 0;

  @override
  void initState() {
    super.initState();
    // Read NOW: a push counted before this sheet opened is not a reason to
    // reload, and one after it is.
    _voiced = widget.svc.wordsVoiced;
    widget.svc.addListener(_onSvc);
    _load();
  }

  @override
  void dispose() {
    widget.svc.removeListener(_onSvc);
    super.dispose();
  }

  // The server said they are written: read them again.
  void _onSvc() {
    if (widget.svc.wordsVoiced == _voiced) return;
    _voiced = widget.svc.wordsVoiced;
    _load();
  }

  Future<void> _load() async {
    final list = await widget.svc.wordsForRow(widget.rowId);
    if (!mounted) return;
    setState(() {
      _messages = list;
      _failed = list == null;
      _writing = widget.svc.wordsWriting;
    });
  }

  void _replace(Map<String, dynamic> m) {
    final list = _messages;
    if (list == null) return;
    setState(() {
      _messages = [for (final x in list) x['id'] == m['id'] ? m : x];
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = _panelTokens(context);
    final list = _messages;

    Widget body;
    if (list == null && !_failed) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    } else if (_failed) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text("Couldn't load these words – try again in a moment.", style: TextStyle(fontSize: MimiType.body, color: t.textMuted)),
      );
    } else if (_writing) {
      // LLM-CALLS-PLAN D: one waiting state over the whole list, not a note
      // per line – they change together when the pass is done.
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Mimi is writing this event's messages", style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: t.textStrong)),
                  const SizedBox(height: 3),
                  Text("In your event's own voice. They'll show here in a few seconds.", style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted, height: 1.4)),
                ],
              ),
            ),
          ],
        ),
      );
    } else if (list!.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text("This one doesn't send guests any words.", style: TextStyle(fontSize: MimiType.body, color: t.textMuted)),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Exactly what guests get, with this event filled in. Change any of it, or send yourself a test first.',
            style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted, height: 1.4),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < list.length; i++) ...[
            // A job with several audiences (the countdown) titles each group
            // – who the lines under it reach.
            if (list[i]['group'] is String && (i == 0 || list[i - 1]['group'] != list[i]['group'])) ...[
              const SizedBox(height: 10),
              EventPanelSection('${list[i]['group']}'),
            ],
            _WordsCard(
              key: ValueKey(list[i]['id']),
              svc: widget.svc,
              message: list[i],
              onChanged: _replace,
            ),
          ],
        ],
      );
    }

    return EventPanelPage(title: widget.title, child: body);
  }
}

class _WordsCard extends StatefulWidget {
  const _WordsCard({super.key, required this.svc, required this.message, required this.onChanged});
  final BuildChannelService svc;
  final Map<String, dynamic> message;
  final ValueChanged<Map<String, dynamic>> onChanged;

  @override
  State<_WordsCard> createState() => _WordsCardState();
}

class _WordsCardState extends State<_WordsCard> {
  final _text = TextEditingController();
  bool _editing = false;
  bool _busy = false;
  String? _error;

  Map<String, dynamic> get _m => widget.message;

  @override
  void initState() {
    super.initState();
    _text.text = _m['text']?.toString() ?? '';
  }

  @override
  void didUpdateWidget(covariant _WordsCard old) {
    super.didUpdateWidget(old);
    if (!_editing) _text.text = _m['text']?.toString() ?? '';
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool bad = false}) {
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(msg), backgroundColor: bad ? Colors.red : null),
    );
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await widget.svc.wordsSet('${_m['id']}', _text.text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.message != null) {
      setState(() => _editing = false);
      widget.onChanged(r.message!);
    } else {
      setState(() => _error = r.error);
    }
  }

  Future<void> _reset() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await widget.svc.wordsReset('${_m['id']}');
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.message != null) {
      setState(() => _editing = false);
      _text.text = r.message!['text']?.toString() ?? '';
      widget.onChanged(r.message!);
    } else {
      _toast(r.error ?? "Couldn't put Mimi's words back.", bad: true);
    }
  }

  // ONE MESSAGE OFF (Sep 17 2026): the countdown used to pause only as a
  // whole. Now each of its messages – and each of the room's lines – has its
  // own switch, here beside its words.
  Future<void> _setOn(bool on) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await widget.svc.wordsSetOn('${_m['id']}', on);
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.message != null) {
      widget.onChanged(r.message!);
    } else {
      _toast(r.error ?? "Couldn't change that.", bad: true);
    }
  }

  Future<void> _test() async {
    setState(() => _busy = true);
    // While editing, test the words on screen — nobody should have to save a
    // sentence to see how it lands.
    final err = await widget.svc.wordsTest('${_m['id']}', text: _editing ? _text.text : null);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err == null) {
      _toast('Sent to you – check your notifications.');
    } else if (_editing) {
      setState(() => _error = err);
    } else {
      _toast(err, bad: true);
    }
  }

  // DAYS-AND-SLOTS-PLAN §B9: the message timed by how long BEFORE each
  // person's own time (`lead`, minutes). A short list – the times people
  // actually mean – rather than a clock that does not apply.
  static const _leads = <(int, String)>[
    (15, '15 minutes before'),
    (30, '30 minutes before'),
    (60, 'An hour before'),
    (120, '2 hours before'),
    (180, '3 hours before'),
    (360, '6 hours before'),
    (720, '12 hours before'),
  ];

  Future<void> _pickLead() async {
    final current = (_m['lead'] as num?)?.toInt() ?? 60;
    final picked = await showEventPanel<int>(
      context: context,
      builder: (ctx) => EventPanelPage(
        title: 'How long before',
        child: EventPanelCard(
          indent: 0,
          children: [
            for (final l in _leads)
              EventPanelRow(
                key: ValueKey('words-lead-${l.$1}'),
                title: l.$2,
                onTap: () => Navigator.of(ctx).pop(l.$1),
                trailing: current == l.$1
                    ? Icon(Icons.check_rounded, size: 20, color: eventPanelInk(_panelTokens(ctx), house: ctx.house))
                    : const SizedBox(width: 20),
              ),
          ],
        ),
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    setState(() => _busy = true);
    final err = await widget.svc.setMessageTime('${_m['id']}', lead: picked);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) {
      _toast(err, bad: true);
      return;
    }
    final label = _leads.firstWhere((l) => l.$1 == picked, orElse: () => (picked, '$picked minutes before')).$2;
    widget.onChanged({..._m, 'lead': picked, 'when': '$label their own time'});
  }

  void _insertSlot(String name) {
    final token = '{$name}';
    final sel = _text.selection;
    final text = _text.text;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    _text.value = TextEditingValue(
      text: text.replaceRange(start, end, token),
      selection: TextSelection.collapsed(offset: start + token.length),
    );
    setState(() {});
  }

  String _via(String? via) {
    final host = widget.svc.build?['owner_signature_name']?.toString();
    switch (via) {
      case 'chat':
        return 'in the group chat, as Mimi';
      case 'push':
        return 'a notification from ${widget.svc.appTitle ?? 'the event'}';
      case 'notify_contact':
        return 'an email to one guest';
      case 'email':
        return 'an email';
      // UX-AUDIT-2 M6: a text the host sends from their own device.
      case 'text':
        return 'a text you send from your device';
      // UX-AUDIT-4 M2: shown on the event itself, never sent.
      case 'event':
        return 'on the event, the next time they open it';
      default:
        return host == null || host.isEmpty ? 'sent by Mimi' : 'sent by Mimi for $host';
    }
  }

  IconData _viaIcon(String? via) => via == 'chat'
      ? Icons.chat_bubble_outline
      : via == 'email'
          ? Icons.mail_outline
          : via == 'text'
              ? Icons.sms_outlined
              : via == 'event'
                  ? Icons.web_asset_outlined
                  : Icons.notifications_none;

  @override
  Widget build(BuildContext context) {
    final t = _panelTokens(context);
    final editable = _m['editable'] != false;
    final custom = _m['custom'] == true;
    final resettable = _m['resettable'] != false && custom;
    final switchable = _m['switchable'] == true;
    final on = _m['on'] != false;
    final preview = _m['preview']?.toString();
    final tail = _m['tail']?.toString();
    final reason = _m['reason']?.toString();
    final slots = [
      for (final s in (_m['slots'] is List ? _m['slots'] as List : const []))
        if (s is Map) Map<String, dynamic>.from(s),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EventPanelSection(
          '${_m['label'] ?? 'What it sends'}',
          trailing: switchable
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (custom) Text('Your words', style: TextStyle(fontSize: MimiType.caption, color: t.textFaint)),
                    const SizedBox(width: 6),
                    Semantics(
                      label: on ? 'On – tap to stop this one' : 'Off – tap to send this one',
                      child: MimiToggle(value: on, onChanged: _busy ? null : _setOn, tokens: t),
                    ),
                  ],
                )
              : (custom ? Text('Your words', style: TextStyle(fontSize: MimiType.caption, color: t.textFaint)) : null),
        ),
        EventPanelCard(
          divided: false,
          padding: const EdgeInsets.all(14),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(color: eventPanelGround(t, house: context.house), shape: BoxShape.circle),
                      child: Icon(_viaIcon(_m['via']?.toString()), size: 15, color: eventPanelInk(t, house: context.house)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(_via(_m['via']?.toString()), style: TextStyle(fontSize: MimiType.caption, color: t.textFaint))),
                  ],
                ),
                const SizedBox(height: 10),
                if (_editing) ...[
                  TextField(
                    controller: _text,
                    autofocus: true,
                    maxLines: null,
                    maxLength: 320,
                    onChanged: (_) => setState(() => _error = null),
                    decoration: const InputDecoration(isCollapsed: true, border: InputBorder.none, counterText: ''),
                    style: TextStyle(fontSize: MimiType.lead, height: 1.45, color: t.text),
                  ),
                  if (tail != null && tail.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('Mimi adds: ${tail.trim()}', style: TextStyle(fontSize: MimiType.caption, color: t.textFaint, height: 1.35)),
                    ),
                  if (slots.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text('Tap to fill in', style: TextStyle(fontSize: MimiType.caption, color: t.textFaint)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final s in slots)
                          Tooltip(
                            message: '${s['means'] ?? ''}',
                            child: ActionChip(
                              label: Text('{${s['name']}}', style: TextStyle(fontSize: MimiType.rowLine, color: eventPanelInk(t, house: context.house))),
                              backgroundColor: eventPanelGround(t, house: context.house),
                              side: BorderSide.none,
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _insertSlot('${s['name']}'),
                            ),
                          ),
                      ],
                    ),
                  ],
                ] else
                  Text(
                    (preview == null || preview.isEmpty) ? 'Not set up yet.' : preview,
                    style: TextStyle(fontSize: MimiType.lead, height: 1.45, color: (preview == null || preview.isEmpty) ? t.textMuted : t.text),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!, style: const TextStyle(fontSize: MimiType.rowLine, color: Colors.red, height: 1.35)),
                  ),
                if (!editable && reason != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(reason, style: TextStyle(fontSize: MimiType.caption, color: t.textMuted, height: 1.35)),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (editable)
                      _panelPill(
                        t,
                        _editing ? Icons.check : Icons.edit_outlined,
                        _editing ? (_busy ? 'Saving…' : 'Save') : 'Change the words',
                        _busy ? null : (_editing ? _save : () => setState(() => _editing = true)),
                      ),
                    if (_editing)
                      _panelPill(
                        t,
                        Icons.close,
                        'Cancel',
                        _busy
                            ? null
                            : () => setState(() {
                                  _editing = false;
                                  _error = null;
                                  _text.text = _m['text']?.toString() ?? '';
                                }),
                      ),
                    if (resettable && !_editing) _panelPill(t, Icons.undo, "Mimi's words", _busy ? null : _reset),
                    if (_m['lead'] is num && !_editing)
                      _panelPill(t, Icons.schedule, '${_m['when'] ?? 'When it goes'}', _busy ? null : _pickLead),
                    _panelPill(t, Icons.send_outlined, 'Send me a test', _busy ? null : _test),
                  ],
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
