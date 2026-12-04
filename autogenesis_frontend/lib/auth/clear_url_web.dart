import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

// Web only: after a magic-link sign-in, strip the token from the address bar so
// it isn't bookmarked/shared. Only ever compiled into the web build (selected by
// the `dart.library.js_interop` conditional import).
void clearUrlToken([String path = '/']) {
  web.window.history.replaceState(null, 'Mimi', path);
}

// A magic link can open in the same tab and replace the connector URL.
// Keep only its opaque return ticket here. The server checks it at consent.
const _agentReturn = 'mimi.agent.sign-in.return';

void clearAgentSignInReturn() {
  try {
    web.window.sessionStorage.removeItem(_agentReturn);
  } catch (_) {}
}

void rememberAgentSignInReturn(String email) {
  final uri = Uri.base;
  final ticket = uri.queryParameters['request'];
  clearAgentSignInReturn();
  if (uri.path != '/agent/sign-in' || ticket == null || ticket.isEmpty) return;
  try {
    web.window.sessionStorage.setItem(
      _agentReturn,
      jsonEncode({
        'request': ticket,
        'email': email.trim().toLowerCase(),
        'expires': DateTime.now()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch,
      }),
    );
  } catch (_) {}
}

String? takeAgentSignInReturn(String email) {
  try {
    final value = web.window.sessionStorage.getItem(_agentReturn);
    if (value == null) return null;
    clearAgentSignInReturn();
    final data = jsonDecode(value);
    if (data['email'] == email.trim().toLowerCase() &&
        data['expires'] > DateTime.now().millisecondsSinceEpoch) {
      return Uri(
        path: '/agent/sign-in',
        queryParameters: {'request': data['request'] as String},
      ).toString();
    }
  } catch (_) {}
  return null;
}

// Signal completion after the session has been saved. The original tab may
// already be focused before the callback tab finishes exchanging its link.
const _emailSignInChannel = 'mimi.email-link.completed';

void notifyEmailSignIn() {
  try {
    final channel = web.BroadcastChannel(_emailSignInChannel);
    channel.postMessage(true.toJS);
    channel.close();
  } catch (_) {} // Returning to the tab also checks the saved login.
}

void Function() listenForEmailSignIn(void Function() onCompleted) {
  try {
    final channel = web.BroadcastChannel(_emailSignInChannel);
    channel.onmessage = ((web.MessageEvent _) => onCompleted()).toJS;
    return () => channel.close();
  } catch (_) {
    return () {};
  }
}
