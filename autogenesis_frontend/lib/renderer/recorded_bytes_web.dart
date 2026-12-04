import 'package:http/http.dart' as http;

/// Web: the `record` package returns a `blob:` URL from stop(). Fetching it with
/// the browser's HTTP client yields the recorded bytes (blob URLs are same-origin
/// and readable via XHR/fetch).
Future<List<int>> readRecordingBytes(String pathOrUrl) async {
  final resp = await http.get(Uri.parse(pathOrUrl));
  return resp.bodyBytes;
}
