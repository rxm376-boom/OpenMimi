import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:flutter/foundation.dart';
import 'package:phoenix_socket/phoenix_socket.dart';
import '../config.dart';

enum SocketStatus { connecting, connected, disconnected }

/// Wraps a single PhoenixSocket for the lifetime of an authenticated session.
/// Disposed and recreated on login/logout.
///
/// Exposes a monotonically increasing [connectionEpoch] that increments on
/// every successful (re)connection. Channel services compare against a stored
/// epoch to detect "the socket dropped and came back — re-join now."
///
/// CREDENTIALS: when [tokenProvider] is set, every connection attempt asks it
/// for a FRESH short-lived socket handshake token (via phoenix_socket's
/// dynamicParams, which runs before each reconnect too) — so the long-lived
/// session token never appears in the websocket URL, where it would land in
/// access logs. The provider falls back to the session token on failure; the
/// server accepts both. [connectParams] carries the validated client
/// descriptor (platform/app_version/install_id/...) for attribution.
class SocketClient extends ChangeNotifier {
  // Authed session: token + userId. Public-link guest session: guestId only.
  final String? token;
  final int? userId;
  final String? guestId;
  final bool agentSession;
  final VoidCallback? onAgentSocketLost;
  bool _disposed = false;
  final Future<String> Function()? tokenProvider;
  final Future<Map<String, String>> Function()? descriptorProvider;
  final Map<String, String> connectParams;

  PhoenixSocket? _socket;
  SocketStatus _status = SocketStatus.connecting;
  String? _lastError;

  int _connectionEpoch = 0;
  bool _wasEverConnected = false;

  SocketClient({
    this.token,
    this.userId,
    this.guestId,
    this.agentSession = false,
    this.onAgentSocketLost,
    this.tokenProvider,
    this.descriptorProvider,
    this.connectParams = const {},
  });

  /// Public-link guest connection — no account, just a server-signed token
  /// that the server verifies and gates to public builds.
  factory SocketClient.guest(String guestId) => SocketClient(guestId: guestId);

  SocketStatus get status => _status;
  bool get isConnected => _status == SocketStatus.connected;
  String? get lastError => _lastError;
  int get connectionEpoch => _connectionEpoch;
  PhoenixSocket? get socket => _socket;

  Future<Map<String, String>> _params() async {
    final base = <String, String>{...connectParams, 'vsn': '2.0.0'};
    if (descriptorProvider != null) {
      try {
        // Bounded: attribution must never block (or meaningfully delay) the
        // websocket handshake — secure-storage/device-info reads have hung on
        // some devices, and every ms here is serial time before connect.
        base.addAll(
          await descriptorProvider!().timeout(const Duration(seconds: 2)),
        );
      } catch (_) {
        // Attribution must never block connecting.
      }
    }
    if (agentSession) return base;
    if (guestId != null) {
      base['guest'] = guestId!;
      return base;
    }
    if (tokenProvider != null) {
      try {
        // Bounded for the same reason: the handshake-token fetch already has
        // its own HTTP timeout, but a hung request must not stall the connect
        // past the fallback the session token provides anyway.
        final t = await tokenProvider!().timeout(
          const Duration(seconds: 4),
        );
        // The provider returns the session token only for a server without
        // the handshake endpoint (AuthService logs that); say so here too.
        if (t == token) {
          debugPrint('SocketClient: connecting with the SESSION token (server has no handshake endpoint)');
        }
        base['token'] = t;
        return base;
      } catch (e) {
        // NO HANDSHAKE TOKEN THIS ATTEMPT, and the session token is NOT sent
        // in its place. The fetch failing almost always means the server is
        // unreachable — the socket would fail too — so the fallback only ever
        // put the 180-day token into the URL of every retry.
        //
        // This must not THROW: phoenix_socket 0.8.0 builds the URL outside its
        // retry path, so an exception here ends reconnection for good. An
        // empty credential instead makes the attempt fail like any other — a
        // dead server refuses the connection, a live one rejects the empty
        // token without a lookup — and the backoff retries with a fresh fetch.
        // (A REVOKED session has already logged out; the router disposes us.)
        debugPrint(
          'SocketClient: no handshake token (${e.runtimeType}: $e) – '
          'attempting without a credential; will retry',
        );
        base['token'] = '';
        return base;
      }
    }
    base['token'] = token ?? '';
    return base;
  }

  static List<String> agentProtocols(String token) => [
    'phoenix', 'base64url.bearer.phx.${base64Url.encode(utf8.encode(token)).replaceAll('=', '')}',
  ];

  Future<void> connect() async {
    // phoenix_socket auto-reconnects with backoff; dynamicParams re-runs on
    // every attempt, keeping the short-lived handshake token fresh.
    _socket = PhoenixSocket(
      agentSession ? Config.agentSocketUrl : Config.socketUrl,
      webSocketChannelFactory: agentSession ? (uri) => WebSocketChannel.connect(uri, protocols: agentProtocols(token!)) : null,
      socketOptions: PhoenixSocketOptions(dynamicParams: _params),
    );

    _socket!.openStream.listen((_) {
      if (_disposed) return;
      final reconnected = _wasEverConnected;
      _wasEverConnected = true;
      _status = SocketStatus.connected;
      _lastError = null;
      _connectionEpoch += 1;
      debugPrint('SocketClient: connected (epoch=$_connectionEpoch, reconnected=$reconnected)');
      notifyListeners();
    });

    _socket!.closeStream.listen((event) {
      if (_disposed) return;
      onAgentSocketLost?.call();
      _status = SocketStatus.disconnected;
      debugPrint(agentSession ? 'Companion socket closed' : 'SocketClient: closed (${event.reason}) – will retry');
      notifyListeners();
    });

    _socket!.errorStream.listen((event) {
      if (_disposed) return;
      onAgentSocketLost?.call();
      _status = SocketStatus.disconnected;
      _lastError = agentSession ? 'Companion connection interrupted' : event.error?.toString() ?? 'unknown';
      debugPrint('SocketClient: error $_lastError – will retry');
      notifyListeners();
    });

    await _socket!.connect();
  }

  /// Join a channel and wait for the join reply. Returns the reply payload.
  Future<Map<String, dynamic>> joinChannel(String topic) async {
    if (_socket == null) {
      throw StateError('Socket not connected');
    }

    final channel = _socket!.addChannel(topic: topic);
    final push = channel.join();
    final response = await push.future;

    if (response.isOk) {
      return Map<String, dynamic>.from(response.response as Map);
    }

    throw Exception('Channel join failed for $topic: ${response.response}');
  }

  /// Direct channel access for ongoing push/on subscriptions. Optional [params]
  /// are sent as the channel's join payload (e.g. device coordinates).
  PhoenixChannel channel(String topic, [Map<String, dynamic>? params]) {
    if (_socket == null) {
      throw StateError('Socket not connected');
    }
    return _socket!.addChannel(topic: topic, parameters: params);
  }

  /// Wait until the socket is connected, or throw after [timeout].
  Future<void> waitUntilConnected({Duration timeout = const Duration(seconds: 10)}) async {
    if (isConnected) return;
    final completer = Completer<void>();
    late VoidCallback listener;
    listener = () {
      if (isConnected && !completer.isCompleted) {
        removeListener(listener);
        completer.complete();
      }
    };
    addListener(listener);
    Future.delayed(timeout, () {
      if (!completer.isCompleted) {
        removeListener(listener);
        completer.completeError(TimeoutException('Socket connect timed out', timeout));
      }
    });
    return completer.future;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _socket?.close();
    super.dispose();
  }
}
