// PUT IT ON A WEBSITE (PUBLIC-PAGE-PLAN, Sep 18 2026).
//
// The owner's ICP runs a restaurant, a class, a club – people who host but
// have no technical team. A true one-click install into every site builder
// does not exist, so this is the next best thing, in three doors:
//
//   * Copy code – one paste into the builder's Embed / HTML / Code box. The
//     frame sizes itself when the builder lets the little script run, and
//     still shows the events (scrolling inside) when it strips it.
//   * Send to whoever runs my website – most small businesses have one (a
//     nephew, an agency). The device's share sheet sends the code with the
//     steps, so for the host it really is one tap.
//   * Pick your builder – three short steps for the ones they are on.
//
// Two kinds, one sheet: `all` (every public event – Profile settings, set up
// once) and `one` (this event – a club's own site wants that club and nothing
// else; the People card). Both update themselves; the host never pastes again.
//
// Drawn in the event's colours when opened from an event ([tokens]), in the
// house colours from Profile settings (null).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// The builders a host can pick: where the code goes in each, and the plan it
/// needs when the cheapest one refuses code. Checked against each builder's
/// own help pages on Sep 18 2026 (PUBLIC-PAGE-PLAN has the links) – not tried
/// in a real editor.
const List<(String, String, List<String>, String?)> kWebsiteBuilders = [
  ('squarespace', 'Squarespace', [
    'Open the page and tap Edit.',
    'Add a block and choose Code.',
    'Paste the code, then Save.',
  ], 'Needs the Core plan or higher – the Personal plan can\'t take code.'),
  ('wix', 'Wix', [
    'In the Editor, click Add (+), then Embed, then HTML iframe.',
    'Click Enter Code, choose Code and paste it.',
    'Click Update, then Publish.',
  ], null),
  ('wordpress', 'WordPress', [
    'Edit the page and add a block (+).',
    'Choose Custom HTML.',
    'Paste the code, then Update.',
  ], 'On WordPress.com this needs a paid plan with hosting features turned on. A self-hosted WordPress site takes it on any plan.'),
  ('webflow', 'Webflow', [
    'Open the Add panel and drag in a Code Embed.',
    'Paste the code, then Save & Close.',
    'Publish the site.',
  ], 'Needs a paid Site plan (or a paid Workspace).'),
  ('shopify', 'Shopify', [
    'Online Store › Themes › Customize.',
    'Add section, then choose Custom Liquid.',
    'Paste the code, then Save.',
  ], null),
  ('godaddy', 'GoDaddy', [
    'Edit your website and add a section.',
    'Search for HTML and add it.',
    'Paste the code into Custom Code, then Publish.',
  ], 'GoDaddy puts code in a box of its own, so the list keeps a fixed height and scrolls inside.'),
  ('google_sites', 'Google Sites', [
    'Insert › Embed, then the Embed code tab.',
    'Paste the code and tap Next.',
    'Tap Insert, then Publish. Drag the box taller if the list is cut off.',
  ], null),
  ('square', 'Square Online', [
    'Website › Edit site, and open the page.',
    '+Add › Section › Embed code.',
    'Paste the code, then Publish.',
  ], 'Needs Square Online Plus or Premium.'),
  ('other', 'Something else', [
    'Look for a block called Embed, HTML or Code.',
    'Paste the code into it.',
    'Save and publish.',
  ], null),
];

/// Open the sheet. [kind] is 'all' or 'one'. [public] false (one event only)
/// warns that an invite-only event shows as "not public" on the website.
Future<void> showWebsiteEmbedSheet(
  BuildContext context, {
  required String kind,
  required String code,
  String? preview,
  bool public = true,
  int? buildId,
  DesignTokens? tokens,
}) {
  final body = WebsiteEmbedBody(
    kind: kind,
    code: code,
    preview: preview,
    public: public,
    buildId: buildId,
    tokens: tokens,
  );
  if (tokens != null) {
    return showEventPanel<void>(
      context: context,
      tokens: tokens,
      builder: (_) => EventPanelPage(title: 'Put it on a website', child: body),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: MimiHeading('Your events on your website')),
                  MimiCircleButton(
                    icon: Icons.close,
                    tooltip: 'Close',
                    onCard: true,
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              body,
            ],
          ),
        ),
      ),
    ),
  );
}

class WebsiteEmbedBody extends StatefulWidget {
  const WebsiteEmbedBody({
    super.key,
    required this.kind,
    required this.code,
    this.preview,
    this.public = true,
    this.buildId,
    this.tokens,
  });

  final String kind;
  final String code;
  final String? preview;
  final bool public;
  final int? buildId;
  final DesignTokens? tokens;

  @override
  State<WebsiteEmbedBody> createState() => _WebsiteEmbedBodyState();
}

class _WebsiteEmbedBodyState extends State<WebsiteEmbedBody> {
  String? _builder;
  final GlobalKey _sendKey = GlobalKey();

  DesignTokens? get _t => widget.tokens;
  Color get _text => _t?.text ?? context.house.text;
  Color get _muted => _t?.textMuted ?? context.house.muted;

  bool get _all => widget.kind == 'all';

  void _track(String event, [Map<String, dynamic> extra = const {}]) {
    FunnelClient.instance.track(
      event,
      buildId: widget.buildId,
      props: {'kind': widget.kind, ...extra},
    );
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    _track('embed_code_copied', {'builder': _builder ?? 'none'});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      const SnackBar(content: Text("Copied – paste it into your website's Embed, HTML or Code block.")),
    );
  }

  String _message() {
    final what = _all ? 'our upcoming events' : 'this event';
    final steps = kWebsiteBuilders
        .where((b) => b.$1 != 'other')
        .map((b) => '• ${b.$2}: ${b.$3.join(' ')}${b.$4 == null ? '' : ' (${b.$4})'}')
        .join('\n');
    return 'Hi! Could you put $what on our website? It comes from Mimi and keeps '
        'itself up to date – nobody has to touch it again.\n\n'
        'Paste this code into an Embed, HTML or Code block:\n\n'
        '${widget.code}\n\n'
        'Where that is in each builder:\n$steps';
  }

  Future<void> _send() async {
    final box = _sendKey.currentContext?.findRenderObject() as RenderBox?;
    final origin = (box != null && box.hasSize) ? box.localToGlobal(Offset.zero) & box.size : null;
    _track('embed_code_sent');
    try {
      await Share.share(
        _message(),
        subject: _all ? 'Our events, for the website' : 'Our event, for the website',
        sharePositionOrigin: origin,
      );
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: _message()));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Couldn't open the share sheet – the message is copied instead.")),
      );
    }
  }

  Future<void> _open() async {
    final url = widget.preview;
    if (url == null || url.isEmpty) return;
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final picked = _builder == null ? null : kWebsiteBuilders.firstWhere((b) => b.$1 == _builder);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _all
              ? 'Your upcoming public events, on your own website. Paste this once – '
                  'it updates itself whenever you add an event.'
              : 'This event on your own website – a club page, a school site. '
                  'It updates itself, and a series always shows its next round.',
          style: TextStyle(fontSize: MimiType.body, height: 1.4, color: _text),
        ),
        if (!widget.public) ...[
          const SizedBox(height: 10),
          Text(
            "This event is invite-only, so the website will say it isn't public. "
            'Switch Who can get in to Anyone with the link to show it.',
            style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, fontWeight: FontWeight.w600, color: _text),
          ),
        ],
        const SizedBox(height: 14),
        // The code, readable and selectable – a host who wants to see what
        // they are pasting can.
        Container(
          constraints: const BoxConstraints(maxHeight: 120),
          decoration: BoxDecoration(
            color: eventPanelGround(_t, house: context.house),
            borderRadius: BorderRadius.circular(12),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              widget.code,
              style: TextStyle(fontFamily: 'monospace', fontSize: MimiType.caption, height: 1.4, color: _text),
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Copy is the one main action, at its own width; "See how it looks"
        // is a link beside it (pattern 6: no button spans the row).
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: _copy,
              style: eventPanelPrimaryStyle(_t, house: context.house),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copy code'),
            ),
            if ((widget.preview ?? '').isNotEmpty)
              TextButton(
                onPressed: _open,
                style: eventPanelLinkStyle(_t, house: context.house),
                child: const Text('See how it looks'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        // A door, so a row in a card – it was a second full-width button.
        EventPanelCard(
          tokens: _t,
          platform: _t == null,
          children: [
            EventPanelRow(
              key: _sendKey,
              tokens: _t,
              platform: _t == null,
              icon: Icons.send_outlined,
              title: 'Send to whoever runs my website',
              subtitle: 'A message with the code and where it goes in each builder',
              onTap: _send,
            ),
          ],
        ),
        // DOING IT YOURSELF: which builder is a question with nine answers,
        // so it is a value row that opens the list (pattern 3) – it was a
        // button per builder, lit when picked, and a second tap unpicked it.
        const SizedBox(height: 14),
        Text(
          'Doing it yourself?',
          style: roleStyle(TextRole.section, tokens: _t, house: context.house),
        ),
        const SizedBox(height: 8),
        EventPanelChoice<String>(
          key: const ValueKey('embed-builder'),
          question: 'Your website builder',
          value: _builder,
          clearLabel: 'Pick your website builder',
          tokens: _t,
          platform: _t == null,
          options: [for (final b in kWebsiteBuilders) PanelOption(b.$1, b.$2, key: ValueKey('embed-builder-${b.$1}'))],
          onChanged: (v) => setState(() => _builder = v),
        ),
        if (picked != null) ...[
          const SizedBox(height: 12),
          for (var i = 0; i < picked.$3.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      '${i + 1}.',
                      style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: eventPanelInk(_t, house: context.house)),
                    ),
                  ),
                  Expanded(
                    child: Text(picked.$3[i], style: TextStyle(fontSize: MimiType.body, height: 1.35, color: _text)),
                  ),
                ],
              ),
            ),
          // The plan a builder needs, when its cheapest one refuses code – and
          // the way round it that works on every plan: a plain link.
          Text(
            [
              if (picked.$4 != null) picked.$4!,
              _all
                  ? "If your plan won't take code, add a link to your public page instead – that works on every plan."
                  : "If your plan won't take code, add a link to the event instead – that works on every plan.",
            ].join(' '),
            style: TextStyle(fontSize: MimiType.caption, height: 1.35, color: _muted),
          ),
        ],
      ],
    );
  }
}
