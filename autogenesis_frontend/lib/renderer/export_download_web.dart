// Web download: build a data URL and click a hidden anchor. Dependency-free
// (uses the same package:web interop the inline PDF view uses).
import 'package:web/web.dart' as web;

bool downloadTextFile(String filename, String mime, String content) {
  final href = 'data:$mime;charset=utf-8,${Uri.encodeComponent(content)}';
  final anchor = web.HTMLAnchorElement()
    ..href = href
    ..download = filename;
  web.document.body?.appendChild(anchor);
  anchor.click();
  anchor.remove();
  return true;
}
