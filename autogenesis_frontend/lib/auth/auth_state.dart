import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import '../config.dart';
import '../services/return_to.dart';
import 'auth_service.dart';
import 'agent_browser_session.dart';
// Browser-only URL cleanup behind a conditional import: the stub no-ops on
// native (Android/iOS/desktop), the web impl uses package:web. This keeps
// package:web out of the native build entirely.
import 'clear_url_stub.dart' if (dart.library.js_interop) 'clear_url_web.dart';

class AuthState extends ChangeNotifier {
  AuthState({this.clearCompanionPreferences});
  final VoidCallback? clearCompanionPreferences;
  final AuthService _service = AuthService();
  AuthResult? _current;
  bool _initializing = true;
  Timer? _agentExpiry;
  bool _checkingAgent = false;
  bool get isAgentSession => AgentBrowserSession.isolated;
  StreamSubscription<Uri>? _appLinkSubscription;
  Uri? _pendingNativeLink;

  // EVENTS PIVOT (Phase 1): a tapped universal link to a PAGE (/e/<token>,
  // /e/<id>, or a slug subdomain root). Stashed here — cold start or warm —
  // and consumed exactly once by the router/shell, which opens the page for
  // the current identity (guest screens signed out, the authed shell signed
  // in). Kept separate from the magic-LOGIN link flow above.
  Uri? _pendingEventLink;

  /// One-shot read of a tapped page link. Consuming clears it, so a rebuild
  /// can never re-open the same page twice.
  Uri? takePendingEventLink() {
    final u = _pendingEventLink;
    _pendingEventLink = null;
    return u;
  }

  bool get hasPendingEventLink => _pendingEventLink != null;

  // A universal link that addresses an EVENT rather than a login: /e/... on
  // any of our hosts, /<handle>/<event> on the apex (ADDRESS-PLAN), or the
  // root of a custom-address subdomain.
  static bool _isEventLink(Uri uri) {
    final host = uri.host;
    final onOurHosts = host == Config.webApexDomain ||
        host == 'www.${Config.webApexDomain}' ||
        host.endsWith('.${Config.webApexDomain}');
    if (!onOurHosts) return false;
    final segs = uri.pathSegments;
    if (segs.isNotEmpty && segs.first == 'e') return true;
    if (!host.endsWith('.${Config.webApexDomain}') || host == 'www.${Config.webApexDomain}') {
      if (Config.eventAddress(segs) != null) return true;
    }
    // Slug subdomain root (anything but the apex/www/api hosts).
    return segs.isEmpty &&
        host.endsWith('.${Config.webApexDomain}') &&
        host != 'www.${Config.webApexDomain}' &&
        host != Config.backend.host;
  }
  String? _handledNativeLink;

  // The in-flight magic-link attempt: set the moment the email is requested,
  // so the code-entry screen can verify against it. THIS is what makes the
  // journey reliable — the user finishes in the client they're holding, no
  // matter where the emailed link opens (or whether a scanner ate it).
  String? _pendingAttemptId;
  String? _pendingEmail;
  // The address a code went to when the app may only show it masked – a
  // co-host invitation (walk, Journey 14). For the words on the code step
  // only: a resend never sends to these characters.
  String? _pendingHint;

  // A branded auth notice (expired link, superseded link, ...) surfaced on the
  // sign-in screen instead of a dead-end. Reason codes come from the backend's
  // status redirect or a failed native link verification.
  String? _authNotice;

  AuthResult? get current => _current;
  bool get isAuthenticated => _current != null;
  bool get isInitializing => _initializing;
  String? get pendingAttemptId => _pendingAttemptId;
  String? get pendingEmail => _pendingEmail;
  String? get pendingHint => _pendingHint;

  /// A code the SERVER sent to an address this device was never shown (the
  /// co-host invitation's sign-in): the sign-in screen opens at the code.
  void adoptAttempt(String attemptId, String hint) {
    _pendingAttemptId = attemptId;
    _pendingEmail = null;
    _pendingHint = hint;
    _authNotice = null;
    notifyListeners();
  }
  String? get authNotice => _authNotice;

  void clearAuthNotice() {
    if (_authNotice != null) {
      _authNotice = null;
      notifyListeners();
    }
  }

  void listenForNativeLinks(AppLinks appLinks) {
    _appLinkSubscription?.cancel();
    _appLinkSubscription = appLinks.uriLinkStream.listen(
      (uri) {
        if (_initializing) {
          _pendingNativeLink = uri;
          return;
        }
        unawaited(_handleNativeMagicLink(uri));
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Universal link stream failed: $error');
      },
    );
  }

  Future<void> initialize({Uri? initialNativeLink, String? agentHandle}) async {
    if (agentHandle != null) {
      AgentBrowserSession.isolated = true;
      try {
        final session = await AgentBrowserSession.redeem(agentHandle);
        AgentBrowserSession.current = session;
        _current = AuthResult(token: session.token, userId: session.userId, email: session.email);
        _agentExpiry = Timer(session.expiresAt.difference(DateTime.now()), endAgentSession);
      } catch (_) {
        _authNotice = 'This companion link expired or has already been used.';
      }
      _initializing = false;
      notifyListeners();
      return;
    }
    _current = await _service.loadPersisted();

    // Restore an in-flight code attempt (iOS kills the app while the user
    // checks Mail; a relaunch must land back on the code screen, not a dead
    // start-over). loadPendingAttempt handles TTL + corruption itself.
    final pending = await _service.loadPendingAttempt();
    if (pending != null) {
      _pendingAttemptId = pending.attemptId;
      _pendingEmail = pending.email;
    }

    if (!kIsWeb) {
      // Process the cold-start link and anything queued during init — even
      // when a session is already loaded: a signed-in user tapping their
      // "verify your email" link must not be silently ignored.
      var nativeLink = initialNativeLink ?? _pendingNativeLink;
      _pendingNativeLink = null;
      while (nativeLink != null) {
        await _handleNativeMagicLink(nativeLink, notify: false);
        nativeLink = _pendingNativeLink;
        _pendingNativeLink = null;
      }
    }

    if (kIsWeb) {
      final params = _paramsFromUrl();

      // Branded status redirect from the backend (expired/used/malformed link).
      final reason = params['reason'];
      if (reason != null && reason.isNotEmpty) {
        _authNotice = _noticeForReason(reason);
      }

      // Web flow: the backend's interstitial verified the link and handed us a
      // 60-second single-use handoff code in the fragment. Exchange it via
      // POST for the real session — the session token never rides a URL.
      //
      // The handoff TAKES PRECEDENCE over any persisted session: it is the
      // freshest proof of identity, and it's also how "verify your email"
      // clicks land here. (Before this, a stale persisted session made us skip
      // the exchange, then die on the socket and bounce to sign-in — the
      // "session expired" screen right after a successful verification.)
      final handoff = params['code'];
      if (handoff != null && handoff.isNotEmpty) {
        try {
          _current = await _service.exchangeHandoffCode(handoff);
          notifyEmailSignIn();
          _authNotice = null;
          clearUrlToken(takeAgentSignInReturn(_current!.email) ?? await AgentReviewReturn.take() ?? '/');
        } catch (e) {
          debugPrint('Handoff exchange failed: $e');
          // Keep the persisted session if we had one; only show the notice
          // when the user would otherwise land signed out.
          if (_current == null) _authNotice = _noticeForReason('handoff_invalid');
          clearUrlToken();
        }
      }

      // LEGACY web flow (older emails in flight during the migration): the
      // redirect carried a ready session token + user_id + email. Adopt as
      // before; remove this branch once pre-migration links have aged out.
      final token = params['token'];
      final userIdStr = params['user_id'];
      final email = params['email'];

      if (_current == null && token != null && userIdStr != null && email != null) {
        final userId = int.tryParse(userIdStr);
        if (userId != null) {
          try {
            _current = await _service.adoptSessionToken(
              token: token,
              userId: userId,
              email: email,
            );
            clearUrlToken();
          } catch (e) {
            debugPrint('Session adoption failed: $e');
          }
        }
      }
    }

    _initializing = false;
    notifyListeners();
  }

  Future<void> _handleNativeMagicLink(Uri? uri, {bool notify = true}) async {
    if (uri == null) return;
    final schemeOk = uri.scheme == 'https' || (!kReleaseMode && uri.scheme == 'http');
    if (!schemeOk) return;

    // A PAGE link (not a login link): stash it for the router/shell and
    // notify so a warm app reacts immediately.
    if (_isEventLink(uri)) {
      _pendingEventLink = uri;
      if (notify && !_initializing) notifyListeners();
      return;
    }

    if (!Config.authLinkHosts.contains(uri.host) || uri.path != '/verify') {
      return;
    }

    final token = uri.queryParameters['token'];
    final linkKey = uri.toString();
    if (token == null || token.isEmpty || _handledNativeLink == linkKey) return;

    // A cold-start URI may arrive from getInitialLink and the stream. Mark it
    // before awaiting because the backend magic token can only be used once.
    _handledNativeLink = linkKey;

    try {
      final wasSignedInAs = _current?.userId;
      final result = await _service.verifyMagicLink(token);
      // Already signed in as someone ELSE? Standard login-link semantics:
      // the link's owner proved their email — switch to them.
      if (wasSignedInAs != null && wasSignedInAs != result.userId) {
        debugPrint('Magic link for a different account – switching.');
      }
      _current = result;
      _pendingAttemptId = null;
      _pendingEmail = null;
      _pendingHint = null;
      _authNotice = null;
      unawaited(_service.clearPendingAttempt());
      if (notify && !_initializing) notifyListeners();
    } catch (e) {
      debugPrint('Native magic-link sign-in failed: $e');
      if (_current != null) return; // signed in — a dead link is a no-op
      // Never a dead-end: the code screen (if an attempt is pending) or a
      // notice + resend on the sign-in screen is always the recovery path.
      _authNotice =
          'That sign-in link didn\'t work – it may have expired or been used. '
          'Enter the 6-digit code from your newest email, or request a new one.';
      if (notify && !_initializing) notifyListeners();
    }
  }

  String _noticeForReason(String reason) {
    switch (reason) {
      case 'expired':
        return 'That sign-in link expired. Request a fresh one – or enter the code from your newest email.';
      case 'invalid_or_used':
        return 'That sign-in link is invalid or was already used. Request a fresh one.';
      case 'handoff_invalid':
        return 'That sign-in took too long to complete. Request a fresh link.';
      case 'malformed':
        return 'That link looks broken. Request a fresh one.';
      default:
        return 'We couldn\'t finish signing you in. Request a fresh link.';
    }
  }

  // Pull auth params from either the query string or the hash fragment (Flutter
  // Web can route either way depending on URL strategy).
  Map<String, String> _paramsFromUrl() {
    final out = <String, String>{};
    out.addAll(Uri.base.queryParameters);

    if (Uri.base.hasFragment) {
      try {
        final frag = Uri.parse(Uri.base.fragment);
        out.addAll(frag.queryParameters);
      } catch (_) {}
    }

    return out;
  }

  // STEP 1: request the sign-in email (magic link + 6-digit code). Stores the
  // attempt so the code screen can complete it.
  Future<void> sendMagicLink(String email) async {
    final req = await _service.sendMagicLink(email);
    if (kIsWeb) rememberAgentSignInReturn(email);
    _pendingAttemptId = req.attemptId;
    _pendingEmail = email;
    _pendingHint = null;
    _authNotice = null;
    // Survive an app kill while the user is off in their mail client.
    await _service.persistPendingAttempt(req.attemptId, email);
    notifyListeners();
  }

  // STEP 2 (code path): verify the emailed 6-digit code against the pending
  // attempt. Works regardless of where the link opened.
  Future<void> verifyPendingCode(String code) async {
    final attemptId = _pendingAttemptId;
    if (attemptId == null || attemptId.isEmpty) {
      throw Exception('Request a sign-in email first.');
    }
    _current = await _service.verifyCode(attemptId, code);
    _pendingAttemptId = null;
    _pendingEmail = null;
    _pendingHint = null;
    _authNotice = null;
    await _service.clearPendingAttempt();
    notifyListeners();
  }

  // STEP 2 (link path): the deep link passes the token here to log the user in.
  Future<void> verifyMagicLinkToken(String token) async {
    _current = await _service.verifyMagicLink(token);
    _pendingAttemptId = null;
    _pendingEmail = null;
    _pendingHint = null;
    await _service.clearPendingAttempt();
    notifyListeners();
  }

  // Email + password login (for accounts that have a password set).
  Future<void> loginWithPassword(String email, String password) async {
    _current = await _service.loginWithPassword(email, password);
    notifyListeners();
  }

  // Sign up: create a new account with email + password.
  Future<void> registerWithPassword(String email, String password) async {
    _current = await _service.registerWithPassword(email, password);
    notifyListeners();
  }

  /// Sign in (or implicitly sign up) with Google / Apple. The caller has
  /// already completed the provider handshake; this only exchanges the
  /// resulting token for a session, so the auth surface stays one method wide.
  Future<void> signInWithProvider({
    required String provider,
    required String idToken,
    String? nonce,
  }) async {
    _current = await _service.signInWithProvider(
      provider: provider,
      idToken: idToken,
      nonce: nonce,
    );
    notifyListeners();
  }

  /// Settings-flow email verification: verify the emailed 6-digit code against
  /// the pending attempt WITHOUT replacing the live in-memory session — the
  /// current session stays valid (confirming revokes nothing), so the socket
  /// and every open channel survive untouched. The fresh token is persisted
  /// for the next cold start.
  /// ANOTHER ADDRESS ON THIS ACCOUNT. Kept apart from the sign-in attempt
  /// above on purpose: this pair proves an inbox and never touches the
  /// session, so the pending sign-in state is not disturbed by it.
  Future<String> startAddEmail(String email) => _service.startAddEmail(email);

  Future<String> confirmAddEmail(String attemptId, String code) =>
      _service.confirmAddEmail(attemptId, code);

  Future<void> confirmEmailWithCode(String code) async {
    final attemptId = _pendingAttemptId;
    if (attemptId == null || attemptId.isEmpty) {
      throw Exception('Request a verification email first.');
    }
    await _service.verifyCode(attemptId, code);
    _pendingAttemptId = null;
    _pendingEmail = null;
    _pendingHint = null;
    await _service.clearPendingAttempt();
    notifyListeners();
  }

  /// Short-lived socket handshake token. Falls back to the session token ONLY
  /// when the server has no handshake endpoint (404); an unreachable server
  /// throws [SocketTokenUnavailableException] up to the socket, which retries
  /// instead of sending the long-lived token. If the server
  /// DEFINITIVELY refuses the session (revoked / rotated secret), log out so
  /// the UI lands on sign-in instead of retrying a dead credential forever.
  Future<String> socketToken() async {
    if (isAgentSession) throw StateError('Companion sessions use the companion socket.');
    final token = _current?.token;
    if (token == null) throw StateError('Not authenticated');
    try {
      return (await _service.fetchSocketToken(token)) ?? token;
    } on SessionRevokedException {
      // Only react if we're still holding that same dead session.
      if (_current?.token == token) {
        _authNotice = 'Your session expired – sign in again.';
        await logout();
      }
      rethrow;
    }
  }

  /// The validated client descriptor, for socket connect params.
  Future<Map<String, String>> clientDescriptor() => _service.clientDescriptor();

  Future<void> checkAgentSession() async {
    final session = AgentBrowserSession.current;
    if (_checkingAgent || session == null) return;
    _checkingAgent = true;
    try {
      if ((!DateTime.now().isBefore(session.expiresAt) || await session.isRevoked()) &&
          identical(session, AgentBrowserSession.current)) endAgentSession();
    } finally {
      _checkingAgent = false;
    }
  }

  void endAgentSession() {
    if (!isAgentSession) return;
    _agentExpiry?.cancel();
    _agentExpiry = null;
    AgentBrowserSession.current = null;
    _current = null;
    _authNotice = 'This companion session has ended.';
    clearCompanionPreferences?.call();
    notifyListeners();
  }

  /// An email link can finish in another tab while the agent connection is open.
  Future<void> resumeEmailSignIn() async {
    final email = _pendingEmail;
    if (_current != null || email == null || isAgentSession) return;
    final session = await _service.loadPersisted();
    if (session == null || _current != null || _pendingEmail != email ||
        session.email.toLowerCase() != email.toLowerCase()) return;
    _current = session;
    _pendingAttemptId = null;
    _pendingEmail = null;
    _pendingHint = null;
    _authNotice = null;
    await _service.clearPendingAttempt();
    notifyListeners();
  }

  Future<void> logout() async {
    if (isAgentSession) {
      final session = AgentBrowserSession.current;
      endAgentSession();
      await session?.revoke();
      return;
    }
    await _service.logout();
    _current = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _agentExpiry?.cancel();
    _appLinkSubscription?.cancel();
    super.dispose();
  }
}
