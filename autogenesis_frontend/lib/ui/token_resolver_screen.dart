import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../services/inline_event.dart';
import '../transport/socket_client.dart';
import '../widgets/cant_connect.dart';
import '../widgets/mimi_loading.dart';
import 'guest_event_screen.dart';

/// Entry for an /e/ SHARE-TOKEN link (`…/e/<token>`, or the older `…/#/e/<token>` — the visibility
/// ladder's `link`/`public` key). Resolves the token to a build id via the
/// public API, then hands off to GuestEventScreen with the token threaded
/// through — the channel join re-verifies possession for `link` builds, and
/// a guest without access lands on the sorry page there. Legacy integer
/// `/e/:id` links skip this screen entirely (main.dart routes them directly).
class TokenResolverScreen extends StatefulWidget {
  final String token;
  final String? inviteCode;
  final SocketClient? socket;

  const TokenResolverScreen({
    super.key,
    required this.token,
    this.inviteCode,
    this.socket,
  });

  @override
  State<TokenResolverScreen> createState() => _TokenResolverScreenState();
}

class _TokenResolverScreenState extends State<TokenResolverScreen> {
  int? _buildId;
  bool _notFound = false;
  // UX-AUDIT H3: a timeout or a server fault is "can't connect", never "no
  // event at this link" – only the server saying so is that.
  bool _unreachable = false;
  bool _retrying = false;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    // EVENT-PAGE-PLAN §1: the page may already carry the answer (the edge
    // inlines it for this very link), so the event opens with no round trip.
    final inline = InlineEvent.takeResolved(token: widget.token);
    final id = inline?['build_id'];
    if (id is int) {
      _buildId = id;
      return;
    }
    _resolve();
  }

  Future<void> _resolve() async {
    var unreachable = false;
    try {
      final uri = Uri.parse(
          '${Config.apiBase}/public/resolve_token/${Uri.encodeComponent(widget.token)}');
      final resp = await http.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        final id = data['build_id'];
        if (id is int) {
          if (mounted) setState(() => _buildId = id);
          return;
        }
      }
      unreachable = resp.statusCode >= 500;
    } catch (_) {
      unreachable = true;
    }
    if (!mounted) return;
    setState(() {
      if (_retrying && unreachable) _attempt++;
      _retrying = false;
      _unreachable = unreachable;
      _notFound = !unreachable;
    });
  }

  void _retry() {
    if (_retrying) return;
    setState(() => _retrying = true);
    _resolve();
  }

  @override
  Widget build(BuildContext context) {
    if (_buildId != null) {
      return GuestEventScreen(
        buildId: _buildId!,
        inviteCode: widget.inviteCode,
        shareToken: widget.token,
        socket: widget.socket,
      );
    }
    if (_unreachable) {
      return CantConnectScreen(onRetry: _retry, attempt: _attempt, retrying: _retrying);
    }
    if (_notFound) {
      final scheme = Theme.of(context).colorScheme;
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_off, size: 48, color: scheme.outline),
                const SizedBox(height: 16),
                Text('Event not found',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  "There's no event at this link, or the link has changed.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return const MimiLoading();
  }
}
