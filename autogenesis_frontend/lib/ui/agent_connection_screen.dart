import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../adaptive_modal.dart';
import '../auth/auth_state.dart';
import '../config.dart';
import '../widgets/house_palette.dart';
import '../widgets/event_panel.dart';
import '../renderer/design_tokens.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/text_roles.dart';

/// The private app token stays with Mimi. The assistant connects to a public
/// endpoint and requests its own delegated grant in the user's browser.
typedef GuestAgentAccess = ({String token, int eventId, String? shareToken});

class AssistantAccess {
  AssistantAccess({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Map<String, String> _headers(String token) => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  Future<List<Map<String, dynamic>>> list(String token, {int? eventId}) async {
    final response = await _client
        .get(
          Uri.parse('${Config.apiBase}/connected-assistants').replace(
            queryParameters: eventId == null ? null : {'event_id': '$eventId'},
          ),
          headers: _headers(token),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) throw const FormatException();
    final data = jsonDecode(response.body);
    if (data is! Map || data['assistants'] is! List)
      throw const FormatException();
    return (data['assistants'] as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<void> disconnect(String token, String id, {int? eventId}) async {
    final response = await _client
        .post(
          Uri.parse('${Config.apiBase}/connected-assistants/disconnect'),
          headers: _headers(token),
          body: jsonEncode({
            'client_id': id,
            if (eventId != null) 'event_id': eventId,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200 || jsonDecode(response.body)['ok'] != true)
      throw const FormatException();
  }

  Future<({String code, Duration validFor})> pair(
    GuestAgentAccess guest,
  ) async {
    final response = await _client
        .post(
          Uri.parse('${Config.apiBase}/guest-assistants/pair'),
          headers: _headers(guest.token),
          body: jsonEncode({
            'event_id': guest.eventId,
            if (guest.shareToken != null) 'share_token': guest.shareToken,
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode < 200 || response.statusCode >= 300)
      throw const FormatException();
    final data = jsonDecode(response.body);
    if (data is! Map || data['code'] is! String || data['expires_in'] is! int)
      throw const FormatException();
    return (
      code: data['code'] as String,
      validFor: Duration(seconds: data['expires_in'] as int),
    );
  }

  void close() => _client.close();
}

Future<void> showAgentConnection(
  BuildContext context, {
  GuestAgentAccess? guest,
  DesignTokens? tokens,
}) {
  if (tokens != null) {
    return showEventPanel<void>(
      context: context,
      tokens: tokens,
      builder: (_) => EventPanelPage(
        title: 'Personal agents',
        child: AgentConnectionPanel(guest: guest),
      ),
    );
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => AgentConnectionScreen(guest: guest)),
  );
}

Future<void> showAgentConnectionPrompt(BuildContext context) async {
  final connect = await showAdaptiveSheet<bool>(
    context: context,
    maxWidth: 440,
    backgroundColor: context.house.card,
    barrierLabel: 'Connect your agent',
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: MimiIconDot(Icons.hub_outlined, size: 56)),
            const SizedBox(height: 16),
            const Center(child: MimiHeading('Connect your agent?')),
            const SizedBox(height: 8),
            Text(
              'Use your own agent to plan and edit events in Mimi.',
              textAlign: TextAlign.center,
              style: roleStyle(TextRole.body, house: context.house),
            ),
            const SizedBox(height: 20),
            MimiPrimaryButton(
              large: true,
              label: 'Connect Your Agent',
              onPressed: () => Navigator.pop(sheet, true),
            ),
            const SizedBox(height: 6),
            Center(
              child: MimiLink(
                label: 'Not now',
                onPressed: () => Navigator.pop(sheet),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (connect == true && context.mounted) await showAgentConnection(context);
}

class AgentConnectionScreen extends StatelessWidget {
  const AgentConnectionScreen({super.key, this.guest});
  final GuestAgentAccess? guest;

  @override
  Widget build(BuildContext context) => HouseScope(
    child: MimiScreen(
      title: 'Personal agents',
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: AgentConnectionPanel(guest: guest),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class AgentConnectionPanel extends StatefulWidget {
  const AgentConnectionPanel({super.key, this.guest});
  final GuestAgentAccess? guest;

  @override
  State<AgentConnectionPanel> createState() => _AgentConnectionPanelState();
}

class _AgentConnectionPanelState extends State<AgentConnectionPanel> {
  final _api = AssistantAccess();
  Future<List<Map<String, dynamic>>>? _connections;
  String? _token;
  final Set<String> _busy = {};
  String? _expanded;
  Timer? _expires;
  String? _pairCode;
  bool _issuing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final account = context.watch<AuthState?>()?.current;
    final token = widget.guest?.token ?? account?.token;
    if (_token != token) {
      _token = token;
      _connections = token == null
          ? null
          : _api.list(token, eventId: widget.guest?.eventId);
    }
  }

  @override
  void dispose() {
    _expires?.cancel();
    _api.close();
    super.dispose();
  }

  Future<void> _issueCode() async {
    final guest = widget.guest;
    if (guest == null || _issuing) return;
    setState(() => _issuing = true);
    try {
      final result = await _api.pair(guest);
      if (!mounted) return;
      _expires?.cancel();
      setState(() => _pairCode = result.code);
      _expires = Timer(result.validFor, () {
        if (mounted) setState(() => _pairCode = null);
      });
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not create a guest code. Reopen the event and try again.',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _issuing = false);
    }
  }

  Future<void> _copy(String text, String confirmation) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(confirmation)));
    } catch (_) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(
              'Select and copy',
              style: roleStyle(
                TextRole.panelTitle,
                tokens: EventPanelScope.maybeOf(context)?.tokens,
                house: context.house,
              ),
            ),
            content: SingleChildScrollView(child: SelectableText(text)),
            actions: [
              MimiLink(label: 'Done', onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
    }
  }

  void _refresh() {
    final token = _token;
    if (token != null)
      setState(
        () => _connections = _api.list(token, eventId: widget.guest?.eventId),
      );
  }

  Future<void> _disconnect(String id) async {
    final token = _token;
    if (token == null || _busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await _api.disconnect(token, id, eventId: widget.guest?.eventId);
      if (mounted && _token == token) _refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not disconnect this agent. Try again.'),
          ),
        );
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = EventPanelScope.maybeOf(context)?.tokens;
    final house = context.house;
    final style = roleStyle(TextRole.body, tokens: tokens, house: house);
    Widget heading(String label) => Text(
      label,
      style: roleStyle(TextRole.section, tokens: tokens, house: house),
    );
    Widget link(String label, VoidCallback? action) => TextButton(
      style: eventPanelLinkStyle(tokens, compact: true, house: house),
      onPressed: action,
      child: Text(label),
    );
    final guest = widget.guest != null;
    final setupPrompt = guest
        ? 'Connect to Mimi, the shared event platform, at ${Config.mcpUrl} using remote MCP and OAuth. '
              'I am a guest of this event. Request event read, participation and chat access in the first connection. '
              'Give me the Mimi authorization link so I can enter my guest code there. '
              'After connection, use list_interactions to see what I can do and ask what I want to do.'
        : 'Connect Mimi to this agent. Mimi is where I create event pages, invite people and coordinate with guests and co-hosts. '
              'Use the remote MCP server at ${Config.mcpUrl}. Discover the OAuth scopes from Mimi and request all of them '
              'during client registration and the first authorization so you can act with my role from the start. '
              'Give me the authorization link. Once connected, check tools/list for create_draft, edit_draft and publish_draft. '
              'Use list_events for my existing plans and search_reference for templates and page components. '
              'Then ask which event I want to create or change.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('Connect your personal agent'),
        const SizedBox(height: 8),
        Text(
          'Paste the setup prompt into your agent, then open the Mimi sign-in link it gives you.',
          style: style,
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            style: eventPanelPrimaryStyle(tokens, house: house),
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Copy setup prompt'),
            onPressed: () => _copy(setupPrompt, 'Setup prompt copied.'),
          ),
        ),
        const SizedBox(height: 16),
        EventPanelCard(
          tokens: tokens,
          platform: tokens == null,
          children: [
            EventPanelRow(
              tokens: tokens,
              platform: tokens == null,
              title: 'Copy server address',
              subtitle: Config.mcpUrl,
              icon: Icons.link,
              onTap: () => _copy(Config.mcpUrl, 'Mimi server address copied.'),
            ),
            if (guest) ...[
              EventPanelRow(
                tokens: tokens,
                title: _pairCode == null ? 'Get guest code' : 'Copy guest code',
                subtitle:
                    _pairCode ??
                    'Use this one-time code when you connect as an event guest.',
                icon: Icons.vpn_key_outlined,
                onTap: _issuing
                    ? null
                    : (_pairCode == null
                          ? _issueCode
                          : () => _copy(_pairCode!, 'Guest code copied.')),
              ),
            ],
          ],
        ),
        if (_connections != null) ...[
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: heading('Connected agents')),
              if (tokens == null)
                MimiCircleButton(
                  icon: Icons.refresh,
                  tooltip: 'Refresh connections',
                  onPressed: _refresh,
                )
              else
                EventPanelCircleButton(
                  tokens: tokens,
                  icon: Icons.refresh,
                  tooltip: 'Refresh connections',
                  onPressed: _refresh,
                ),
            ],
          ),
          const SizedBox(height: 12),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _connections,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Text(
                  'Could not load connections. Refresh to try again.',
                  style: style,
                );
              }
              final rows = snapshot.data ?? const [];
              if (rows.isEmpty) {
                const title = 'No connected agents yet';
                const line = 'Agents you authorize appear here.';
                return tokens == null
                    ? const MimiEmptyState(
                        icon: Icons.hub_outlined,
                        title: title,
                        line: line,
                      )
                    : EventPanelEmpty(
                        tokens: tokens,
                        icon: Icons.hub_outlined,
                        title: title,
                        line: line,
                      );
              }
              return EventPanelCard(
                tokens: tokens,
                platform: tokens == null,
                children: [
                  for (final row in rows) ...[
                    EventPanelRow(
                      tokens: tokens,
                      platform: tokens == null,
                      icon: Icons.hub_outlined,
                      title: '${row['name'] ?? row['client_id']}',
                      subtitle: _expanded == row['client_id']
                          ? 'Hide permissions'
                          : 'View permissions',
                      onTap: () => setState(
                        () => _expanded = _expanded == row['client_id']
                            ? null
                            : row['client_id'] as String,
                      ),
                    ),
                    if (_expanded == row['client_id'])
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final label
                                in (row['permission_labels'] as List? ??
                                    const []))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Text('$label', style: style),
                              ),
                            link(
                              'Disconnect',
                              _busy.contains(_expanded)
                                  ? null
                                  : () =>
                                        _disconnect(row['client_id'] as String),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}
