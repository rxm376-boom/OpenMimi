// lib/widgets/addition_landed_notice.dart
//
// "ADDED TO YOUR EVENT" — the short-lived notice an accepted addition gets when
// it lands (Sep 17 2026). The host said yes on the desk, the desk showed the
// work while it ran, and this is the moment it is live: what it was, Undo, and
// a tap on the words to be shown where it went. It fades by itself; Keep only
// dismisses it sooner.
//
// IN THE ROOT OVERLAY, not a SnackBar: the host is often still on the desk when
// the block lands, and on a device the desk is a sheet — a SnackBar would sit
// under its barrier, visible and untappable, which is the one thing an Undo
// must not be.
//
// Owner-only by construction: the server sends the landing to the owner's
// sockets alone.
//
// AI-DOOR-PLAN (Sep 22 2026): once guests have the event, an accepted idea
// lands in the host's DRAFT instead of on the page. The same card then says
// "Waiting in your edits" and offers Look (edit mode, where Save and Discard
// are) instead of Undo – there is nothing live to take back.

import 'dart:async';

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// How long the notice stays before it fades by itself.
const Duration kAdditionNoticeHold = Duration(seconds: 6);

/// The one notice on screen. A second landing replaces the first.
class AdditionLandedNotice {
  AdditionLandedNotice._(this._entry);

  final OverlayEntry _entry;

  bool get showing => _entry.mounted;

  void dismiss() {
    if (_entry.mounted) _entry.remove();
  }

  /// Show it. [onUndo] returns null when the block came back out, else the
  /// sentence to show for why it could not. [onShow] scrolls to the block; null
  /// when there is no single block to point at (a full-builder landing).
  static AdditionLandedNotice? show(
    BuildContext context, {
    required String label,
    required Future<String?> Function() onUndo,
    VoidCallback? onShow,
    DesignTokens? tokens,
    String heading = 'Added to your event',
    VoidCallback? onLook,
    bool waiting = false,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return null;
    late final AdditionLandedNotice notice;
    final entry = OverlayEntry(
      builder: (_) => _NoticeLayer(
        label: label,
        tokens: tokens,
        onUndo: onUndo,
        onShow: onShow,
        heading: heading,
        onLook: onLook,
        waiting: waiting,
        onGone: () => notice.dismiss(),
      ),
    );
    notice = AdditionLandedNotice._(entry);
    overlay.insert(entry);
    return notice;
  }
}

class _NoticeLayer extends StatelessWidget {
  const _NoticeLayer({
    required this.label,
    required this.tokens,
    required this.onUndo,
    required this.onShow,
    required this.onGone,
    required this.heading,
    required this.onLook,
    required this.waiting,
  });

  final String label;
  final DesignTokens? tokens;
  final Future<String?> Function() onUndo;
  final VoidCallback? onShow;
  final VoidCallback onGone;
  final String heading;
  final VoidCallback? onLook;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    // Only the card takes touches; the page and the desk under it stay live.
    return Positioned(
      left: 16,
      right: 16,
      bottom: 16,
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: AdditionLandedCard(
              label: label,
              tokens: tokens,
              onUndo: onUndo,
              onShow: onShow,
              onGone: onGone,
              heading: heading,
              onLook: onLook,
              waiting: waiting,
            ),
          ),
        ),
      ),
    );
  }
}

/// The card itself, public so the device-matrix test can draw it.
class AdditionLandedCard extends StatefulWidget {
  const AdditionLandedCard({
    super.key,
    required this.label,
    required this.onUndo,
    required this.onGone,
    this.onShow,
    this.tokens,
    this.hold = kAdditionNoticeHold,
    this.heading = 'Added to your event',
    this.onLook,
    this.waiting = false,
  });

  final String label;
  final DesignTokens? tokens;
  final Future<String?> Function() onUndo;
  final VoidCallback? onShow;
  final VoidCallback onGone;
  final Duration hold;

  /// The card's first line. "Waiting in your edits" for an idea that landed in
  /// the draft (AI-DOOR-PLAN).
  final String heading;

  /// "Look": open the edits. Only for a [waiting] card, and null when the host
  /// is already in edit mode (they are looking at it).
  final VoidCallback? onLook;

  /// The idea is in the draft, not on the page: Look / Later, never Undo.
  final bool waiting;

  @override
  State<AdditionLandedCard> createState() => _AdditionLandedCardState();
}

class _AdditionLandedCardState extends State<AdditionLandedCard> {
  Timer? _timer;
  bool _visible = false;
  bool _busy = false;

  /// After an Undo: "Took it out", or the reason it could not. The card then
  /// says only that, and fades.
  String? _outcome;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _visible = true);
    });
    _arm(widget.hold);
  }

  void _arm(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, _fade);
  }

  void _fade() {
    if (!mounted) return;
    setState(() => _visible = false);
  }

  Future<void> _undo() async {
    _timer?.cancel();
    setState(() => _busy = true);
    final err = await widget.onUndo();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _outcome = err ?? 'Took it out.';
    });
    _arm(Duration(seconds: err == null ? 2 : 5));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final body = t?.textStrong ?? context.house.text;
    final muted = t?.textMuted ?? context.house.muted;

    final words = _outcome != null
        ? Text(_outcome!, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: body))
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.heading, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w800, color: body)),
              const SizedBox(height: 2),
              Text(
                widget.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: MimiType.rowLine, color: muted, height: 1.3),
              ),
            ],
          );

    // THE WORDS ARE THE "SHOW ME" DOOR: a third button would not fit beside
    // Undo and Keep at large text on a device.
    final wordsDoor = Semantics(
      button: widget.onShow != null && _outcome == null,
      hint: widget.onShow != null && _outcome == null ? 'Show where it went' : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onShow == null || _outcome != null
            ? null
            : () {
                widget.onShow!();
                _arm(widget.hold);
              },
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: words),
      ),
    );

    final buttons = widget.waiting
        ? <Widget>[
            if (widget.onLook != null)
              FilledButton(
                style: eventPanelPillStyle(t, compact: true, height: 34, house: context.house),
                onPressed: () {
                  widget.onLook!();
                  _fade();
                },
                child: const Text('Look'),
              ),
            TextButton(
              style: eventPanelLinkStyle(t, compact: true, house: context.house),
              onPressed: _fade,
              child: Text(widget.onLook != null ? 'Later' : 'OK'),
            ),
          ]
        : <Widget>[
            FilledButton(
              style: eventPanelPillStyle(t, compact: true, height: 34, house: context.house),
              onPressed: _busy ? null : _undo,
              child: _busy
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Undo'),
            ),
            TextButton(
              style: eventPanelLinkStyle(t, compact: true, house: context.house),
              onPressed: _busy ? null : _fade,
              child: const Text('Keep'),
            ),
          ];

    final icon = Icon(
      widget.waiting ? Icons.edit_note_outlined : (_outcome == null ? Icons.check_circle_outline : Icons.info_outline),
      size: 22,
      color: eventPanelInk(t, house: context.house),
    );

    return AnimatedOpacity(
      opacity: _visible ? 1 : 0,
      duration: const Duration(milliseconds: 260),
      onEnd: () {
        if (!_visible) widget.onGone();
      },
      child: Container(
        decoration: BoxDecoration(
          color: eventPanelCardColor(t, house: context.house),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: eventPanelHairline(t, house: context.house)),
          boxShadow: const [BoxShadow(color: Color(0x1F000000), blurRadius: 18, offset: Offset(0, 6))],
        ),
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Material(
          type: MaterialType.transparency,
          // The same drop-under rule as a desk row: at a large text size the
          // buttons go UNDER the words instead of squeezing them to a letter
          // a line.
          child: LayoutBuilder(
            builder: (context, c) {
              final scale = MediaQuery.textScalerOf(context).scale(1);
              final stack = _outcome == null && c.maxWidth < 330 * scale;
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [icon, const SizedBox(width: 12), Expanded(child: wordsDoor)]),
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: buttons),
                  ],
                );
              }
              return Row(
                children: [
                  icon,
                  const SizedBox(width: 12),
                  Expanded(child: wordsDoor),
                  if (_outcome == null) ...[const SizedBox(width: 8), ...buttons],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
