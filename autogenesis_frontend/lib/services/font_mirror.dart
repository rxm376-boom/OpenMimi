// OUR OWN FONT SERVER (UX-AUDIT-12 M5 step 2, owner Sep 26 2026).
//
// Every event wears its own heading and body faces, and the google_fonts
// package fetched each one straight from fonts.gstatic.com – a call to Google
// from every guest's device on the first open of every event. This client
// sends those requests to our server instead (`/fonts/a/<sha256>.ttf` and
// `/fonts/g/<path>`, Autogenesis.FontMirror on the server), which keeps each
// file after fetching it once.
//
// Nothing about WHICH file changes: the package still picks the family and
// weight, names the file by its hash, and checks the bytes it gets back
// against that hash before it uses them – so what our server answers can only
// ever be the font that was asked for. If our server cannot answer (down, a
// refused fetch, an old server without the route), the request goes to Google
// as it always did: a page in its real face beats a principle.

// ignore_for_file: implementation_imports, invalid_use_of_visible_for_testing_member

import 'package:google_fonts/src/google_fonts_base.dart' as google_fonts_base;
import 'package:http/http.dart' as http;

import '../config.dart';

/// Rewrites google_fonts' requests to our server, with Google as the fallback.
class MimiFontClient extends http.BaseClient {
  MimiFontClient(this._inner, {String? base}) : _base = base ?? '${Config.httpScheme}://${Config.backendHost}';

  final http.Client _inner;
  final String _base;

  /// Where a Google font address is served from on our side, or null for an
  /// address that is not a font file of Google's.
  Uri? mirrored(Uri url) {
    if (url.host != 'fonts.gstatic.com' || !url.path.startsWith('/s/')) return null;
    final rest = url.path.substring('/s/'.length);
    if (rest.startsWith('a/')) return Uri.parse('$_base/fonts/a/${rest.substring(2)}');
    return Uri.parse('$_base/fonts/g/$rest');
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final ours = request.method == 'GET' ? mirrored(request.url) : null;
    if (ours == null) return _inner.send(request);

    try {
      final response = await _inner.send(http.Request('GET', ours));
      if (response.statusCode == 200) return response;
      await response.stream.drain<void>();
    } catch (_) {
      // Our server could not answer: Google, as before.
    }
    return _inner.send(http.Request('GET', request.url)..headers.addAll(request.headers));
  }

  @override
  void close() => _inner.close();
}

/// Point google_fonts at our server. Called once, before the first page draws.
void useMimiFontServer() {
  google_fonts_base.httpClient = MimiFontClient(http.Client());
}
