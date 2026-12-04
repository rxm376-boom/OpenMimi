// lib/ui/push_primer_sheet.dart
//
// THE NOTIFICATION ASK (FRONT-DOOR, Sep 18 2026). Once per device, right
// after sign-in (after the welcome sheet when there is one): our own screen
// first, and the system prompt only after "Turn on notifications". The iOS
// prompt shows once and a "Don't Allow" can only be undone in Settings, so it
// is never spent on somebody who has not already said yes here. The owner's
// call: ask after sign-in, no strategic placement.
//
// "Not now" is remembered on this device and the screen does not come back.
// A device that already allowed just registers; one that refused is left
// alone.

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../adaptive_modal.dart';
import '../services/funnel_client.dart';
import '../services/push_service.dart';
import '../services/user_channel_service.dart';
import '../widgets/mimi_ui.dart';
import 'landing_pieces.dart' show LandingMotif;
import '../widgets/house_palette.dart';

const _kAskedKey = 'push_primer_shown';

/// Ask for notifications if this device has never been asked; otherwise make
/// sure an allowed device is registered. Never throws.
Future<void> maybeAskForPush(BuildContext context, UserChannelService svc) async {
  final push = PushService.instance;
  final state = await push.status();
  if (state == PushAsk.allowed) {
    await push.registerIfAllowed(svc);
    return;
  }
  if (state != PushAsk.ask) return;

  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_kAskedKey) ?? false) return;
  if (!context.mounted) return;
  // Marked on open – the same policy as the welcome sheet – so killing the
  // app mid-sheet does not bring it back.
  await prefs.setBool(_kAskedKey, true);
  if (!context.mounted) return;

  FunnelClient.instance.track('push_prompt_shown');
  final allow = await showAdaptiveSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    maxWidth: 440,
    builder: (_) => const PushPrimerSheet(),
  );
  if (allow == true) {
    final result = await push.requestAndRegister(svc);
    FunnelClient.instance.track('push_prompt_answered', props: {'choice': 'allow', 'result': result.name});
  } else {
    FunnelClient.instance.track('push_prompt_answered', props: {'choice': allow == false ? 'not_now' : 'dismissed'});
  }
}

/// Pops `true` for "Turn on notifications", `false` for "Not now".
class PushPrimerSheet extends StatelessWidget {
  const PushPrimerSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.paddingOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(color: context.house.hairline, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 22),
              const Center(child: MimiIconDot(Icons.notifications_outlined, size: 56)),
              const SizedBox(height: 16),
              const Center(child: MimiHeading('Turn on notifications')),
              const SizedBox(height: 8),
              Text(
                "Hear when people answer, when plans change, and when the photos come in – "
                "only from the events you're part of.",
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: MimiType.rowTitle, height: 1.45, color: context.house.muted),
              ),
              const SizedBox(height: 20),
              const _Example(kind: 'sun', palette: 'tomato', event: 'Friendsgiving', line: 'Priya is going (+1)'),
              const SizedBox(height: 10),
              const _Example(kind: 'wave', palette: 'forest', event: 'Picnic', line: 'Now starting at 10am'),
              const SizedBox(height: 10),
              const _Example(kind: 'blob', palette: 'pink', event: 'Maya turns 30', line: '24 new photos from last night'),
              const SizedBox(height: 24),
              MimiPrimaryButton(
                large: true,
                label: 'Turn on notifications',
                onPressed: () => Navigator.pop(context, true),
              ),
              const SizedBox(height: 6),
              Center(child: MimiLink(label: 'Not now', onPressed: () => Navigator.pop(context, false))),
            ],
          ),
        ),
      ),
    );
  }
}

/// A notification as it would land, drawn with the landing's motif stickers.
class _Example extends StatelessWidget {
  const _Example({required this.kind, required this.palette, required this.event, required this.line});

  final String kind;
  final String palette;
  final String event;
  final String line;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
      decoration: BoxDecoration(
        color: context.house.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.house.hairline),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(width: 40, height: 40, child: LandingMotif(kind: kind, palette: palette)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(event, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: context.house.text)),
                const SizedBox(height: 2),
                Text(line, style: TextStyle(fontSize: MimiType.body, height: 1.3, color: context.house.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
