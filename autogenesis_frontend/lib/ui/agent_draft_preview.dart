import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../services/address_redirect_stub.dart'
    if (dart.library.js_interop) '../services/address_redirect_web.dart';
import '../services/page_documents.dart';
import '../renderer/ast_renderer.dart';
import '../renderer/design_tokens.dart';
import '../renderer/event_context.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/centered_content.dart';
import '../widgets/event_panel.dart';
import '../widgets/pane_section.dart';
import '../widgets/text_roles.dart';
import '../widgets/page_artwork.dart';
import '../widgets/publish_page_button.dart';

class AgentDraftPreview extends StatefulWidget {
  const AgentDraftPreview({
    super.key,
    required this.id,
    required this.revision,
    required this.token,
    this.surface = 'internal',
    this.initialMode = 'host',
    this.canPublish = true,
  });
  final String id;
  final String revision;
  final String token;
  final String surface;
  final String initialMode;
  final bool canPublish;

  @override
  State<AgentDraftPreview> createState() => _AgentDraftPreviewState();
}

class _ReviewChanged implements Exception {
  const _ReviewChanged(this.message);
  final String message;
}

class _AgentDraftPreviewState extends State<AgentDraftPreview> {
  static const _modes = {
    'host': 'Host',
    'new': 'New guest',
    'going': 'Going guest',
  };
  late String _mode = _modes.containsKey(widget.initialMode)
      ? widget.initialMode
      : 'host';
  late String _revision = widget.revision;
  int? _publishedEvent;
  late Future<Map<String, dynamic>> _load = _read();

  Future<Map<String, dynamic>> _readLatest() async {
    final id = widget.id;
    final token = widget.token;
    final row = await editPageDocument(widget.token, 'get_draft', {
      'draft_id': int.parse(widget.id),
      'view': 'outline',
      'limit': 1,
    });
    if (!mounted || id != widget.id || token != widget.token) return {};
    final revision = row['revision'];
    if (revision is! int || revision < 1)
      throw 'Mimi could not verify this draft revision.';
    _revision = '$revision';
    return _read();
  }

  void _select(String? mode) {
    if (mode == null || !_modes.containsKey(mode) || mode == _mode) return;
    setState(() {
      _mode = mode;
      _load = _read();
    });
  }

  final _client = http.Client();

  Future<Map<String, dynamic>> _read() async {
    if (_revision.isEmpty) {
      throw const _ReviewChanged('This review link needs a draft revision.');
    }
    final requestedMode = _mode;
    final expectedRevision = _revision;
    final uri =
        Uri.parse(
          '${Config.apiBase}/agent/drafts/${Uri.encodeComponent(widget.id)}/preview',
        ).replace(
          queryParameters: {
            'revision': expectedRevision,
            'surface': widget.surface,
            'mode': requestedMode,
          },
        );
    final response = await _client
        .get(
          uri,
          headers: {
            'Authorization': 'Bearer ${widget.token}',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 409)
      throw const _ReviewChanged(
        'This draft has changed since this link was created.',
      );
    if (response.statusCode == 403 || response.statusCode == 404)
      throw 'This draft is unavailable for this account.';
    if (response.statusCode != 200)
      throw 'Could not load this revision. Try again.';
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['document'] is! Map ||
        data['read_only'] != true ||
        '${data['revision']}' != expectedRevision ||
        data['mode'] != requestedMode) {
      throw 'Mimi could not verify this draft revision.';
    }
    return data;
  }

  @override
  void didUpdateWidget(AgentDraftPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id || widget.revision != oldWidget.revision) {
      _revision = widget.revision;
      _publishedEvent = null;
    }
    if (widget.initialMode != oldWidget.initialMode)
      _mode = _modes.containsKey(widget.initialMode)
          ? widget.initialMode
          : 'host';
    if (widget.id != oldWidget.id ||
        widget.revision != oldWidget.revision ||
        widget.token != oldWidget.token ||
        widget.surface != oldWidget.surface ||
        widget.initialMode != oldWidget.initialMode)
      _load = _read();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Widget? _publication(Map<String, dynamic> draft) {
    if (!widget.canPublish || _mode != 'host') return null;
    if (draft['published'] == true || _publishedEvent != null) {
      final eventId = _publishedEvent ?? draft['event_id'];
      if (eventId is! int) return null;
      return FilledButton(
        onPressed: () =>
            replaceBrowserLocation(Uri.base.resolve('/e/$eventId').toString()),
        child: const Text('Open event'),
      );
    }
    return PublishPageButton(
      token: widget.token,
      id: int.parse(widget.id),
      revision: int.parse(_revision),
      onPublished: (id) => setState(() => _publishedEvent = id),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: _load,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done &&
          snapshot.hasData) {
        final draft = snapshot.requireData;
        return AgentDraftCanvas(
          key: ValueKey('${widget.id}/${widget.surface}/$_revision/$_mode'),
          draft: draft,
          onChooseMode: _select,
          publication: _publication(draft),
        );
      }
      return MimiScreen(
        title: 'Draft review',
        showBack: Navigator.canPop(context),
        body: Center(
          child: snapshot.hasError
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        snapshot.error is _ReviewChanged
                            ? (snapshot.error as _ReviewChanged).message
                            : snapshot.error is String
                            ? snapshot.error as String
                            : 'Could not reach Mimi. Try again.',
                        textAlign: TextAlign.center,
                      ),
                      MimiPrimaryButton(
                        onPressed: () => setState(() {
                          _load = snapshot.error is _ReviewChanged
                              ? _readLatest()
                              : _read();
                        }),
                        label: snapshot.error is _ReviewChanged
                            ? 'Review latest revision'
                            : 'Retry',
                      ),
                      if (_mode != 'host')
                        MimiLink(
                          onPressed: () => _select('host'),
                          label: 'View as host',
                        ),
                    ],
                  ),
                )
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}

Map<String, dynamic> _object(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};

/// A review never joins a build, mounts actions or mutates live data. Screen
/// selection is outside the document, so inner pages can be inspected safely.
class AgentDraftCanvas extends StatefulWidget {
  const AgentDraftCanvas({
    super.key,
    required this.draft,
    this.publication,
    this.onChooseMode,
  });
  final Map<String, dynamic> draft;
  final Widget? publication;
  final ValueChanged<String?>? onChooseMode;

  @override
  State<AgentDraftCanvas> createState() => _AgentDraftCanvasState();
}

class _AgentDraftCanvasState extends State<AgentDraftCanvas> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final data = widget.draft;
    final ast = _object(data['document']);
    final screens = _object(ast['screens']);
    final first = '${ast['initial_screen'] ?? ''}';
    final selected =
        _selected ??
        (screens.containsKey(first) ? first : screens.keys.firstOrNull);
    final facts = _object(data['facts']);
    final appearance = _object(data['appearance']);
    final event = {
      ...facts,
      ...appearance,
      'title': data['title'],
      'page': selected == 'after' ? 'after' : 'before',
    };
    final theme = _object(ast['theme']);
    final tokens = DesignTokens.fromThemeBlock(
      theme,
      eventBrightness(context, theme, event),
    );
    final mode = '${data['mode'] ?? 'host'}';
    final projectedContext = _object(data['context']);
    final host = mode == 'host';
    final projectedEvent = _object(projectedContext['event']);
    final state = <String, dynamic>{
      r'$state': data['state'] is Map
          ? _object(data['state'])
          : host
          ? _object(ast['state'])
          : const {},
      r'$rsvp': _object(data['rsvp']),
      r'$members': _object(data['members']),
      r'$profile': _object(data['profile']),
      r'$local': {
        ..._object(ast['local']),
        if (selected != null) '__screen__': selected,
      },
      r'$context': {
        if (host) ...{'is_host': true, 'is_owner': true, 'role': 'owner'},
        ...projectedContext,
        'preview': true,
        'event': {
          ...(host
              ? eventContextFrom(details: facts, build: event, ast: ast)
              : <String, dynamic>{}),
          ...projectedEvent,
          'page': selected == 'after' ? 'after' : 'before',
        },
      },
    };
    final reviewTheme = eventPanelTheme(tokens);
    return Theme(
      data: reviewTheme.copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: eventPanelPrimaryStyle(tokens),
        ),
        textButtonTheme: TextButtonThemeData(
          style: eventPanelLinkStyle(tokens),
        ),
        dialogTheme: reviewTheme.dialogTheme.copyWith(
          backgroundColor: tokens.surface,
          titleTextStyle: roleStyle(TextRole.panelTitle, tokens: tokens),
        ),
      ),
      child: Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CenteredContent(
                child: Row(
                  children: [
                    if (Navigator.canPop(context))
                      EventPanelCircleButton(
                        tokens: tokens,
                        icon: Icons.arrow_back,
                        tooltip: 'Back',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    Expanded(
                      child: paneHeader(
                        context,
                        title: '${data['title'] ?? 'Draft review'}',
                        note: 'Revision ${data['revision']}',
                        tokens: tokens,
                      ),
                    ),
                  ],
                ),
              ),
              CenteredContent(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (widget.onChooseMode != null)
                        MimiSwitch<String>(
                          value: mode,
                          tokens: tokens,
                          onChanged: widget.onChooseMode,
                          segments: [
                            for (final entry
                                in _AgentDraftPreviewState._modes.entries)
                              MimiSegment(entry.key, entry.value),
                          ],
                        ),
                      if (screens.length > 1 && selected != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: EventPanelChoice<String>(
                            question: 'Page',
                            value: selected,
                            tokens: tokens,
                            options: [
                              for (final screen in screens.keys)
                                PanelOption(
                                  screen,
                                  screen == first
                                      ? 'Plans'
                                      : screen == 'after'
                                      ? 'Memories'
                                      : screen,
                                ),
                            ],
                            onChanged: (screen) =>
                                setState(() => _selected = screen),
                          ),
                        ),
                      ?widget.publication,
                    ],
                  ),
                ),
              ),
              Expanded(
                child: PageArtwork(
                  event: event,
                  tokens: tokens,
                  theme: theme,
                  children: [
                    Positioned.fill(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.only(
                          bottom:
                              astPinnedNodes(ast, state, const {
                                'StickyBar',
                                'Fab',
                              }).isEmpty
                              ? 0
                              : kPinnedNavClearance,
                        ),
                        child: AbsorbPointer(
                          child: ExcludeFocus(
                            child: AstRenderer(
                              ast: ast,
                              state: state,
                              tokens: tokens,
                              screenOverride: selected,
                              // Display member fields without requesting the live roster.
                              onListMembers: () async => const [],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: AbsorbPointer(
                        child: ExcludeFocus(
                          child: AstChrome(
                            ast: ast,
                            state: state,
                            tokens: tokens,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
