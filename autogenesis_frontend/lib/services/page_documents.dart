import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

Future<Map<String, dynamic>> editPageDocument(
  String token,
  String operation,
  Map<String, dynamic> arguments,
) async {
  final response = await http
      .post(
        Uri.parse('${Config.apiBase}/page-documents/$operation'),
        headers: {
          'authorization': 'Bearer $token',
          'content-type': 'application/json',
        },
        body: jsonEncode({'arguments': arguments}),
      )
      .timeout(const Duration(seconds: 20));
  final body = jsonDecode(response.body);
  if (body is! Map<String, dynamic>)
    throw const FormatException('Could not read the page editor response.');
  if (response.statusCode != 200) {
    final detail = body['detail'];
    if (detail is String) throw Exception(detail);
    final message = switch (body['code']) {
      'stale_revision' || 'conflict' =>
        'This draft changed. Review the latest version to continue.',
      'data_review_required' => 'Review the latest changes before publishing.',
      'invalid_document' =>
        'This draft needs changes before it can be published.',
      'forbidden' ||
      'unauthorized' => 'This draft is unavailable for this account.',
      _ => 'Could not update the page. Try again.',
    };
    throw Exception(message);
  }
  return body;
}
