import 'package:web/web.dart' as web;

/// The browser: a hidden anchor, the same interop `image_save_web` uses.
///
/// The server marks an upload as an attachment, so the click downloads rather
/// than navigates. A clip's MP4 is served from the video service's own domain,
/// where a cross-origin `download` attribute is ignored — so it opens in a new
/// tab, where the browser's own save is one click away, rather than replacing
/// this one.
const bool keepsToLibrary = false;

Future<String?> keepMediaFile(
  String url, {
  required String kind,
  required String name,
  String? album,
}) async {
  return await openDownload(url, name: name)
      ? null
      : "Couldn't start that download.";
}

Future<bool> openDownload(String url, {String? name}) async {
  try {
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..target = '_blank'
      ..rel = 'noopener';
    if (name != null) anchor.download = name;
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    return true;
  } catch (_) {
    return false;
  }
}
