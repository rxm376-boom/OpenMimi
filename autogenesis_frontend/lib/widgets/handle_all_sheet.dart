// lib/widgets/handle_all_sheet.dart
//
// "LET MIMI HANDLE IT ALL" (owner, Sep 17 2026) — the one-tap end of the
// spectrum, for a host who wants a central place for the event and not a
// settings screen. It turns every automatic job on (`Manager.handle_all/2`)
// and stores nothing of its own, so "Mimi's jobs" stays the one truth and any
// job can be taken back from there.
//
// THE PREVIEW IS THE SHEET, AND IT IS SKIPPABLE BY LAYOUT: the button is at
// the top, so a host who knows what Mimi does taps once and is done; a host who
// wants to see what guests may get from her reads down. Two doors open it: the
// create wait screen (house colours, before the event has a channel) and the
// top of "Mimi's jobs" on the desk (the event's colours).

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../renderer/design_tokens.dart';
import 'event_panel.dart';
import 'mimi_panel_theme.dart';
import 'mimi_ui.dart';
import 'mimi_star.dart';
import 'house_palette.dart';

const String kHandleAllTitle = 'Let Mimi handle it';

/// Show the sheet. [loadPreview] fetches what guests may get; [apply] turns it
/// all on and returns null or the reason it could not. Resolves true when it
/// was turned on. [tokens] set = inside an event (an event panel page); null =
/// the platform sheet in house colours.
Future<bool> showHandleAllSheet(
  BuildContext context, {
  required Future<List<Map<String, dynamic>>> Function() loadPreview,
  required Future<String?> Function() apply,
  DesignTokens? tokens,
}) async {
  final body = HandleAllBody(loadPreview: loadPreview, apply: apply, tokens: tokens);

  final done = tokens != null
      ? await showEventPanel<bool>(
          context: context,
          tokens: tokens,
          barrierLabel: kHandleAllTitle,
          builder: (_) => EventPanelPage(title: kHandleAllTitle, child: body),
        )
      : await showAdaptiveSheet<bool>(
          context: context,
          maxWidth: 480,
          showDragHandle: true,
          backgroundColor: context.house.ground,
          barrierLabel: kHandleAllTitle,
          builder: (_) => MimiPanelTheme(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const MimiPanelTitle(title: kHandleAllTitle, icon: Icons.auto_awesome, fontSize: MimiType.panelTitle),
                  const SizedBox(height: 12),
                  body,
                ],
              ),
            ),
          ),
        );
  return done == true;
}

/// The sheet's contents, public so the device-matrix test can draw it.
class HandleAllBody extends StatefulWidget {
  const HandleAllBody({super.key, required this.loadPreview, required this.apply, this.tokens});

  final Future<List<Map<String, dynamic>>> Function() loadPreview;
  final Future<String?> Function() apply;
  final DesignTokens? tokens;

  @override
  State<HandleAllBody> createState() => _HandleAllBodyState();
}

class _HandleAllBodyState extends State<HandleAllBody> {
  late final Future<List<Map<String, dynamic>>> _preview = widget.loadPreview();
  bool _busy = false;
  String? _error;

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.apply();
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final text = t?.text ?? context.house.text;
    final muted = t?.textMuted ?? context.house.muted;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Handing Mimi everything is one of the two delight moments – the wink.
        const Align(alignment: Alignment.centerLeft, child: MimiStar(pose: MimiPose.wink, size: 64)),
        const SizedBox(height: 10),
        Text(
          "Mimi runs the reminders, the nudges and the page for you, and tells you what she did. "
          "Take any of it back on Mimi's Desk › Autopilot.",
          style: TextStyle(fontSize: MimiType.body, height: 1.4, color: text),
        ),
        const SizedBox(height: 14),
        // THE ONE TAP, first: the preview below is for whoever wants it. At a
        // large text size "Not now" drops under the button rather than
        // squeezing its label to a word a line.
        LayoutBuilder(
          builder: (context, c) {
            final go = FilledButton(
              style: eventPanelPrimaryStyle(t, height: 44, house: context.house),
              onPressed: _busy ? null : _go,
              child: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text(kHandleAllTitle, textAlign: TextAlign.center),
            );
            final later = TextButton(
              style: eventPanelLinkStyle(t, house: context.house),
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: const Text('Not now'),
            );
            final scale = MediaQuery.textScalerOf(context).scale(1);
            if (c.maxWidth < 330 * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [go, const SizedBox(height: 6), Center(child: later)],
              );
            }
            return Row(children: [Expanded(child: go), const SizedBox(width: 8), later]);
          },
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(fontSize: MimiType.rowLine, color: context.house.danger)),
        ],
        const SizedBox(height: 20),
        Text(
          'What guests may get from Mimi',
          style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: text),
        ),
        const SizedBox(height: 4),
        Text(
          "Each one only when it's called for – and you can change the words later.",
          style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: muted),
        ),
        const SizedBox(height: 10),
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _preview,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
              );
            }
            final rows = snap.data ?? const <Map<String, dynamic>>[];
            if (rows.isEmpty) {
              return Text("Couldn't load the messages just now.", style: TextStyle(fontSize: MimiType.rowLine, color: muted));
            }
            return EventPanelCard(
              tokens: t,
              platform: t == null,
              indent: 14,
              children: [
                for (final r in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${r['title'] ?? ''}', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: text)),
                        const SizedBox(height: 3),
                        Text('${r['text'] ?? ''}', style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: muted)),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
