import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:http/http.dart' as http;

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import '../services/open_external_url.dart';
import '../snackbar_ext.dart';
import '../widgets/artwork_section.dart';
import '../widgets/event_panel.dart';
import '../widgets/motif_background.dart';
import 'image_save_stub.dart'
    if (dart.library.io) 'image_save_io.dart'
    if (dart.library.js_interop) 'image_save_web.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/house_palette.dart';

/// SHAREABLES — the three pictures of an event, in one place.
///
/// The share hub answers "who can open this and how do I send the link". This
/// answers the question underneath it: what does the thing I am sending
/// actually LOOK like. A host had no way to see that before pressing send.
///
/// Three surfaces, one identity:
///   * POSTER — 1080×1920, the story frame. The only one that leaves as a file.
///   * LINK — 1200×630, what a message unfurls into.
///   * EMAIL — the same card asset, at the top of every mail about this event.
///
/// All three are server-rendered PNGs behind credential-free URLs, which is
/// also why they can simply be `Image.network` here: the resvg renderer and
/// flutter_svg do NOT have the same features, so a picture the server drew is
/// the only one guaranteed to look the same everywhere it lands.
///
/// The artwork editor sits underneath rather than in a screen of its own. It
/// is the same `ArtworkSection` the theme sheet shows — one editor, surfaced
/// where the host is looking at its output, because two editors of one object
/// is the drift this codebase keeps paying for.
class ShareablesScreen extends StatefulWidget {
  const ShareablesScreen({
    super.key,
    required this.svc,
    required this.tokens,
    required this.buildId,
    this.onPickPhoto,
  });

  final BuildChannelService svc;
  final DesignTokens tokens;
  final int buildId;

  /// The host screen's existing upload flow, passed in rather than
  /// reimplemented — the same picker every other image goes through.
  final Future<String?> Function()? onPickPhoto;

  @override
  State<ShareablesScreen> createState() => _ShareablesScreenState();
}

enum _Surface { poster, flyer, link, email }

class _ShareablesScreenState extends State<ShareablesScreen> {
  _Surface _surface = _Surface.poster;
  bool _busy = false;

  // MEDIA-AUDIT U3 – the flyer's paper. US Letter where it is the paper in
  // the drawer (the US and Canada), A4 everywhere else; the host can switch.
  String? _paper;
  String _paperFor(BuildContext context) {
    if (_paper != null) return _paper!;
    final country = Localizations.maybeLocaleOf(context)?.countryCode?.toUpperCase();
    return (country == 'US' || country == 'CA') ? 'letter' : 'a4';
  }

  Map<String, dynamic>? get _shareables {
    final s = widget.svc.build?['shareables'];
    return s is Map ? Map<String, dynamic>.from(s) : null;
  }

  String? _url(String key) {
    final v = _shareables?[key];
    return (v is String && v.isNotEmpty) ? v : null;
  }

  String get _filename =>
      _url('poster_filename') ?? 'event-${widget.buildId}-poster.png';

  // Cache-bust on demand only. The URLs are deterministic by design (so a mail
  // client can cache one image across two emails about one event), which means
  // a regenerated motif would otherwise show the old picture here for as long
  // as the browser held it.
  int _bust = 0;

  String _bustable(String url) =>
      _bust == 0 ? url : '$url${url.contains('?') ? '&' : '?'}v=$_bust';

  Future<void> _withBytes(
    String url,
    Future<bool> Function(Uint8List bytes) act,
    String failure,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final resp = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
        throw Exception('status ${resp.statusCode}');
      }
      final ok = await act(resp.bodyBytes);
      if (!mounted) return;
      if (!ok) _say(failure);
    } catch (e) {
      debugPrint('shareable fetch failed: $e');
      if (mounted) _say(failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _say(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBarCapped(SnackBar(content: Text(message)));
  }

  Future<void> _savePoster(String url) => _withBytes(
    url,
    (b) async {
      final ok = await saveImageBytes(b, _filename);
      if (ok && mounted) {
        FunnelClient.instance.track('poster_saved', buildId: widget.buildId);
      }
      return ok;
    },
    "Couldn't save the poster. It's at its own link – open it and save it "
    "from there.",
  );

  Future<void> _sharePoster(String url) => _withBytes(
    url,
    (b) async {
      final ok = await shareImageBytes(
        b,
        _filename,
        _url('link') ?? '',
        null,
      );
      if (ok && mounted) {
        FunnelClient.instance.track('poster_shared', buildId: widget.buildId, props: {
          'host': widget.svc.isHost,
        });
      }
      return ok;
    },
    "Couldn't open the share sheet.",
  );

  // MEDIA-AUDIT U3 – the flyer leaves as a file to print: saved, or handed to
  // the device's share sheet (which is where Print lives on a device).
  Future<void> _saveFlyer(String url, String paper) => _withBytes(
    url,
    (b) async {
      final ok = await saveImageBytes(b, _url('flyer_${paper}_filename') ?? 'event-${widget.buildId}-flyer.png');
      if (ok && mounted) {
        FunnelClient.instance.track('flyer_saved', buildId: widget.buildId, props: {
          'paper': paper,
          'host': widget.svc.isHost,
        });
      }
      return ok;
    },
    "Couldn't save the flyer. It's at its own link – open it and save it from there.",
  );

  Future<void> _shareFlyer(String url, String paper) => _withBytes(
    url,
    (b) async {
      final ok = await shareImageBytes(
        b,
        _url('flyer_${paper}_filename') ?? 'event-${widget.buildId}-flyer.png',
        _url('link') ?? '',
        null,
      );
      if (ok && mounted) {
        FunnelClient.instance.track('flyer_shared', buildId: widget.buildId, props: {
          'paper': paper,
          'host': widget.svc.isHost,
        });
      }
      return ok;
    },
    "Couldn't open the share sheet.",
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final poster = _url('poster');
    final card = _url('card');
    final link = _url('link');

    final refresh = _circle(
      Icons.refresh,
      'Refresh',
      () => setState(() => _bust = DateTime.now().millisecondsSinceEpoch),
    );

    final body = ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 40),
        children: [
          _segments(scheme),
          const SizedBox(height: 18),
          switch (_surface) {
            _Surface.poster => _posterPane(scheme, poster, link),
            _Surface.flyer => _flyerPane(scheme, link),
            _Surface.link => _linkPane(scheme, card, link),
            _Surface.email => _emailPane(scheme, card),
          },
          // THIS SCREEN IS FOR SENDING. The whole artwork editor used to sit
          // under the previews — a second copy of the theme sheet's, most of
          // the screen's length, and out of sight of the preview it changed
          // anyway. One row now, opening the same editor on its own page;
          // coming back re-fetches the renders so they show the new look.
          // Every host's (UX-AUDIT-12: the artwork is the co-hosts' too).
          if (widget.svc.isHost) ...[
            const SizedBox(height: 22),
            Container(
              decoration: _cardDecoration(),
              clipBehavior: Clip.antiAlias,
              child: Material(
                type: MaterialType.transparency,
                child: EventPanelRow(
                  tokens: widget.tokens,
                  icon: Icons.palette_outlined,
                  title: 'Artwork',
                  subtitle: _artworkSummary(),
                  onTap: _openArtwork,
                ),
              ),
            ),
          ],
        ],
    );

    // Inside an event it is a page of the event panel (People pushes it);
    // anywhere else it keeps its own screen.
    if (EventPanel.isIn(context)) {
      return EventPanelPage(
        title: 'Shareables',
        scroll: false,
        actions: [refresh],
        child: body,
      );
    }

    // THE HOUSE TOP ROW, drawn the way the panel draws it and in the same
    // event colours, so the page does not change clothes with the door it was
    // opened from.
    final t = widget.tokens;
    final canBack = ModalRoute.of(context)?.canPop ?? false;
    return Theme(
      data: eventPanelTheme(t),
      child: Scaffold(
        backgroundColor: t.surface,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 64,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    if (canBack) ...[
                      _circle(
                        Icons.arrow_back,
                        'Back',
                        () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'Shareables',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.headingStyle('h3').copyWith(
                                fontSize: MimiType.panelTitle,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: t.textStrong,
                              ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    refresh,
                  ],
                ),
              ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }

  String _artworkSummary() {
    final variant = '${widget.svc.artwork?['variant'] ?? 'ground'}';
    final look = switch (variant) {
      'subject' => 'Bold',
      'photo' => 'Your photo',
      'none' => 'None',
      _ => 'Quiet',
    };
    return '$look – change the look or the words on it';
  }

  Future<void> _openArtwork() async {
    await showEventPanel<void>(
      context: context,
      tokens: widget.tokens,
      builder: (_) => EventPanelPage(
        title: 'Artwork',
        child: ArtworkSection(
          key: const ValueKey('shareables_artwork'),
          svc: widget.svc,
          tokens: widget.tokens,
          onPickPhoto: widget.onPickPhoto,
        ),
      ),
    );
    if (mounted) setState(() => _bust = DateTime.now().millisecondsSinceEpoch);
  }

  // THE ONE SWITCH (DESIGN-SYSTEM rule 4) in the event's colours. This was a
  // hand-built copy of it – the drift the one switch exists to end.
  Widget _segments(ColorScheme scheme) => MimiSwitch<_Surface>(
        value: _surface,
        expand: true,
        tokens: widget.tokens,
        onChanged: (s) => setState(() => _surface = s),
        // A guest passing a public event on gets the pictures they can send
        // (MEDIA-AUDIT U4); the email header is a host's.
        segments: [
          const MimiSegment(_Surface.poster, 'Poster'),
          const MimiSegment(_Surface.flyer, 'Flyer'),
          const MimiSegment(_Surface.link, 'Link'),
          if (widget.svc.isHost) const MimiSegment(_Surface.email, 'Email'),
        ],
      );

  // MEDIA-AUDIT U3 – THE PRINTABLE FLYER: the poster's look on paper, with a
  // big QR code that opens the event. For the hosts who put things on walls.
  Widget _flyerPane(ColorScheme scheme, String? link) {
    final paper = _paperFor(context);
    final url = _url('flyer_$paper');
    if (url == null) {
      return _empty(
        scheme,
        'The flyer is being made.',
        'It arrives with the event’s artwork. Give it a moment, then tap refresh.',
      );
    }
    return Column(
      children: [
        MimiSwitch<String>(
          value: paper,
          tokens: widget.tokens,
          onChanged: (p) => setState(() => _paper = p),
          segments: const [
            MimiSegment('a4', 'A4'),
            MimiSegment('letter', 'US Letter'),
          ],
        ),
        const SizedBox(height: 14),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: AspectRatio(
              aspectRatio: paper == 'letter' ? 1275 / 1650 : 1240 / 1754,
              child: _picture(scheme, url, radius: 6),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : () => _saveFlyer(url, paper),
              style: _primaryStyle(),
              icon: const Icon(Icons.download, size: 18),
              label: const Text('Save', style: _kButtonText),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _shareFlyer(url, paper),
              style: _pillStyle(),
              icon: const Icon(Icons.print_outlined, size: 18),
              label: const Text('Print or share', style: _kButtonText),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _note(
          scheme,
          'For a wall, a window or a table. The code opens the event – move the '
          'date and the flyer reprints itself.',
        ),
        if (link != null) ...[
          const SizedBox(height: 12),
          _linkRow(scheme, link),
        ],
      ],
    );
  }

  // ── panes ──────────────────────────────────────────────────────────────────

  Widget _posterPane(ColorScheme scheme, String? poster, String? link) {
    if (poster == null) {
      return _empty(
        scheme,
        'The poster is being made.',
        'It arrives with the event’s artwork. Give it a moment, then tap '
            'refresh.',
      );
    }
    return Column(
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: AspectRatio(
              aspectRatio: 1080 / 1920,
              child: _picture(scheme, poster, radius: 10),
            ),
          ),
        ),
        const SizedBox(height: 16),
        // Save is the one main action here, at its own width; Share sits
        // beside it as a pill (pattern 6: no half-and-half pair spanning the
        // row).
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : () => _savePoster(poster),
              style: _primaryStyle(),
              icon: const Icon(Icons.download, size: 18),
              label: const Text('Save', style: _kButtonText),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _sharePoster(poster),
              style: _pillStyle(),
              icon: const Icon(Icons.ios_share, size: 18),
              label: const Text('Share', style: _kButtonText),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _note(
          scheme,
          'Sized for a story. The words are drawn by Mimi, not baked into the '
          'picture – move the date and the poster reprints itself.',
        ),
        if (link != null) ...[
          const SizedBox(height: 12),
          _linkRow(scheme, link),
        ],
      ],
    );
  }

  Widget _linkPane(ColorScheme scheme, String? card, String? link) {
    if (card == null) {
      return _empty(
        scheme,
        'No link preview yet.',
        'It appears once the event has a title and a look.',
      );
    }
    return Column(
      children: [
        // Shown inside a message, because that is where it is seen. A card
        // looks different on its own than it does under a line of chat.
        Container(
          decoration: _cardDecoration(),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if ((widget.svc.shareText ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                  child: Text(
                    widget.svc.shareText!,
                    style: TextStyle(fontSize: MimiType.body, color: widget.tokens.text),
                  ),
                ),
              // THE INVITE MESSAGE IS EDITED WHERE IT IS SEEN: over the card
              // it travels with, which is exactly what Share sends.
              // Any host (the server's set_share_text is host-gated).
              if (widget.svc.isHost)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: _linkStyle(),
                      onPressed: () => showInviteMessageEditor(context, widget.svc)
                          .then((_) {
                        if (mounted) setState(() {});
                      }),
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: Text(
                        widget.svc.shareTextCustom ? 'Edit the message' : 'Write your own message',
                      ),
                    ),
                  ),
                ),
              AspectRatio(
                aspectRatio: 1200 / 630,
                child: _picture(scheme, card, radius: 0),
              ),
              if (link != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 9, 14, 11),
                  child: Text(
                    link.replaceFirst(RegExp(r'^https?://'), ''),
                    style: TextStyle(
                      fontSize: MimiType.caption,
                      color: widget.tokens.textMuted,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _note(
          scheme,
          'What a message unfurls into. Chat apps cache these, so a look you '
          'change now shows on the next send, not on one already out.',
        ),
        if (link != null) ...[
          const SizedBox(height: 12),
          _linkRow(scheme, link),
        ],
      ],
    );
  }

  Widget _emailPane(ColorScheme scheme, String? card) {
    if (card == null) {
      return _empty(
        scheme,
        'No email header yet.',
        'It appears once the event has a title and a look.',
      );
    }
    return Column(
      children: [
        Container(
          decoration: _cardDecoration(),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                child: Text(
                  '${widget.svc.build?['title'] ?? 'Your event'}: 3 days to go',
                  style: TextStyle(
                    fontSize: MimiType.rowTitle,
                    fontWeight: FontWeight.w700,
                    color: widget.tokens.text,
                  ),
                ),
              ),
              AspectRatio(
                aspectRatio: 1200 / 630,
                child: _picture(scheme, card, radius: 0),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                child: Text(
                  'Every email about this event wears the event, not Mimi – '
                  'the invitation, a blast, an alert and a rejoin code.',
                  style: TextStyle(
                    fontSize: MimiType.rowLine,
                    height: 1.45,
                    color: widget.tokens.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── pieces ─────────────────────────────────────────────────────────────────

  Widget _picture(ColorScheme scheme, String url, {required double radius}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.network(
        _bustable(url),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        loadingBuilder: (_, child, progress) => progress == null
            ? child
            : ColoredBox(
                color: eventPanelGround(widget.tokens, house: context.house),
                child: const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
        // THE FALLBACK IS THE EVENT, not an apology.
        //
        // The old empty state said "this one isn't ready yet", which is a
        // guess dressed as a fact: the picture is rendered on the server and
        // this end cannot tell a cold render from a renderer that is not
        // running. So draw the event's OWN artwork and title from what the
        // client already holds, say plainly that the picture did not arrive,
        // and offer the URL — which is also the one thing that diagnoses it.
        errorBuilder: (_, __, ___) => _unrendered(scheme, url),
      ),
    );
  }

  // A stand-in drawn from the artwork this client already has. It is not the
  // shareable and never pretends to be — it is the event, so the host can see
  // that the look is right while the picture of it is missing.
  Widget _unrendered(ColorScheme scheme, String url) {
    final motif = widget.svc.motif;
    final art = MotifPaint.paint(
      (motif?['hero'] ?? motif?['background']) as String?,
      widget.tokens,
      motif: motif,
    );
    final title = '${widget.svc.build?['title'] ?? 'Your event'}';

    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: widget.tokens.bg),
        if (art != null) Positioned.fill(child: MotifPreview(svg: art)),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  widget.tokens.bg.withValues(alpha: 0.35),
                  widget.tokens.bg.withValues(alpha: 0.94),
                ],
              ),
            ),
          ),
        ),
        Center(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: roleStyle(TextRole.section, tokens: widget.tokens, house: context.house),
                ),
                const SizedBox(height: 8),
                Text(
                  "The picture of this didn't come back from the server. "
                  'The look is right – it is the render that is missing.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: MimiType.rowLine,
                    height: 1.4,
                    color: widget.tokens.textMuted,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      style: _pillStyle(),
                      onPressed: () => setState(
                        () => _bust = DateTime.now().millisecondsSinceEpoch,
                      ),
                      icon: const Icon(Icons.refresh, size: 15),
                      label: const Text('Try again', style: _kButtonText),
                    ),
                    // Opening it is also the diagnosis: a picture means the
                    // fetch failed here, an error page means the render did.
                    FilledButton.icon(
                      style: _pillStyle(),
                      onPressed: () async {
                        final ok = await openExternalUrl(url);
                        if (!ok && mounted) _say("Couldn't open that link.");
                      },
                      icon: const Icon(Icons.open_in_new, size: 15),
                      label: const Text('Open it', style: _kButtonText),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _linkRow(ColorScheme scheme, String link) {
    return Row(
      children: [
        Expanded(
          child: Text(
            link.replaceFirst(RegExp(r'^https?://'), ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: MimiType.rowLine, color: widget.tokens.textMuted),
          ),
        ),
        const SizedBox(width: 10),
        FilledButton.icon(
          style: _pillStyle(),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: link));
            _say('Link copied');
          },
          icon: const Icon(Icons.link, size: 16),
          label: const Text('Copy', style: _kButtonText),
        ),
      ],
    );
  }

  Widget _note(ColorScheme scheme, String text) => Text(
    text,
    style: TextStyle(
      fontSize: MimiType.rowLine,
      height: 1.45,
      color: widget.tokens.textMuted,
    ),
  );

  Widget _empty(ColorScheme scheme, String title, String body) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(22),
    decoration: _cardDecoration(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: MimiType.lead,
            fontWeight: FontWeight.w700,
            color: widget.tokens.text,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          body,
          style: TextStyle(
            fontSize: MimiType.rowLine,
            height: 1.45,
            color: widget.tokens.textMuted,
          ),
        ),
      ],
    ),
  );

  // ── the house pieces, in the event's colours ──────────────────────────────
  //
  // From the ONE copy in widgets/event_panel.dart, with `widget.tokens` passed
  // explicitly: this screen also opens as a route of its own (the share hub
  // pushes it), where there is no panel scope to read the palette from.

  static const TextStyle _kButtonText =
      TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800);

  BoxDecoration _cardDecoration() => eventPanelCardDecoration(widget.tokens, house: context.house);

  /// An everyday action: the quiet ground, in ink.
  ButtonStyle _pillStyle() => eventPanelPillStyle(widget.tokens, height: 38, house: context.house);

  /// The one main action: the accent, with its own ink.
  ButtonStyle _primaryStyle() => eventPanelPrimaryStyle(widget.tokens, height: 38, house: context.house);

  /// A quiet link: ink, no ground.
  ButtonStyle _linkStyle() => eventPanelLinkStyle(widget.tokens, house: context.house);

  Widget _circle(IconData icon, String tooltip, VoidCallback onPressed) =>
      EventPanelCircleButton(
        tokens: widget.tokens,
        icon: icon,
        tooltip: tooltip,
        onPressed: onPressed,
      );
}

/// THE INVITE MESSAGE — the words Share sends over the link. Empty resets
/// to the platform's line for the event's time shape (GAP-PLAN A4). One
/// editor, opened from Shareables' link preview, where the words are seen.
Future<void> showInviteMessageEditor(
  BuildContext context,
  BuildChannelService svc,
) {
  final ctl = TextEditingController(text: svc.shareText ?? '');
  var busy = false;

  // The event's colours when opened from inside the panel (Shareables' link
  // preview is); the platform fallback otherwise.
  final t = EventPanelScope.find(context)?.tokens ??
      DesignTokens.fallback(Theme.of(context).brightness);
  final ink = eventPanelInk(t, house: context.house);

  return showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setLocal) {
        Future<void> save(String text) async {
          setLocal(() => busy = true);
          final r = await svc.setShareText(text);
          if (!context.mounted) return;
          setLocal(() => busy = false);
          if (r['ok'] == true) {
            Navigator.pop(dialogContext);
          } else {
            ScaffoldMessenger.of(context).showSnackBarCapped(
              SnackBar(
                content: Text(r['message']?.toString() ?? 'Try again.'),
                backgroundColor: Colors.red,
              ),
            );
          }
        }

        return AlertDialog(
          backgroundColor: t.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Text('Invite message'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Goes out with your link when you tap Share. Keep it to a '
                  'sentence or two.',
                  style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctl,
                  maxLines: 4,
                  minLines: 2,
                  maxLength: 280,
                  autofocus: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: "You're invited to …",
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (svc.shareTextCustom)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: ink),
                onPressed: busy ? null : () => save(''),
                child: const Text('Use default'),
              ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: ink),
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: t.accent,
                foregroundColor: t.onAccent,
                disabledBackgroundColor: eventPanelGround(t, house: context.house),
                disabledForegroundColor: t.textFaint,
                elevation: 0,
                shape: const StadiumBorder(),
              ),
              onPressed: busy ? null : () => save(ctl.text),
              child: const Text('Save'),
            ),
          ],
        );
      },
    ),
  );
}
