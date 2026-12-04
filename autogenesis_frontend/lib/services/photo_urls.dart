/// GRID THUMBNAILS, asked for by URL (Sep 2026).
///
/// The server keeps a 640px WebP beside every uploaded image
/// (backend: Autogenesis.Thumbnails) and serves it at `<file url>?w=640`. A
/// photo drawn small — an album tile, a memory wall card, a strip frame —
/// asks for that instead of the original, which can be megabytes.
///
/// Safe to ask for ANY photo: a thumbnail that has not been made yet (a photo
/// from before thumbnails, or one uploaded a moment ago) is answered with the
/// original, briefly cached, and made in the background. A URL that is not
/// one of the platform's own uploads — a Wikipedia image, a template's stock
/// photo — is returned untouched.
library;

/// The grid width the server makes (`Uploads.thumb_width/0`).
const int kThumbnailWidth = 640;

/// MEDIA-AUDIT S1 (Sep 28 2026) – the viewing size the server makes beside
/// it (`Uploads.view_width/0`), for a photo opened full screen. Save still
/// takes the original.
const int kViewWidth = 1280;

/// The largest drawn size, in device pixels, the viewing size covers crisply
/// (a 4:3 photo's short edge at 1280).
const double kViewCovers = 960;

/// The largest drawn size, in DEVICE pixels, the thumbnail covers crisply.
/// Its long edge is 640, so a 4:3 photo's short edge is 480 — the side a
/// cover-cropped square tile has to fill.
const double kThumbnailCovers = 480;

const _thumbable = {'.png', '.jpg', '.jpeg', '.webp', '.gif'};

/// [url] as its grid thumbnail, or unchanged when it is not a platform upload.
String thumbnailUrl(String url) => _sized(url, kThumbnailWidth);

/// [url] at the viewing size, for a photo opened full screen (MEDIA-AUDIT
/// S1), or unchanged when it is not a platform upload.
String viewUrl(String url) => _sized(url, kViewWidth);

String _sized(String url, int width) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.hasQuery) return url;
  final path = uri.path;
  if (!path.contains('/files/prompt-uploads/')) return url;
  final dot = path.lastIndexOf('.');
  if (dot < 0 || !_thumbable.contains(path.substring(dot).toLowerCase())) return url;
  return uri.replace(queryParameters: {'w': '$width'}).toString();
}

/// The URL to draw [url] with at [logicalWidth] on a [devicePixelRatio]
/// screen: the thumbnail when it is crisp there, the viewing size when that
/// is, the original past both.
String photoUrlFor(String url, double logicalWidth, double devicePixelRatio) {
  if (!logicalWidth.isFinite) return url;
  final px = logicalWidth * devicePixelRatio;
  if (px <= kThumbnailCovers) return thumbnailUrl(url);
  if (px <= kViewCovers) return viewUrl(url);
  return url;
}
