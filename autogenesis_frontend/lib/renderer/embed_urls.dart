// Embed-URL normalization, shared by the web and native media implementations.
//
// WHY THIS FILE EXISTS: media_embed_web.dart and media_embed_stub.dart each
// carried their own copy of this logic, and the copies drifted. The web one
// matched a bare `?v=` query param on ANY host, so a Vimeo (or Loom, or
// internal) link carrying a `v` param was silently rewritten into a broken
// YouTube embed — on web only, which is the worst place for a platform-specific
// bug to hide. One implementation, imported by both, cannot drift.
//
// This is a FALLBACK path. Anything the owner adds through MediaCard is
// resolved server-side by Providers.MediaLink, which returns a canonical
// `embed_url` and knows far more than a URL pattern can (titles, artwork,
// previews, provider quirks). This function exists for VideoEmbed nodes whose
// url was authored directly in the AST or stored before that resolver existed.

/// Turn a share URL into something that can go in an iframe/WebView.
///
/// Returns the input unchanged when there's nothing to do — an already-embed
/// URL, a Cloudflare Stream player URL, a direct .mp4, or an unrecognized host.
String embedUrlFor(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return url;

  final host = u.host.toLowerCase();

  if (host == 'youtu.be' ||
      host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtube-nocookie.com' ||
      host.endsWith('.youtube-nocookie.com')) {
    final id = youtubeId(url);
    if (id.isEmpty) return url;
    final start = youtubeStartSeconds(url);
    return start > 0
        ? 'https://www.youtube.com/embed/$id?start=$start'
        : 'https://www.youtube.com/embed/$id';
  }

  if (host == 'open.spotify.com') {
    // /track/<id>, /album/<id>, /playlist/<id>, /episode/<id>, and the
    // locale-prefixed /intl-xx/track/<id> shape Spotify shares by default.
    final segs = u.pathSegments
        .where((s) => s.isNotEmpty && !s.startsWith('intl-'))
        .toList();
    if (segs.length >= 2 && _spotifyTypes.contains(segs[0])) {
      return 'https://open.spotify.com/embed/${segs[0]}/${segs[1]}';
    }
    return url;
  }

  if (host == 'vimeo.com' || host.endsWith('.vimeo.com')) {
    if (host.startsWith('player.')) return url; // already the player
    final id = u.pathSegments.firstWhere(
      (s) => int.tryParse(s) != null,
      orElse: () => '',
    );
    return id.isNotEmpty ? 'https://player.vimeo.com/video/$id' : url;
  }

  return url;
}

const Set<String> _spotifyTypes = {
  'track',
  'album',
  'playlist',
  'episode',
  'show',
  'artist',
};

/// Extract a YouTube video id from every shape YouTube shares:
/// `watch?v=`, `youtu.be/<id>`, `/embed/<id>`, `/shorts/<id>`, `/live/<id>`.
///
/// HOST-GATED on purpose — see the note at the top of this file. Mirrors
/// Providers.MediaLink.youtube_id/1 on the server; keep the two in step.
String youtubeId(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return '';

  final host = u.host.toLowerCase();
  final isYoutube = host == 'youtu.be' ||
      host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtube-nocookie.com' ||
      host.endsWith('.youtube-nocookie.com');
  if (!isYoutube) return '';

  final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();

  if (host == 'youtu.be') {
    return segs.isNotEmpty ? _clipId(segs.first) : '';
  }

  final v = u.queryParameters['v'];
  if (v != null && v.isNotEmpty) return _clipId(v);

  for (final marker in const ['embed', 'shorts', 'live', 'v']) {
    final i = segs.indexOf(marker);
    if (i >= 0 && i + 1 < segs.length) return _clipId(segs[i + 1]);
  }

  return '';
}

/// `?t=90`, `?t=1m30s`, `?start=90` → seconds. 0 when absent or unparseable.
int youtubeStartSeconds(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return 0;

  final raw = u.queryParameters['start'] ?? u.queryParameters['t'] ?? '';
  if (raw.isEmpty) return 0;

  final plain = int.tryParse(raw);
  if (plain != null) return plain < 0 ? 0 : plain;

  final m = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$').firstMatch(raw);
  if (m == null || m.group(0)!.isEmpty) return 0;

  final h = int.tryParse(m.group(1) ?? '0') ?? 0;
  final min = int.tryParse(m.group(2) ?? '0') ?? 0;
  final s = int.tryParse(m.group(3) ?? '0') ?? 0;
  return h * 3600 + min * 60 + s;
}

String _clipId(String s) => s.length > 24 ? s.substring(0, 24) : s;

/// True when [url] points at a media file we can hand to a player element
/// directly, rather than something that needs an embed page.
bool isDirectAudio(String url) => _hasExt(url, _audioExts);
bool isDirectVideo(String url) => _hasExt(url, _videoExts);

const List<String> _audioExts = [
  '.mp3',
  '.m4a',
  '.aac',
  '.ogg',
  '.opus',
  '.wav',
  '.flac',
];
const List<String> _videoExts = ['.mp4', '.mov', '.m4v', '.webm'];

bool _hasExt(String url, List<String> exts) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  for (final e in exts) {
    if (path.endsWith(e)) return true;
  }
  return false;
}
