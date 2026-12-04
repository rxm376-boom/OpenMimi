// lib/ui/home_welcome_sheet.dart
//
// One-time welcome shown on a user's first-ever visit to the home screen.
// Describes the home (the event rail and the bell) and — for fresh accounts
// with no display name — captures one inline, so shared events never show a
// blank/handle name.
//
// Gating is ACCOUNT-LEVEL (profile.seenHomeTour, marked seen on open at the
// call site), not device-local: a veteran isn't re-toured on a new device,
// and a new account on a shared device still gets toured.
//
// On the house pieces (widgets/mimi_ui.dart). The second row opens the bell.

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../widgets/mimi_ui.dart';
import '../services/funnel_client.dart';
import '../widgets/house_palette.dart';

Future<void> showHomeWelcomeSheet(
  BuildContext context, {
  /// Open the bell (the deliveries timeline). The row is plain text when null.
  VoidCallback? onOpenAlerts,

  /// Non-null when the account has no display name yet: shown as an inline
  /// "what should people call you?" field, saved on "Let's go".
  Future<void> Function(String name)? onSaveName,
}) {
  return showAdaptiveSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    maxWidth: 460,
    builder: (sheetContext) => _HomeWelcomeSheet(
      onOpenAlerts: _popThen(sheetContext, onOpenAlerts),
      onSaveName: onSaveName,
    ),
  );
}

VoidCallback? _popThen(BuildContext sheetContext, VoidCallback? action) {
  if (action == null) return null;
  return () {
    Navigator.pop(sheetContext);
    action();
  };
}

class _HomeWelcomeSheet extends StatefulWidget {
  final VoidCallback? onOpenAlerts;
  final Future<void> Function(String name)? onSaveName;

  const _HomeWelcomeSheet({
    this.onOpenAlerts,
    this.onSaveName,
  });

  @override
  State<_HomeWelcomeSheet> createState() => _HomeWelcomeSheetState();
}

class _HomeWelcomeSheetState extends State<_HomeWelcomeSheet> {
  final _name = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    // The welcome sheet IS onboarding here — started when it shows,
    // completed when "Let's go" runs _finish. A dismissed sheet leaves a
    // started event with no completion: exactly the drop-off signal.
    FunnelClient.instance.track('onboarding_started');
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    final name = _name.text.trim();
    if (widget.onSaveName != null && name.isNotEmpty) {
      setState(() => _saving = true);
      try {
        await widget.onSaveName!(name);
      } catch (_) {
        // Never hold the user hostage over a name save — they can set it in
        // Settings; the sheet still closes.
      }
    }
    FunnelClient.instance.track('onboarding_completed');
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: context.house.hairline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(child: MimiHeading('Welcome to Mimi')),
                  MimiCircleButton(
                    icon: Icons.close,
                    tooltip: 'Dismiss',
                    onCard: true,
                    onPressed: _saving ? null : _finish,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Describe an event for anything you are planning – then share '
                'the link and run it together, live. A quick look around:',
                style: TextStyle(fontSize: MimiType.body, height: 1.4, color: context.house.muted),
              ),
              const SizedBox(height: 14),
              MimiCard.rows(
                rows: [
                  // On a device the button is a "+" with no words (WALK-LOG
                  // Journey 40), so the line names what the person sees.
                  MimiRow(
                    icon: Icons.event_outlined,
                    title: 'Your events',
                    subtitle: 'Everything you are planning or going to, on one '
                        'date-ordered rail. Tap ${MediaQuery.sizeOf(context).width < 1000 ? 'the +' : '"Create event"'} and describe it – '
                        'that is the whole trick.',
                  ),
                  MimiRow(
                    icon: Icons.notifications_outlined,
                    title: 'Alerts',
                    subtitle: 'What reached you, from every event, in one place. '
                        'Reminders and messages for an event live inside that '
                        'event.',
                    onTap: widget.onOpenAlerts,
                  ),
                ],
              ),
              if (widget.onSaveName != null) ...[
                const SizedBox(height: 20),
                const MimiHeading('One more thing'),
                const SizedBox(height: 10),
                TextField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  // The server's limit; past it the save failed silently.
                  maxLength: 40,
                  decoration: const InputDecoration(
                    counterText: '',
                    labelText: 'What should people call you?',
                    hintText: 'Shown to people you share events with',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _finish(),
                ),
              ],
              const SizedBox(height: 18),
              MimiPrimaryButton(
                large: true,
                label: _saving ? 'Saving…' : "Let's go",
                onPressed: _saving ? null : _finish,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
