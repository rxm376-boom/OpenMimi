// Web implementations for AudioPlayer, VideoEmbed and MediaCard, rendered
// through platform views — dependency-free (no audio/video packages): a native
// <audio controls> element and an <iframe> for third-party players. Mirrors the
// pdf_view_web.dart pattern.
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'embed_urls.dart';

const bool mediaInlineSupported = true;
const bool videoInlineSupported = true;

// Third-party PROVIDER embeds (the Spotify / SoundCloud / YouTube players) run
// here and only here. The distinction matters for MediaCard: a Spotify iframe
// plays the FULL track for a viewer signed into Spotify Premium in this same
// browser, and degrades to a 30s preview otherwise. Inside a mobile WebView
// nobody is signed in, so native deliberately renders our own card instead —
// see the stub.
const bool embedInlineSupported = true;

final Set<String> _registered = <String>{};

Widget buildAudioView(String src) {
  final viewType = 'mimi-audio-${src.hashCode}';
  if (!_registered.contains(viewType)) {
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int _) {
      final el = web.HTMLAudioElement()
        ..src = src
        ..controls = true
        ..style.width = '100%';
      return el;
    });
    _registered.add(viewType);
  }
  return HtmlElementView(viewType: viewType);
}

/// A VideoEmbed url — normalized here because it may have been authored
/// directly in the AST rather than resolved by the server.
Widget buildVideoView(String url, double height) =>
    buildEmbedView(embedUrlFor(url), height);

/// An ALREADY-NORMALIZED embed url (MediaCard's server-resolved `embed_url`).
/// Nothing is inferred from it — the server already decided.
Widget buildEmbedView(String embedUrl, double height) {
  final viewType = 'mimi-embed-${embedUrl.hashCode}';
  if (!_registered.contains(viewType)) {
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int _) {
      final iframe = web.HTMLIFrameElement()
        ..src = embedUrl
        ..allow =
            'autoplay; encrypted-media; picture-in-picture; clipboard-write'
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%';
      return iframe;
    });
    _registered.add(viewType);
  }
  return SizedBox(height: height, child: HtmlElementView(viewType: viewType));
}
