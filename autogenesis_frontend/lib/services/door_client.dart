import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

/// TEAMS-PLAN §1 – the domain door for somebody with NO ACCOUNT. They are
/// standing outside the event (the join refused them), so there is no
/// channel to speak on: two plain requests, both carrying the event's share
/// token, which every address hands over.
class DoorClient {
  DoorClient._();

  /// Mail a code to a school or work address. Returns the address as it may
  /// be shown back ("k•••@lincoln.edu"); throws with the server's words.
  static Future<String> sendCode({
    required int buildId,
    required String shareToken,
    required String name,
    required String email,
  }) async {
    final body = await _post('/public/door/code', {
      'build_id': buildId,
      'share_token': shareToken,
      'name': name,
      'email': email,
    });
    return (body['email_hint'] ?? '').toString();
  }

  /// Check the code. Returns the guest's own invitation code, which the
  /// event is then joined with – the path every invited guest's link takes.
  static Future<String> verify({
    required int buildId,
    required String shareToken,
    required String email,
    required String code,
  }) async {
    final body = await _post('/public/door/verify', {
      'build_id': buildId,
      'share_token': shareToken,
      'email': email,
      'code': code,
    });
    final invite = (body['invite'] ?? '').toString();
    if (invite.isEmpty) throw Exception("Couldn't open it just now – try again.");
    return invite;
  }

  static Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> payload) async {
    final http.Response r;
    try {
      r = await http.post(
        Uri.parse('${Config.apiBase}$path'),
        headers: const {'content-type': 'application/json', 'accept': 'application/json'},
        body: jsonEncode(payload),
      );
    } catch (_) {
      throw Exception("Couldn't reach Mimi – check your connection and try again.");
    }
    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(r.body);
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (r.statusCode == 200) return body;
    throw Exception(body['error']?.toString() ?? "Couldn't do that just now – try again.");
  }
}
