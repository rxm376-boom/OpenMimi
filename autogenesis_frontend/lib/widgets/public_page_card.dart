// YOUR PUBLIC PAGE (PUBLIC-PAGE-PLAN, Sep 18 2026).
//
// Profile settings, because it is ACCOUNT-level and set up once (the owner's
// call: "its not event level, its account level, and it's only set once").
// Two things a host does with it:
//
//   * the link – mimi.example/<handle>, all their public events on one page,
//     for an Instagram bio or anywhere a link goes;
//   * the all-events website embed – their events on their own site,
//     updating itself.
//
// What goes ON the page is decided per event, in the event's settings
// ("Everyone – on my public page"), and never automatically: this card says
// which events are there and where to change it. The server answers
// `public_page`; nothing here decides anything.
//
// THE SWITCH (owner, Sep 27 2026): the page exists only when the host turns
// it on – it is mostly for businesses and clubs, and most hosts want only
// their profile inside Mimi. Off, the card is the switch and what the page is
// for; switching it off keeps every setting, so on again restores the page.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../services/funnel_client.dart';
import '../snackbar_ext.dart';
import '../ui/public_page_customize_screen.dart';
import 'mimi_ui.dart';
import 'website_embed_sheet.dart';
import '../services/host_scope.dart';

class PublicPageCard extends StatefulWidget {
  const PublicPageCard({super.key, required this.svc, this.showHeading = true});

  final HostScope svc;

  /// False on its own page in Profile settings, whose title names it.
  final bool showHeading;

  @override
  State<PublicPageCard> createState() => _PublicPageCardState();
}

class _PublicPageCardState extends State<PublicPageCard> {
  Map<String, dynamic>? _page;
  bool _failed = false;
  final GlobalKey _shareKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final page = await widget.svc.publicPage();
    if (!mounted) return;
    setState(() {
      _page = page ?? _page;
      _failed = page == null && _page == null;
    });
  }

  String get _url => '${_page?['url'] ?? ''}';

  bool _switching = false;

  Future<void> _setOn(bool on, {bool offerUndo = true}) async {
    setState(() => _switching = true);
    try {
      final page = await widget.svc.setPublicPage({'enabled': on});
      if (!mounted) return;
      setState(() => _page = page);
      // Off takes effect at once – the link in somebody's bio stops opening
      // a page – so a slip of the finger gets its way back.
      if (!on && offerUndo) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: const Text('Your public page is off – everything on it is kept.'),
            action: SnackBarAction(label: 'Undo', onPressed: () => _setOn(true, offerUndo: false)),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _url));
    FunnelClient.instance.track('public_page_shared', props: {'how': 'copy'});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      const SnackBar(content: Text('Copied – paste it in your bio or anywhere a link goes.')),
    );
  }

  Future<void> _share() async {
    final box = _shareKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = (box != null && box.hasSize) ? box.localToGlobal(Offset.zero) & box.size : null;
    FunnelClient.instance.track('public_page_shared', props: {'how': 'share'});
    try {
      await Share.share(_url, sharePositionOrigin: origin);
    } catch (_) {
      await _copy();
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final hasPage = page?['has_page'] == true;
    final events = (page?['events'] is List)
        ? (page!['events'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
        : const <Map<String, dynamic>>[];

    final String line;
    if (page == null) {
      line = _failed ? "Couldn't load your public page just now." : 'Loading…';
    } else if (!hasPage) {
      line = 'For businesses and clubs: one link with your events for an Instagram bio, '
          'and your events on your own website. Off, nobody finds a page for you – '
          'your profile inside Mimi stays as it is.';
    } else if (events.isEmpty) {
      line = 'Nothing on it yet. To add an event, open its settings and choose '
          'Everyone – on my public page.';
    } else {
      final pinned = events.where((e) => e['pinned'] == true).length;
      line = '${events.length} ${events.length == 1 ? 'event' : 'events'} on it'
          '${pinned > 0 ? ', $pinned pinned to the top' : ''}. '
          "Choose which in each event's settings, under Where it's shown.";
    }

    return MimiCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.showHeading) ...[
                  const MimiHeading('Your public page'),
                  const SizedBox(height: 4),
                ],
                if (page != null)
                  MergeSemantics(
                    child: Row(
                      children: [
                        MimiToggle(
                          key: const ValueKey('public-page-switch'),
                          value: hasPage,
                          onChanged: _switching ? null : (on) => _setOn(on),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Public page',
                            style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: context.house.text),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (page != null) const SizedBox(height: 4),
                Text(line, style: TextStyle(fontSize: MimiType.caption, height: 1.35, color: context.house.muted)),
              ],
            ),
          ),
          if (hasPage) ...[
            Divider(height: 1, thickness: 1, color: context.house.hairline),
            // The link itself, with the two things done to it.
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
              child: Row(
                children: [
                  const MimiIconDot(Icons.public),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      _url.replaceFirst(RegExp(r'^https?://'), ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: context.house.text),
                    ),
                  ),
                  MimiLink(label: 'Copy', onPressed: _copy),
                  KeyedSubtree(
                    key: _shareKey,
                    child: MimiCircleButton(icon: Icons.ios_share, tooltip: 'Share', onCard: true, onPressed: _share),
                  ),
                ],
              ),
            ),
            for (final e in events.take(5)) ...[
              Divider(height: 1, thickness: 1, indent: 64, color: context.house.hairline),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 50,
                      child: Center(
                        child: Text(
                          _emoji('${e['icon'] ?? ''}'),
                          style: const TextStyle(fontSize: MimiType.section),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '${e['title'] ?? 'An event'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: MimiType.body, color: context.house.text),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (events.length > 5)
              Padding(
                padding: const EdgeInsets.fromLTRB(78, 0, 14, 10),
                child: Text('and ${events.length - 5} more',
                    style: TextStyle(fontSize: MimiType.caption, color: context.house.muted)),
              ),
            Divider(height: 1, thickness: 1, color: context.house.hairline),
            // PUBLIC-PAGE-PLAN part 2: the look, the words, the order and the
            // layout – for the page and the website list at once.
            MimiRow(
              icon: Icons.palette_outlined,
              title: 'Customize',
              subtitle: 'Look, words, order and layout',
              onTap: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => HouseScope(child: PublicPageCustomizeScreen(svc: widget.svc, page: page!)),
                  ),
                );
                _load();
              },
            ),
            Divider(height: 1, thickness: 1, indent: 64, color: context.house.hairline),
            MimiRow(
              icon: Icons.code,
              title: 'Put your events on your website',
              subtitle: 'Set it up once – it updates itself',
              onTap: () => showWebsiteEmbedSheet(
                context,
                kind: 'all',
                code: '${page?['embed_code'] ?? ''}',
                preview: '${page?['embed_preview'] ?? ''}',
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _emoji(String icon) => icon.isEmpty || icon.startsWith('hero-') || RegExp(r'^[\x00-\x7F]+$').hasMatch(icon) ? '📅' : icon;
}
