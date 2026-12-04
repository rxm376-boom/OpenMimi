import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../services/inline_event.dart';
import '../services/address_redirect_stub.dart'
    if (dart.library.js_interop) '../services/address_redirect_web.dart';
import '../transport/socket_client.dart';
import '../widgets/cant_connect.dart';
import '../widgets/mimi_loading.dart';
import 'guest_event_screen.dart';

/// What an event address resolves to: the build, and the join key when the
/// event is open to anyone with the link (an invite-only event gives only its
/// id – its door is the invite, or asking).
class ResolvedAddress {
  final int buildId;
  final String? shareToken;

  /// The address the event has today.
  final String url;

  /// PUBLIC-MEMORIES-PLAN: this was a custom address its event gave up when
  /// it became a memory. [url] is the host's path the memory lives at – it
  /// always worked – so the web app goes there rather than staying on the old
  /// name (`followMovedAddress`).
  final bool moved;

  const ResolvedAddress(this.buildId, this.shareToken, {this.url = '', this.moved = false});
}

/// On the web, a MOVED address sends the browser to the event's own path and
/// answers true (the page is going away); anywhere else it answers false and
/// the caller opens the event as usual.
bool followMovedAddress(ResolvedAddress r) =>
    r.moved && r.url.startsWith('http') && replaceBrowserLocation(r.url);

/// ADDRESS-PLAN: resolve either kind of event address – a custom address
/// (`<slug>.mimi.example`) or the handle path (`mimi.example/<handle>/<event>`).
/// Null when there is no event there. One function, so the signed-out screen
/// below and the signed-in shell open an address the same way.
Future<ResolvedAddress?> resolveEventAddress({
  String? slug,
  String? handle,
  String? path,
}) async =>
    (await lookupEventAddress(slug: slug, handle: handle, path: path)).address;

/// UX-AUDIT H3: what asking for an address came back with. [unreachable] is
/// "we could not ask" (no signal, a timeout, a server fault) – never "there is
/// no event here", which only a real answer from the server can say.
class AddressLookup {
  final ResolvedAddress? address;
  final bool unreachable;
  const AddressLookup(this.address, {this.unreachable = false});
}

Future<AddressLookup> lookupEventAddress({
  String? slug,
  String? handle,
  String? path,
}) async {
  // EVENT-PAGE-PLAN §1: the page this app was served in may already carry
  // the answer (the edge inlines it), which saves the round trip below.
  final inline = InlineEvent.takeResolved(slug: slug, handle: handle, path: path);
  if (inline != null) return AddressLookup(_addressFrom(inline));
  final String route;
  if (slug != null) {
    route = '/public/resolve/${Uri.encodeComponent(slug)}';
  } else if (handle != null && path != null) {
    route = '/public/resolve_address/${Uri.encodeComponent(handle)}/'
        '${Uri.encodeComponent(path)}';
  } else {
    return const AddressLookup(null);
  }
  try {
    final resp = await http
        .get(Uri.parse('${Config.apiBase}$route'))
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode >= 500) return const AddressLookup(null, unreachable: true);
    if (resp.statusCode != 200) return const AddressLookup(null);
    final data = jsonDecode(resp.body);
    if (data is! Map) return const AddressLookup(null);
    return AddressLookup(_addressFrom(data));
  } catch (_) {
    return const AddressLookup(null, unreachable: true);
  }
}

/// One reading of a resolve answer, whether it came over the network or
/// inlined in the page – the two are the same JSON by construction
/// (PublicController.address_payload).
ResolvedAddress? _addressFrom(Map data) {
  final id = data['build_id'];
  if (id is! int) return null;
  final token = data['share_token']?.toString();
  return ResolvedAddress(
    id,
    (token != null && token.isNotEmpty) ? token : null,
    url: data['url']?.toString() ?? '',
    moved: data['moved'] == true,
  );
}

/// Signed-out entry for an event ADDRESS: a custom address or a handle path.
/// Resolves it, then hands off to GuestEventScreen with the join key threaded
/// through – so an address behaves exactly like the event's link, including
/// guest onboarding and invite codes.
class SlugResolverScreen extends StatefulWidget {
  final String? slug;
  final String? handle;
  final String? path;
  final String? inviteCode;
  final SocketClient? socket;

  const SlugResolverScreen({
    super.key,
    this.slug,
    this.handle,
    this.path,
    this.inviteCode,
    this.socket,
  });

  @override
  State<SlugResolverScreen> createState() => _SlugResolverScreenState();
}

class _SlugResolverScreenState extends State<SlugResolverScreen> {
  ResolvedAddress? _resolved;
  bool _notFound = false;
  // UX-AUDIT H3: could not ask, as against asked and told "no".
  bool _unreachable = false;
  bool _retrying = false;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    final lookup = await lookupEventAddress(
      slug: widget.slug,
      handle: widget.handle,
      path: widget.path,
    );
    final r = lookup.address;
    if (!mounted) return;
    if (r != null && followMovedAddress(r)) return;
    setState(() {
      if (_retrying && lookup.unreachable) _attempt++;
      _retrying = false;
      _resolved = r;
      _unreachable = lookup.unreachable;
      _notFound = r == null && !lookup.unreachable;
    });
  }

  void _retry() {
    if (_retrying) return;
    setState(() => _retrying = true);
    _resolve();
  }

  @override
  Widget build(BuildContext context) {
    final r = _resolved;
    if (r != null) {
      return GuestEventScreen(
        buildId: r.buildId,
        inviteCode: widget.inviteCode,
        shareToken: r.shareToken,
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
                  "There's no event at this address. Check the link with "
                  'whoever sent it.',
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
