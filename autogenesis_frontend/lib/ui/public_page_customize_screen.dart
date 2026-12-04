// CUSTOMIZE YOUR PUBLIC PAGE (PUBLIC-PAGE-PLAN part 2, Sep 18 2026).
//
// The owner: "as with everything on the platform, i love to lean
// customizability for the host." The website embed is pasted once, but what
// it shows is drawn fresh on every visit – so everything here changes the
// host's page AND their website straight away, and they never paste again.
//
//   * Look – Mimi's own, one of their saved looks, or the same token rows an
//     event's look sheet has (widgets/theme_token_controls.dart). A host
//     without a saved look is not stuck with Mimi's: they pick the tokens.
//   * Words – every label the platform writes; empty is the default.
//   * Order – pin events to the top, in the order they choose; the rest follow
//     soonest first, so a new event always has somewhere to go.
//   * Website – cards or a list, pictures, how many, a see-through or page-
//     coloured background; and whether the page shows Memories.
//
// Every change saves as it is made (one server write, `set_public_page`, the
// same one Ask Mimi's card makes) and the preview – the real page, drawn by
// the server – reloads.

import 'dart:async';

import 'package:flutter/material.dart';

import '../renderer/media_embed_stub.dart'
    if (dart.library.js_interop) '../renderer/media_embed_web.dart';
import '../snackbar_ext.dart';
import '../widgets/event_panel.dart'
    show EventPanelCard, EventPanelChoice, EventPanelRow, EventPanelSwitchRow, PanelOption, pickPanelOption;
import '../widgets/mimi_ui.dart';
import '../widgets/theme_token_controls.dart';
import '../widgets/house_palette.dart';
import '../services/host_scope.dart';

class PublicPageCustomizeScreen extends StatefulWidget {
  const PublicPageCustomizeScreen({
    super.key,
    required this.svc,
    required this.page,
    this.showPreview = true,
  });

  final HostScope svc;

  /// What `public_page` answered, so the screen opens drawn.
  final Map<String, dynamic> page;

  /// The live preview is a web view; tests draw without it.
  final bool showPreview;

  @override
  State<PublicPageCustomizeScreen> createState() => _PublicPageCustomizeScreenState();
}

class _PublicPageCustomizeScreenState extends State<PublicPageCustomizeScreen> {
  late Map<String, dynamic> _page = widget.page;
  bool _busy = false;
  int _version = 0;
  String _previewOf = 'page';

  final Map<String, TextEditingController> _words = {};
  final Map<String, Timer> _wordTimers = {};

  static const _wordRows = [
    ('tagline', 'The line under your name', 140),
    ('events_title', 'The events heading', 40),
    ('button', 'The button', 24),
    ('memories_title', 'The memories heading', 40),
    ('empty', "When nothing's coming up", 140),
  ];

  Map<String, dynamic> get _settings => _map(_page['settings']);
  Map<String, dynamic> get _theme => _map(_settings['theme']);
  Map<String, dynamic> get _layout => _map(_settings['layout']);
  Map<String, dynamic> get _defaults => _map(_page['word_defaults']);

  static Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  List<Map<String, dynamic>> get _events => (_page['events'] is List)
      ? (_page['events'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
      : const [];

  @override
  void initState() {
    super.initState();
    final words = _map(_settings['words']);
    for (final w in _wordRows) {
      _words[w.$1] = TextEditingController(text: '${words[w.$1] ?? ''}');
    }
    if (!widget.svc.looksLoaded) {
      widget.svc.listLooks().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    for (final t in _wordTimers.values) {
      t.cancel();
    }
    for (final c in _words.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save(Map<String, dynamic> params) async {
    setState(() => _busy = true);
    try {
      final next = await widget.svc.setPublicPage(params);
      if (!mounted) return;
      setState(() {
        _page = next;
        _version++;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // A word saves when the host stops typing, not on every key.
  void _wordChanged(String key, String value) {
    _wordTimers[key]?.cancel();
    _wordTimers[key] = Timer(const Duration(milliseconds: 700), () {
      _save({
        'words': {key: value}
      });
    });
  }

  String get _previewUrl {
    // The page from the server that draws it; `url` (the shared address) only
    // for an older server that does not send it.
    final page = '${_page['page_preview'] ?? ''}'.isNotEmpty ? '${_page['page_preview']}' : '${_page['url'] ?? ''}';
    final base = _previewOf == 'website' ? '${_page['embed_preview'] ?? ''}' : page;
    if (base.isEmpty) return '';
    return '$base?preview=1&v=$_version';
  }

  // ── sections ──────────────────────────────────────────────────────────────

  Widget _card(String title, String? line, List<Widget> children) => MimiCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MimiHeading(title),
            if (line != null) ...[
              const SizedBox(height: 4),
              Text(line, style: TextStyle(fontSize: MimiType.caption, height: 1.35, color: context.house.muted)),
            ],
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      );

  Widget _preview() {
    final url = _previewUrl;
    return _card('Preview', 'Your page as anyone sees it. Changes show here as you make them.', [
      MimiSwitch<String>(
        value: _previewOf,
        expand: true,
        segments: const [MimiSegment('page', 'Your page'), MimiSegment('website', 'On a website')],
        onChanged: (v) => setState(() => _previewOf = v),
      ),
      const SizedBox(height: 10),
      if (widget.showPreview && url.isNotEmpty)
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: KeyedSubtree(key: ValueKey(url), child: buildEmbedView(url, 460)),
        ),
    ]);
  }

  Widget _look() {
    final looks = widget.svc.looks;
    final mimi = _theme.isEmpty;

    return _card(
      'Look',
      'Your page, your website list and your profile card wear it. An event on its own website keeps its own look.',
      [
        // START FROM A LOOK: one row that opens the list (pattern 3,
        // UX-AUDIT-13 X2) – Mimi's look or one of theirs, applied on the tap.
        // It was a chip each beside the switches for the same kind of
        // question.
        EventPanelCard(
          platform: true,
          children: [
            EventPanelRow(
              key: const ValueKey('public-start-look'),
              platform: true,
              icon: Icons.palette_outlined,
              title: 'Start from a look',
              subtitle: mimi ? "Mimi's look" : 'Your own colours',
              onTap: _busy
                  ? null
                  : () => pickPanelOption<String>(
                        context,
                        question: 'Start from a look',
                        value: mimi ? 'mimi' : null,
                        options: [
                          const PanelOption('mimi', "Mimi's look"),
                          for (final l in looks) PanelOption('look:${l['id']}', '${l['name'] ?? 'My look'}'),
                        ],
                        onPicked: (v) {
                          if (v == 'mimi') {
                            _save({'theme': 'mimi'});
                          } else {
                            for (final l in looks) {
                              if ('look:${l['id']}' == v) _save({'look_id': l['id']});
                            }
                          }
                        },
                      ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ThemeTokenControls(
          theme: _theme,
          rows: const ['accent', 'accent2', 'font', 'surface', 'radius', 'mode'],
          onChange: (partial) => _save({'theme': partial}),
          brandColours: widget.svc.brandColors,
          door: 'public_page',
        ),
      ],
    );
  }

  Widget _wordsCard() => _card('Words', 'Leave one empty to use the words shown in it.', [
        for (final w in _wordRows)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(
              controller: _words[w.$1],
              maxLength: w.$3,
              maxLines: w.$3 > 60 ? 2 : 1,
              minLines: 1,
              decoration: InputDecoration(
                labelText: w.$2,
                hintText: '${_defaults[w.$1] ?? ''}'.isEmpty ? 'Something about you' : '${_defaults[w.$1]}',
                counterText: '',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => _wordChanged(w.$1, v),
            ),
          ),
      ]);

  Widget _order() {
    final events = _events;
    final pins = [for (final e in events) if (e['pinned'] == true) e['id'] as int];

    void move(int id, int by) {
      final i = pins.indexOf(id);
      final j = i + by;
      if (i < 0 || j < 0 || j >= pins.length) return;
      final next = [...pins];
      next[i] = next[j];
      next[j] = id;
      _save({'pins': next});
    }

    return _card(
      'Order',
      events.isEmpty
          ? "Events you put on your public page show here. Pin the ones you want first."
          : 'Pinned events come first, in this order. The rest follow, soonest first.',
      [
        for (final e in events)
          Padding(
            key: ValueKey('order-${e['id']}'),
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${e['title'] ?? 'An event'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: MimiType.rowTitle,
                      fontWeight: e['pinned'] == true ? FontWeight.w700 : FontWeight.w400,
                      color: context.house.text,
                    ),
                  ),
                ),
                if (e['pinned'] == true) ...[
                  IconButton(
                    tooltip: 'Move up',
                    icon: const Icon(Icons.arrow_upward, size: 18),
                    onPressed: _busy || pins.first == e['id'] ? null : () => move(e['id'] as int, -1),
                  ),
                  IconButton(
                    tooltip: 'Move down',
                    icon: const Icon(Icons.arrow_downward, size: 18),
                    onPressed: _busy || pins.last == e['id'] ? null : () => move(e['id'] as int, 1),
                  ),
                ],
                IconButton(
                  tooltip: e['pinned'] == true ? 'Unpin' : 'Pin to the top',
                  color: e['pinned'] == true ? context.house.ink : context.house.muted,
                  icon: Icon(e['pinned'] == true ? Icons.push_pin : Icons.push_pin_outlined, size: 20),
                  onPressed: _busy
                      ? null
                      : () => _save({
                            'pin': {'id': e['id'], 'on': e['pinned'] != true}
                          }),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _layoutCard() {
    final count = _layout['count'];
    // THE ONE SETTING ROW (pattern 3, UX-AUDIT-13 X3) – it was a bare
    // adaptive SwitchListTile.
    Widget toggle(String label, String key) => EventPanelSwitchRow(
          platform: true,
          title: label,
          value: _layout[key] != false,
          onChanged: _busy
              ? null
              : (v) => _save({
                    'layout': {key: v}
                  }),
        );

    return _card('Layout', 'How your events sit on your page and on your website.', [
      MimiSwitch<String>(
        value: '${_layout['style'] ?? 'cards'}',
        expand: true,
        segments: const [MimiSegment('cards', 'Cards'), MimiSegment('list', 'List')],
        onChanged: _busy
            ? null
            : (v) => _save({
                  'layout': {'style': v}
                }),
      ),
      const SizedBox(height: 10),
      EventPanelCard(
        platform: true,
        indent: 0,
        children: [
          toggle('Pictures', 'pictures'),
          toggle('Memories on your page', 'memories'),
        ],
      ),
      const SizedBox(height: 14),
      // A field's name over its control: small caps (rule 5).
      const RoleLabel('On your website'),
      const SizedBox(height: 8),
      MimiSwitch<String>(
        value: '${_layout['background'] ?? 'card'}',
        expand: true,
        segments: const [MimiSegment('card', 'Page colour'), MimiSegment('clear', 'See-through')],
        onChanged: _busy
            ? null
            : (v) => _save({
                  'layout': {'background': v}
                }),
      ),
      const SizedBox(height: 10),
      // HOW MANY: four answers, so a value row that opens the list
      // (pattern 3, UX-AUDIT-13 X2) – it was a chip each.
      EventPanelChoice<String>(
        rowKey: const ValueKey('public-count'),
        platform: true,
        question: 'How many events',
        value: count == null ? 'all' : '$count',
        options: const [
          PanelOption('all', 'Show all'),
          PanelOption('3', 'Show 3'),
          PanelOption('6', 'Show 6'),
          PanelOption('12', 'Show 12'),
        ],
        onChanged: _busy
            ? null
            : (v) => _save({
                  'layout': {'count': v == 'all' ? null : int.parse(v)}
                }),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return MimiScreen(
      title: 'Customize your page',
      titleTrailing: _busy
          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          for (final w in [_preview(), _look(), _wordsCard(), _order(), _layoutCard()]) ...[
            w,
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}
