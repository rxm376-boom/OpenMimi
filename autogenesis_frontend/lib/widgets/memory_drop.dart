// FACTS-HANDOFF §1 — THE LEAVE-BEHIND HOME, drawn by the platform.
//
// WHY THIS IS NOT A COMPONENT. For eight months the `memories` pointer was a
// DECLARATION and nothing guaranteed one: 4 of 84 exemplars declared it, 48 of
// the 52 occasions that obviously leave something behind had nowhere for a
// photograph to land, and the platform asked for them anyway — in the wrap
// line the day after. Every READ surface was
// built (the album, the archive wall, the tile, the memory view, approvals,
// likes, the "photos arrived" push) and the WRITE was left to whatever the
// model happened to draw.
//
// So the platform draws it, the way it draws the masthead and the RSVP: the
// rows live in a reserved collection nobody authored, the payload arrives per
// socket on `$memories`, and nothing generated enters the tree. A page that
// declares its own `memories` pointer gets `{on: false}` and keeps the gallery
// it built — the declaration IS the opt-out — and `builds.photo_drop` is the
// host's.
//
// ACCOUNTS ONLY, her call: a link-only guest sees the photographs and gets the
// sign-in line in place of the button. It is the one prompt in the product with
// an obvious reason behind it — the picture becomes theirs and follows them
// into their own memories — so it is written as an invitation, not a refusal.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/accessibility.dart';
import '../services/open_external_url.dart';
import '../services/photo_urls.dart';
import 'adder_avatar.dart';
import 'hover_builder.dart';
import 'event_panel.dart';
import 'photo_pager.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// The synthetic node type the renderer appends for this block. Not a
/// component: nothing may declare it, no validator knows it, and it exists
/// only between `_page` building its child list and the switch that draws it.
const String kMemoryDropType = '__memory_drop__';

/// UX-AUDIT M5: the marker `_page` puts on the ONE top-level section that
/// hosts the drop inside it (the page's `role: "memories"` section). Only ever
/// on a render-time copy of the node, never in the tree.
const String kHostsMemoryDrop = '__hosts_memory_drop__';

class MemoryDrop extends StatelessWidget {
  const MemoryDrop({
    super.key,
    required this.data,
    required this.tokens,
    required this.onAdd,
    this.look = 'sheet',
    this.header = const [],
    this.footer = const [],
    required this.onRemove,
    this.onApprove,
    this.onHide,
    this.onOpen,
    this.onSaveAll,
    this.onPerson,
  });

  /// Open the card of whoever added a photo (the avatar on its tile).
  final void Function(String memberKey)? onPerson;

  /// The `$memories` payload: `{on, can_add, can_moderate, gated, sign_in,
  /// items:[{url, kind, caption, at, id, mine, pending, hidden}]}`.
  ///
  /// `pending` is "not approved" and `hidden` is the subset a host kept
  /// hidden or took back. Only whoever added a hidden photo and the hosts ever
  /// receive its row, and its author is told "Only you" — never a refusal.
  final Map<String, dynamic> data;
  final DesignTokens tokens;

  /// COMPONENT-CONTRACT-PLAN §5 – the drop's look, the page's choice:
  /// `sheet` (a dense contact sheet, the default), `wall` (big photos, two
  /// across) or `strip` (one row that scrolls sideways). Adding, approving,
  /// hearts and saving are the same in every look.
  final String look;
  final List<Widget> header;
  final List<Widget> footer;

  /// Pick and upload. The screen owns the picker — the same one every other
  /// image in the product goes through.
  final VoidCallback onAdd;
  final void Function(String id) onRemove;

  /// A host's two gate acts (photo approval on): let it through, or keep it
  /// hidden / take the approval back. Neither deletes anything. Null leaves
  /// the long-press as the plain take-down it always was.
  final void Function(String id)? onApprove;
  final void Function(String id)? onHide;

  /// Open the drop full screen at this item (index into the photos and clips,
  /// in drop order) — where the heart, the cover and save live. The screen
  /// owns the viewer because the viewer needs the event's channel.
  final void Function(int index)? onOpen;

  /// Save every photo and clip this viewer can see.
  final VoidCallback? onSaveAll;

  List<Map<String, dynamic>> get _items => (data['items'] as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  /// AFTER-PLAN §4 — does this drop take documents as well? The SERVER's
  /// answer (`Memories.takes_files?/1`), carried on the payload; the drop only
  /// words itself by it, and both server doors ask again.
  bool get _takesFiles => data['files'] == true;

  @override
  Widget build(BuildContext context) {
    final tok = tokens;
    final items = _items;
    final canAdd = data['can_add'] == true;
    final canModerate = data['can_moderate'] == true;

    return Container(
      width: double.infinity,
      padding: tok.pad('normal'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...header,
          Row(
            children: [
              // AFTER-PLAN §4: a series, a drive or a decision keeps files as
              // well, and a drop called "Photos" would tell its guests the
              // one thing they are least likely to have is all it takes.
              Expanded(
                child: Text(
                  _takesFiles ? 'Photos and files' : 'Photos',
                  style: tok.headingStyle('h3'),
                ),
              ),
              if (items.isNotEmpty && onSaveAll != null)
                IconButton(
                  tooltip: 'Save all',
                  onPressed: onSaveAll,
                  icon: Icon(Icons.download_rounded, size: 20, color: tok.textMuted),
                ),
              if (canAdd)
                TextButton.icon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: Text(
                    items.isEmpty
                        ? (_takesFiles ? 'Add photos, videos or files' : 'Add photos or videos')
                        : 'Add',
                    // "Add" alone is clear beside a grid you can see; heard,
                    // it says nothing about what (M6).
                    semanticsLabel: _takesFiles ? 'Add photos, videos or files' : 'Add photos or videos',
                  ),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
          if (items.isEmpty)
            _empty(tok, canAdd)
          else
            _grid(context, tok, items, canModerate),
          // WHAT THE GATE MEANS, said once and only where it applies. A host
          // who turned approval on sees this; a guest whose own picture is
          // waiting is told on the picture itself, which is where they are
          // looking.
          if (data['gated'] == true && canModerate) ...[
            SizedBox(height: tok.space('snug')),
            Text(
              'New photos wait for you before anyone else sees them – press and hold one to show or hide it.',
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ],
          ...footer,
        ],
      ),
    );
  }

  Widget _empty(DesignTokens tok, bool canAdd) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tok.space('normal')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            canAdd
                ? 'Whatever you took, put it here – everyone who came can see it.'
                : '${data['sign_in'] ?? 'Sign in to add photos.'}',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _grid(
    BuildContext context,
    DesignTokens tok,
    List<Map<String, dynamic>> items,
    bool canModerate,
  ) {
    if (look == 'strip') {
      // One row that scrolls sideways – the photos as a ribbon.
      return SizedBox(
        height: 132,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(width: 4),
          itemBuilder: (_, i) => SizedBox(
            width: 132,
            child: _tile(context, tok, items[i], canModerate),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (ctx, constraints) {
        // A contact sheet, not a gallery: square, dense, three across on a
        // device and more when there is room. The full picture is one tap away.
        // The wall: big photos, two across (three on a wide screen).
        final columns = look == 'wall'
            ? (constraints.maxWidth / 280).floor().clamp(2, 3)
            : (constraints.maxWidth / 120).floor().clamp(3, 6);
        return GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: columns,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          children: [for (final item in items) _tile(context, tok, item, canModerate)],
        );
      },
    );
  }

  Widget _tile(
    BuildContext context,
    DesignTokens tok,
    Map<String, dynamic> item,
    bool canModerate,
  ) {
    final url = '${item['url'] ?? ''}';
    final kind = '${item['kind'] ?? 'image'}';
    final pending = item['pending'] == true;
    final hidden = item['hidden'] == true;
    final mine = item['mine'] == true;
    final removable = mine || canModerate;
    final id = '${item['id'] ?? ''}';
    // A host on a gated event gets the gate's choices on the same long-press;
    // everybody else keeps the plain take-down.
    final moderates = canModerate &&
        data['gated'] == true &&
        onApprove != null &&
        onHide != null;

    // WHO IS TOLD WHAT. A host sees the state they can act on; the person who
    // added a waiting photo is told it is waiting, and one a host kept hidden
    // is simply theirs — "Only you", never a refusal.
    final String? badge = !pending
        ? null
        : canModerate
            ? (hidden ? 'Hidden' : 'Waiting for you')
            : (hidden ? 'Only you' : 'Waiting for the host');

    // A FILE IS NOT PUSHED THROUGH Image.network, which draws a broken frame
    // with no explanation. A clip shows its still (Stream makes one) with a
    // play mark, so a contact sheet says what the video is of.
    final poster = '${item['poster'] ?? ''}';
    final Widget face = kind == 'image'
        // A grid tile: the thumbnail, not the original (services/photo_urls.dart).
        ? Image.network(thumbnailUrl(url), fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _placeholder(tok, Icons.broken_image_outlined))
        : kind == 'video'
            ? Stack(
                fit: StackFit.expand,
                children: [
                  if (poster.isNotEmpty)
                    Image.network(poster, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                  const Center(
                    child: Icon(Icons.play_circle_fill_rounded, size: 28, color: Colors.white),
                  ),
                ],
              )
            : _fileFace(tok, '${item['caption'] ?? ''}');
    final pinned = id.isNotEmpty && id == '${data['pin'] ?? ''}';

    // WHO ADDED IT (owner, Sep 19 2026): a small face in the corner that opens
    // their card – beside the tile, not inside its tap, so the photo still
    // opens and the face is its own button for a screen reader.
    final person = adderOf(item);
    // UNDER A MOUSE, A PHOTO ANSWERS (owner, Sep 29 2026): the picture eases
    // in inside its frame and the frame takes the event's accent, so the
    // sheet reads as something to open. A touch screen never hovers.
    return HoverBuilder(
      builder: (hover) {
        final tile = _tileBody(context, tok, item, id, badge, pinned, canModerate, moderates, removable, pending, hidden, face, hover: hover);
        if (person == null) return tile;
        return Stack(
          fit: StackFit.expand,
          children: [
            tile,
            Positioned(
              left: 0,
              top: 0,
              child: AdderAvatar(
                person: person,
                size: 20,
                onTap: onPerson != null && adderHasProfile(person) ? () => onPerson!('${person['key']}') : null,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _tileBody(
    BuildContext context,
    DesignTokens tok,
    Map<String, dynamic> item,
    String id,
    String? badge,
    bool pinned,
    bool canModerate,
    bool moderates,
    bool removable,
    bool pending,
    bool hidden,
    Widget face, {
    bool hover = false,
  }) {
    // UX-AUDIT-4 M6: ONE sentence per tile — "Photo, Saturday 13 September.
    // Cake on the terrace. Waiting for the host" — and the tile's own tap and
    // long-press stay its actions. What is drawn on it is said in the label,
    // so the drawing itself is left out.
    return Semantics(
      container: true,
      button: true,
      label: mediaSemanticLabel(
        item,
        status: [
          ?badge,
          if (pinned && canModerate) 'The cover',
        ].join('. '),
      ),
      child: GestureDetector(
      onTap: () => _open(context, tok, item),
      onLongPress: id.isEmpty
          ? null
          : moderates
              ? () => _moderate(context, tok, id, pending: pending, hidden: hidden)
              : removable
                  ? () => _confirmRemove(context, id)
                  : null,
      child: ExcludeSemantics(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: tok.accent.withValues(alpha: hover ? 1 : 0), width: 2),
        ),
        child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(
              color: tok.surfaceInset,
              child: AnimatedScale(
                scale: hover ? 1.06 : 1,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                child: face,
              ),
            ),
            // THE COVER, marked where a host can see which one it is.
            if (pinned && canModerate)
              const Positioned(
                top: 4,
                right: 4,
                child: Icon(Icons.push_pin, size: 14, color: Colors.white,
                    shadows: [Shadow(color: Colors.black54, blurRadius: 4)]),
              ),
            if (badge != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: Colors.black.withOpacity(0.55),
                  padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                  child: Text(
                    badge,
                    style: const TextStyle(fontSize: 9.5, color: Colors.white),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        ),
      ),
      ),
      ),
      ),
    );
  }

  Widget _placeholder(DesignTokens tok, IconData icon) =>
      Center(child: Icon(icon, size: 22, color: tok.textFaint));

  /// A document in a contact sheet: the icon and what it is called. The name
  /// arrives as the row's caption — the add sends the file's own name — so a
  /// grid of receipts reads as receipts rather than as identical icons.
  Widget _fileFace(DesignTokens tok, String name) => Container(
        color: tok.surfaceInset,
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.description_outlined, size: 22, color: tok.textMuted),
            if (name.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ],
          ],
        ),
      );

  // The whole drop, not the one picture: tap any photo or clip and move
  // through the rest from there.
  //
  // A FILE OPENS ON ITS OWN. It has nothing to page to, and it used to do
  // nothing at all when tapped — harmless while no file ever landed here, and
  // a dead tile now that a series, a drive or a decision collects them
  // (AFTER-PLAN §4). It goes through the same hardened opener every other
  // link in the product uses: http(s) only, in an in-app browser.
  void _open(BuildContext context, DesignTokens tok, Map<String, dynamic> item) {
    final url = '${item['url'] ?? ''}';
    final kind = '${item['kind'] ?? 'image'}';
    if (url.isEmpty) return;
    if (kind != 'image' && kind != 'video') {
      openExternalUrl(url);
      return;
    }

    final media = _items.where((i) {
      final k = '${i['kind'] ?? 'image'}';
      return (k == 'image' || k == 'video') && '${i['url'] ?? ''}'.isNotEmpty;
    }).toList();
    final index = media.indexWhere((i) => '${i['url']}' == url);

    if (onOpen != null) {
      onOpen!(index < 0 ? 0 : index);
      return;
    }
    showMediaSet(context, items: media, initialIndex: index < 0 ? 0 : index);
  }

  // A HOST'S CHOICES ON ONE PHOTOGRAPH, gate on. The gate acts come first
  // because they are the ones owed; taking it down stays last and still asks
  // before it deletes. What each row offers follows the state:
  //   waiting  → Show everyone · Keep it hidden
  //   approved → Hide from everyone
  //   hidden   → Show everyone
  Future<void> _moderate(
    BuildContext context,
    DesignTokens tok,
    String id, {
    required bool pending,
    required bool hidden,
  }) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: tok.surface,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: EventPanelCard(
            tokens: tok,
            children: [
              if (pending)
                EventPanelRow(
                  tokens: tok,
                  icon: Icons.visibility_outlined,
                  title: 'Show everyone',
                  subtitle: 'Everyone at the event can see it.',
                  onTap: () => Navigator.of(ctx).pop('approve'),
                ),
              if (pending && !hidden)
                EventPanelRow(
                  tokens: tok,
                  icon: Icons.visibility_off_outlined,
                  title: 'Keep it hidden',
                  subtitle: 'Only whoever added it can see it – it stops waiting for you.',
                  onTap: () => Navigator.of(ctx).pop('hide'),
                ),
              if (!pending)
                EventPanelRow(
                  tokens: tok,
                  icon: Icons.visibility_off_outlined,
                  title: 'Hide from everyone',
                  subtitle: 'Only whoever added it will see it. Nothing is deleted.',
                  onTap: () => Navigator.of(ctx).pop('hide'),
                ),
              EventPanelRow(
                tokens: tok,
                icon: Icons.delete_outline,
                title: 'Take this photo down',
                titleColor: context.house.danger,
                iconColor: context.house.danger,
                onTap: () => Navigator.of(ctx).pop('remove'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!context.mounted) return;
    switch (choice) {
      case 'approve':
        onApprove?.call(id);
      case 'hide':
        onHide?.call(id);
      case 'remove':
        await _confirmRemove(context, id);
    }
  }

  Future<void> _confirmRemove(BuildContext context, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Take this photo down?'),
        // Honest about the one thing a takedown cannot do (Sep 17 2026): the
        // file is gone from here, but a copy somebody already saved stays theirs.
        content: const Text(
          "It comes off the event and out of everyone's memories of it – but anyone who already saved it keeps their copy on their device.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep it')),
          FilledButton(style: mimiDangerStyle(), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Take it down')),
        ],
      ),
    );
    if (ok == true) onRemove(id);
  }
}
