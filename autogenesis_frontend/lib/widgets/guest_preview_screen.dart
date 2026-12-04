// lib/widgets/guest_preview_screen.dart
//
// UX-AUDIT-6 M5 – GUEST VIEW (was "As a guest"; renamed and moved into
// Preview by ONE-PANEL-PLAN §3, owner Sep 26 2026). A host checks what a
// guest actually gets: the
// address that waits, the guest list kept back, the parts only hosts see, the
// questions in the Going step.
//
// It is NOT a second rendering of "what a guest would see" – that would drift
// from the real one the first time a gate changed. The host's own channel signs
// a short-lived pass (`BuildChannelService.guestPreview`), and the ordinary
// guest screen opens the event with it on a throwaway socket. The server gates
// that join through every rule a guest's copy goes through and refuses every
// write, so what is drawn here IS a guest's copy.
//
// Two stand-ins, switched from the banner: somebody who hasn't answered, and
// somebody who said Going (where the address and the list usually open up).

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../ui/guest_event_screen.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open the event as a guest sees it. The host's [svc] signs the pass.
Future<void> showGuestPreview(BuildContext context, BuildChannelService svc) {
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => GuestPreviewScreen(svc: svc),
    ),
  );
}

class GuestPreviewScreen extends StatefulWidget {
  const GuestPreviewScreen({super.key, required this.svc});

  final BuildChannelService svc;

  @override
  State<GuestPreviewScreen> createState() => _GuestPreviewScreenState();
}

class _GuestPreviewScreenState extends State<GuestPreviewScreen> {
  /// 'new' – hasn't answered; 'going' – said Going.
  String _as = 'new';
  Map<String, dynamic>? _pass;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _pass = null;
      _failed = false;
    });
    final pass = await widget.svc.guestPreview(as: _as);
    if (!mounted) return;
    setState(() {
      _pass = pass;
      _failed = pass == null || '${pass['token'] ?? ''}'.isEmpty;
    });
  }

  void _switch(String as) {
    if (as == _as) return;
    _as = as;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Scaffold(
        appBar: AppBar(leading: const CloseButton()),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  "Couldn't open the guest's view.",
                  style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w600, color: context.house.ink),
                ),
                const SizedBox(height: 12),
                FilledButton(onPressed: _load, child: const Text('Try again')),
              ],
            ),
          ),
        ),
      );
    }
    final pass = _pass;
    if (pass == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final differences = pass['differences'] is List
        ? (pass['differences'] as List).map((e) => '$e').toList()
        : const <String>[];
    final token = '${pass['token']}';
    return GuestEventScreen(
      // A new pass is a new guest: the screen joins again from scratch.
      key: ValueKey(token),
      buildId: widget.svc.buildId,
      shareToken: pass['share_token']?.toString(),
      previewToken: token,
      previewBanner: GuestPreviewBanner(
        as: _as,
        differences: differences,
        // ONE-PANEL-PLAN §5: opened from the panel, the view carries the
        // host's unsaved changes – the banner says so.
        unsaved: pass['unsaved'] == true,
        onSwitch: _switch,
        onDone: () => Navigator.of(context).maybePop(),
      ),
    );
  }
}

/// The bar under a preview: whose copy this is, the switch between the two
/// stand-ins, what differs for guests, and Done.
class GuestPreviewBanner extends StatelessWidget {
  const GuestPreviewBanner({
    super.key,
    required this.as,
    required this.differences,
    required this.onSwitch,
    required this.onDone,
    this.unsaved = false,
  });

  /// The view includes changes the host has not saved yet.
  final bool unsaved;

  final String as;
  final List<String> differences;
  final ValueChanged<String> onSwitch;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    const muted = Color(0xB3FFFFFF);
    Widget chip(String value, String label) {
      final on = as == value;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Material(
          color: on ? Colors.white : Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            key: ValueKey('preview-as-$value'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => onSwitch(value),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: MimiType.rowLine,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                  color: on ? context.house.ink : Colors.white,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: context.house.ink,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.visibility_outlined, size: 18, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      unsaved
                          ? 'Guest view, with your unsaved changes – nothing you tap is saved'
                          : 'Guest view – nothing you tap is saved',
                      style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: Colors.white),
                    ),
                  ),
                  TextButton(
                    onPressed: onDone,
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    child: const Text('Done'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                runSpacing: 6,
                children: [
                  chip('new', "Hasn't answered"),
                  chip('going', 'Said Going'),
                ],
              ),
              if (differences.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  differences.join(' · '),
                  style: const TextStyle(fontSize: MimiType.caption, height: 1.35, color: muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
