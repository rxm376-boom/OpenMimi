import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

/// A companion tab has its own bounded bearer. Its marker stays in the URL
/// after redemption so a reload cannot restore someone's saved browser login.
class AgentBrowserSession {
  static const path = '/agent/session';
  static bool isolated = false;
  static AgentBrowserSession? current;

  const AgentBrowserSession(
    this.token,
    this.userId,
    this.email,
    this.expiresAt,
    this.eventId,
  );
  final String token, email;
  final int? eventId;
  final int userId;
  final DateTime expiresAt;

  static String? takeHandle(Uri uri, void Function(String) scrub) {
    final fragment = uri.fragment;
    if (RegExp(r'(?:^|&)agent_session(?:=|&|$)').hasMatch(fragment)) {
      scrub(path);
      try {
        return Uri.splitQueryString(fragment)['agent_session'] ?? '';
      } on FormatException {
        return '';
      }
    }
    return uri.path == path ? '' : null;
  }

  static Uri get endpoint => Uri.parse('${Config.apiBase}/auth/agent-session');

  static Future<AgentBrowserSession> redeem(String handle) async {
    if (handle.isEmpty) throw const FormatException();
    final response = await http
        .post(
          endpoint,
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'token': handle}),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const FormatException();
    final body = jsonDecode(response.body);
    if (body case {
      'token': final String token,
      'user_id': final int userId,
      'email': final String email,
      'expires_in': final int seconds,
    } when token.startsWith('mab_') && userId > 0 && seconds > 0) {
      final destination = body['app_path'] ?? '/';
      final target = destination is String
          ? RegExp(r'^/e/([1-9][0-9]*)$').firstMatch(destination)
          : null;
      if (destination != '/' && target == null) throw const FormatException();
      return AgentBrowserSession(
        token,
        userId,
        email,
        DateTime.now().add(Duration(seconds: seconds)),
        target == null ? null : int.parse(target.group(1)!),
      );
    }
    throw const FormatException();
  }

  Future<bool> isRevoked() async {
    try {
      final response = await http
          .get(endpoint, headers: {'authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 5));
      return response.statusCode == 401 || response.statusCode == 403;
    } catch (_) {
      return false;
    }
  }

  Future<void> revoke() async {
    try {
      await http
          .delete(endpoint, headers: {'authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // The short authorization still expires at the server deadline.
    }
  }
}
