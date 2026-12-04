// SAVED LOOKS — a host's own looks, the app half (Sep 17 2026).
//
// A host styles an event, saves that look under a name, and quick-selects it
// on every other event they run: branding without starting from a preset each
// time. One saved look can be "Use on new events", and the server puts that
// one on every new event they create.
//
// THREE DOORS, one list. The list lives on the ACCOUNT channel
// (`UserChannelService.looks`), because a look belongs to the host and not to
// the event it was saved from:
//
//   * THE SETUP DOCK ("Make it yours › A look") and THE EDIT-MODE LOOK SHEET
//     both draw "Your looks" FIRST in their strip, before the presets, and
//     carry "Save this look". A tap puts the look on through `apply_look`
//     (door make_it_yours / edit_mode). Long-press, or the tile's "…" for a
//     mouse, a keyboard or a screen reader, opens its menu: Rename, Use on
//     new events, Delete.
//   * PROFILE SETTINGS lists them as rows (swatches, font, the new-events
//     switch, rename, delete) and is the one place they are managed away from
//     an event.
//   * ASK MIMI can offer one as a host card (host_desk_sheet.dart), applied
//     through the same `apply_look` with door ask_mimi.
//
// OWNER ONLY. Co-hosts never see Save or the strip's saved group: a look is
// the event's look for everyone, and the owner is the one who sets it.
//
// NO EMPTY STATE IN A STRIP. A host with no saved looks sees the strip exactly
// as it was; the Save button is the door. Profile settings is where an empty
// list gets its one line.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'vibe_tile.dart';
import 'house_palette.dart';
import '../services/host_scope.dart';

/// The snackbar after a save.
const kLookSavedMessage = "Saved – it's in Your looks on every event you run";

/// The mark on the look new events start in.
const kLookDefaultMark = 'New events';

// ── reading a look ────────────────────────────────────────────────────────────

int? lookIdOf(Map<String, dynamic> look) {
  final raw = look['id'];
  return raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
}

String lookNameOf(Map<String, dynamic> look) {
  final name = '${look['name'] ?? ''}'.trim();
  return name.isEmpty ? 'My look' : name;
}

Map<String, dynamic> lookThemeOf(Map<String, dynamic> look) =>
    look['theme'] is Map
    ? Map<String, dynamic>.from(look['theme'] as Map)
    : <String, dynamic>{};

bool lookIsDefault(Map<String, dynamic> look) => look['default'] == true;

/// Whether the event is wearing [look] now: every token the look declares
/// matches [current]. A tweaked token means it is not, which is the truth.
bool lookMatches(Map<String, dynamic> look, Map<String, dynamic> current) {
  final theme = lookThemeOf(look);
  if (theme.isEmpty) return false;
  return theme.entries.every(
    (e) =>
        '${e.value}'.toUpperCase() == '${current[e.key] ?? ''}'.toUpperCase(),
  );
}

// ── the prompts ───────────────────────────────────────────────────────────────

/// A name for a look: a plain dialog (a prompt, not a place). [tokens] are the
/// event's colours inside an event, null for the house colours.
Future<String?> promptLookName(
  BuildContext context, {
  required String title,
  required String initial,
  required String ok,
  DesignTokens? tokens,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) =>
        _LookNameDialog(title: title, initial: initial, ok: ok, tokens: tokens),
  );
}

/// The prompt owns its controller: disposing it when `showDialog` returns
/// would pull it out from under the dialog's closing animation.
class _LookNameDialog extends StatefulWidget {
  const _LookNameDialog({
    required this.title,
    required this.initial,
    required this.ok,
    this.tokens,
  });

  final String title;
  final String initial;
  final String ok;
  final DesignTokens? tokens;

  @override
  State<_LookNameDialog> createState() => _LookNameDialogState();
}

class _LookNameDialogState extends State<_LookNameDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.initial.length,
        );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctrl.text.trim();
    if (v.isNotEmpty) Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: 40,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(labelText: 'Name', counterText: ''),
      ),
      actions: [
        TextButton(
          style: eventPanelLinkStyle(widget.tokens, house: context.house),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: eventPanelPrimaryStyle(widget.tokens, house: context.house),
          onPressed: _submit,
          child: Text(widget.ok),
        ),
      ],
    );
  }
}

Future<bool> _confirmDelete(
  BuildContext context,
  String name,
  DesignTokens? tokens,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Delete “$name”?'),
      content: const Text(
        'It comes off Your looks. Events already wearing it keep their look.',
        style: TextStyle(fontSize: MimiType.body, height: 1.4),
      ),
      actions: [
        TextButton(
          style: eventPanelLinkStyle(tokens, house: context.house),
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: eventPanelDangerStyle(),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return ok == true;
}

void _say(ScaffoldMessengerState? messenger, String text) =>
    messenger?.showSnackBarCapped(SnackBar(content: Text(text)));

// ── the actions ───────────────────────────────────────────────────────────────

/// "Save this look": the theme the event wears NOW, under a name the host
/// picks. [door] is where it was tapped (make_it_yours, edit_mode).
Future<void> saveLookFlow(
  BuildContext context, {
  required HostScope looks,
  required Map<String, dynamic> theme,
  required String door,
  int? buildId,
  DesignTokens? tokens,
}) async {
  FunnelClient.instance.track(
    'look_save_opened',
    buildId: buildId,
    props: {'door': door},
  );
  final messenger = ScaffoldMessenger.maybeOf(context);
  final name = await promptLookName(
    context,
    title: 'Save this look',
    initial: 'My look',
    ok: 'Save',
    tokens: tokens,
  );
  if (name == null) return;
  final err = await looks.saveLook(theme, name: name, door: door);
  _say(messenger, err ?? kLookSavedMessage);
}

Future<void> renameLookFlow(
  BuildContext context, {
  required HostScope looks,
  required Map<String, dynamic> look,
  DesignTokens? tokens,
}) async {
  final id = lookIdOf(look);
  if (id == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final name = await promptLookName(
    context,
    title: 'Rename this look',
    initial: lookNameOf(look),
    ok: 'Rename',
    tokens: tokens,
  );
  if (name == null || name == lookNameOf(look)) return;
  final err = await looks.renameLook(id, name);
  if (err != null) _say(messenger, err);
}

Future<void> toggleDefaultLookFlow(
  BuildContext context, {
  required HostScope looks,
  required Map<String, dynamic> look,
}) async {
  final id = lookIdOf(look);
  if (id == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final on = !lookIsDefault(look);
  final err = await looks.setDefaultLook(on ? id : null);
  _say(
    messenger,
    err ??
        (on
            ? 'New events start in “${lookNameOf(look)}” now'
            : 'New events get their own look again'),
  );
}

Future<void> deleteLookFlow(
  BuildContext context, {
  required HostScope looks,
  required Map<String, dynamic> look,
  DesignTokens? tokens,
}) async {
  final id = lookIdOf(look);
  if (id == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (!await _confirmDelete(context, lookNameOf(look), tokens)) return;
  final err = await looks.deleteLook(id);
  if (err != null) _say(messenger, err);
}

/// A saved tile's small menu, anchored to the tile [context] belongs to.
Future<void> showLookMenu(
  BuildContext context, {
  required HostScope looks,
  required Map<String, dynamic> look,
  required String door,
  int? buildId,
  DesignTokens? tokens,
}) async {
  FunnelClient.instance.track(
    'look_menu_opened',
    buildId: buildId,
    props: {'door': door},
  );
  final box = context.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  RelativeRect position = RelativeRect.fill;
  if (box != null && overlay != null && box.hasSize) {
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final rect = topLeft & box.size;
    position = RelativeRect.fromRect(rect, Offset.zero & overlay.size);
  }
  final isDefault = lookIsDefault(look);

  PopupMenuItem<String> item(
    String value,
    IconData icon,
    String text, {
    Color? color,
  }) => PopupMenuItem<String>(
    value: value,
    child: Row(
      children: [
        Icon(icon, size: 18, color: color ?? context.house.body),
        const SizedBox(width: 12),
        Flexible(
          child: Text(text, style: TextStyle(color: color ?? context.house.text)),
        ),
      ],
    ),
  );

  final choice = await showMenu<String>(
    context: context,
    position: position,
    color: context.house.card,
    items: [
      item('rename', Icons.edit_outlined, 'Rename'),
      item(
        'default',
        isDefault ? Icons.star : Icons.star_outline,
        isDefault ? 'Stop using on new events' : 'Use on new events',
      ),
      item('delete', Icons.delete_outline, 'Delete', color: context.house.danger),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case 'rename':
      await renameLookFlow(context, looks: looks, look: look, tokens: tokens);
    case 'default':
      await toggleDefaultLookFlow(context, looks: looks, look: look);
    case 'delete':
      await deleteLookFlow(context, looks: looks, look: look, tokens: tokens);
  }
}

// ── the strip ─────────────────────────────────────────────────────────────────

/// The saved looks as preset-shaped tiles, for [LookStrip.saved]. Each tile
/// draws the event's own page in that look, like a preset does.
List<Widget> savedLookTiles({
  required HostScope looks,
  required Map<String, dynamic> ast,
  required Map<String, dynamic> state,
  required bool Function(Map<String, dynamic> look) selected,
  required void Function(Map<String, dynamic> look) onApply,
  required String door,
  int? buildId,
  DesignTokens? tokens,
}) {
  return [
    for (final look in looks.looks)
      if (lookIdOf(look) != null && lookThemeOf(look).isNotEmpty)
        Builder(
          key: ValueKey('saved-look-${lookIdOf(look)}'),
          builder: (tileCtx) {
            // A saved tile carries two lines under it (its name and the
            // new-events mark), so it widens with the text rather than
            // ellipsizing its own name away at a large size.
            final scale = MediaQuery.textScalerOf(tileCtx).scale(10) / 10;
            void menu() => showLookMenu(
              tileCtx,
              looks: looks,
              look: look,
              door: door,
              buildId: buildId,
              tokens: tokens,
            );
            return VibeTile(
              id: 'look-${lookIdOf(look)}',
              label: lookNameOf(look),
              mark: lookIsDefault(look) ? kLookDefaultMark : null,
              theme: lookThemeOf(look),
              ast: ast,
              state: state,
              width: 104 * scale.clamp(1.0, 1.9),
              selected: selected(look),
              onTap: () => onApply(look),
              onLongPress: menu,
              onMore: menu,
              moreTooltip: 'Options for ${lookNameOf(look)}',
            );
          },
        ),
  ];
}

/// ONE horizontal strip of looks: the host's own first, then the presets.
///
/// With no saved looks it is the presets strip it always was, unlabelled.
/// With some, each group names itself over its tiles ("Your looks", "More
/// looks") inside the same scroll, so the two never read as one list.
class LookStrip extends StatelessWidget {
  const LookStrip({
    super.key,
    required this.saved,
    required this.presets,
    this.tileHeight = 156,
    this.gap = 10,
    this.labelColor = kMimiMuted,
  });

  final List<Widget> saved;
  final List<Widget> presets;
  final double tileHeight;
  final double gap;
  final Color labelColor;

  @override
  Widget build(BuildContext context) {
    if (saved.isEmpty) {
      return SizedBox(
        height: tileHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: presets.length,
          separatorBuilder: (_, _) => SizedBox(width: gap),
          itemBuilder: (_, i) => presets[i],
        ),
      );
    }

    final style = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        fontSize: MimiType.caption,
        fontWeight: FontWeight.w800,
        color: labelColor,
        height: 1.25,
      ),
    );
    final painter = TextPainter(
      text: TextSpan(text: 'Your looks', style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final labelHeight = painter.height + 6;
    painter.dispose();

    Widget group(String label, List<Widget> tiles, {required bool last}) =>
        Padding(
          padding: EdgeInsets.only(right: last ? 0 : gap * 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: labelHeight,
                child: Text(label, maxLines: 1, style: style),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < tiles.length; i++)
                    Padding(
                      padding: EdgeInsets.only(
                        right: i == tiles.length - 1 ? 0 : gap,
                      ),
                      child: tiles[i],
                    ),
                ],
              ),
            ],
          ),
        );

    return SizedBox(
      height: tileHeight + labelHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          Semantics(
            container: true,
            label: 'Your looks',
            explicitChildNodes: true,
            child: group('Your looks', saved, last: presets.isEmpty),
          ),
          if (presets.isNotEmpty) group('More looks', presets, last: true),
        ],
      ),
    );
  }
}

/// "Save this look" — the door into a saved look, beside the strip.
class SaveLookButton extends StatelessWidget {
  const SaveLookButton({super.key, required this.onPressed, this.tokens});

  final VoidCallback? onPressed;

  /// The event's colours; null for the house pill.
  final DesignTokens? tokens;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: eventPanelPillStyle(tokens, compact: true, house: context.house),
      onPressed: onPressed,
      icon: const Icon(Icons.bookmark_add_outlined, size: 16),
      label: const Text('Save this look'),
    );
  }
}

// ── Profile settings ──────────────────────────────────────────────────────────

String _spaced(String family) =>
    family.replaceAllMapped(RegExp(r'(?<=[a-z])(?=[A-Z])'), (_) => ' ');

/// "Your looks" in Profile settings: every saved look as a row — its two
/// colours, its font, whether new events start in it, rename and delete. The
/// house colours: this is the account, not an event.
class SavedLooksCard extends StatefulWidget {
  const SavedLooksCard({super.key, required this.looks, this.showHeading = true});

  final HostScope looks;

  /// False on its own page in Profile settings, whose title names it.
  final bool showHeading;

  @override
  State<SavedLooksCard> createState() => _SavedLooksCardState();
}

class _SavedLooksCardState extends State<SavedLooksCard> {
  int? _busy;

  @override
  void initState() {
    super.initState();
    widget.looks.listLooks();
  }

  Future<void> _run(int? id, Future<void> Function() call) async {
    setState(() => _busy = id);
    try {
      await call();
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _swatches(Map<String, dynamic> look) {
    final t = DesignTokens.fromThemeBlock(lookThemeOf(look), Brightness.light);
    Widget dot(Color c) => Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: 36,
        height: 36,
        child: Stack(
          children: [
            Positioned(left: 0, top: 2, child: dot(t.accent)),
            Positioned(
              right: 0,
              bottom: 2,
              child: dot(t.accent2 ?? t.accentStrong),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(Map<String, dynamic> look) {
    final id = lookIdOf(look);
    final name = lookNameOf(look);
    final isDefault = lookIsDefault(look);
    final font = _spaced(
      DesignTokens.fromThemeBlock(
        lookThemeOf(look),
        Brightness.light,
      ).displayFamily,
    );
    final busy = _busy != null;

    return Padding(
      key: ValueKey('profile-look-$id'),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _swatches(look),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        fontSize: MimiType.rowTitle,
                        fontWeight: FontWeight.w700,
                        color: context.house.text,
                      ),
                    ),
                    Text(
                      font,
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ],
                ),
              ),
              // Icons, not words, beside the name: they hold their size at
              // any text size, so the name keeps the width.
              IconButton(
                tooltip: 'Rename $name',
                onPressed: busy
                    ? null
                    : () => _run(
                        id,
                        () => renameLookFlow(
                          context,
                          looks: widget.looks,
                          look: look,
                        ),
                      ),
                icon: Icon(
                  Icons.edit_outlined,
                  size: 20,
                  color: context.house.body,
                ),
              ),
              IconButton(
                tooltip: 'Delete $name',
                onPressed: busy
                    ? null
                    : () => _run(
                        id,
                        () => deleteLookFlow(
                          context,
                          looks: widget.looks,
                          look: look,
                        ),
                      ),
                icon: Icon(
                  Icons.delete_outline,
                  size: 20,
                  color: context.house.danger,
                ),
              ),
            ],
          ),
          // The new-events switch goes UNDER the words, indented to them, so
          // its label wraps in its own width at a large text size.
          Padding(
            padding: const EdgeInsets.only(left: 42, top: 2),
            child: MergeSemantics(
              child: Row(
                children: [
                  MimiToggle(
                    value: isDefault,
                    onChanged: busy
                        ? null
                        : (_) => _run(
                            id,
                            () => toggleDefaultLookFlow(
                              context,
                              looks: widget.looks,
                              look: look,
                            ),
                          ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Use on new events',
                      style: TextStyle(fontSize: MimiType.body, color: context.house.text),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.looks,
      builder: (context, _) {
        final looks = [
          for (final l in widget.looks.looks)
            if (lookIdOf(l) != null) l,
        ];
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
                      const MimiHeading('Your looks'),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      looks.isEmpty
                          ? 'Style an event, then Save this look.'
                          : 'Tap one in the look strip on any event you run.',
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ],
                ),
              ),
              for (final look in looks) ...[
                Divider(height: 1, thickness: 1, color: context.house.hairline),
                _row(look),
              ],
            ],
          ),
        );
      },
    );
  }
}
