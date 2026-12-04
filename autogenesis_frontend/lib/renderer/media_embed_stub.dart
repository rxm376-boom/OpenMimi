import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show Text;
import 'package:webview_flutter/webview_flutter.dart';

import 'embed_urls.dart';

/// Non-web platforms.
///
/// AUDIO: no dependency-free inline player, so the renderer shows a link-card
/// fallback (see _mediaFallback in ast_renderer.dart).
///
/// VIDEO: plays inline via a WebView hosting the managed-pipeline (Cloudflare
/// Stream) player — the same adaptive player the web build embeds in an iframe.
/// This is how "plays on any device" holds on native: an uploaded iPhone clip
/// is transcoded server-side, so the player streams a format the device can
/// play. Guarded to the platforms webview_flutter supports (iOS/Android/macOS);
/// on desktop (Windows/Linux) we show a small note instead of a blank box.
const bool mediaInlineSupported = false;
const bool videoInlineSupported = true;

/// "Can this platform host ANY third-party provider iframe, including one that
/// depends on a signed-in browser session?" False here, true on web.
///
/// This is not a blanket "no embeds on native" — buildEmbedView below happily
/// WebViews a YouTube or Vimeo player, which is how VideoEmbed has always
/// worked. It's specifically about SESSION-DEPENDENT embeds: a Spotify iframe
/// only plays a full track for a viewer already signed into Spotify Premium in
/// that browser profile, and inside an app WebView nobody is — so it renders a
/// login wall dressed as a player. MediaCard reads this flag and, on native,
/// falls back to its own card for those providers: real artwork, real title
/// and artist, the 30s preview we source from Apple (which plays anywhere),
/// and an open-out that hands off to the app the person actually has.
const bool embedInlineSupported = false;

Widget buildAudioView(String src) => const SizedBox.shrink();

Widget buildVideoView(String url, double height) =>
    buildEmbedView(embedUrlFor(url), height);

Widget buildEmbedView(String embedUrl, double height) {
  final p = defaultTargetPlatform;
  final webviewOk = p == TargetPlatform.iOS ||
      p == TargetPlatform.android ||
      p == TargetPlatform.macOS;
  if (!webviewOk) {
    return SizedBox(
      height: height,
      child: const Center(child: Text('This video plays on web and mobile.')),
    );
  }
  return _WebviewVideo(url: embedUrl, height: height);
}

class _WebviewVideo extends StatefulWidget {
  final String url;
  final double height;

  const _WebviewVideo({required this.url, required this.height});

  @override
  State<_WebviewVideo> createState() => _WebviewVideoState();
}

class _WebviewVideoState extends State<_WebviewVideo> {
  late WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = _make(widget.url);
  }

  // The owner CAN change the video without this widget being rebuilt from
  // scratch (the "Change" pencil swaps the url in place), and the original
  // only ever called loadRequest in initState — so the old clip kept playing
  // until something else forced a remount.
  @override
  void didUpdateWidget(covariant _WebviewVideo old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      setState(() => _controller = _make(widget.url));
    }
  }

  WebViewController _make(String url) => WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..loadRequest(Uri.parse(url));

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: WebViewWidget(controller: _controller),
    );
  }
}
