// lib/ui/first_build_hint_sheet.dart
//
// Bottom sheet that surfaces immediately after a user's first build
// completes. Four cards:
//
//   1. "Want more? Just ask." — text input that triggers evolve on submit.
//   2. "Get custom alerts!"   — button that opens the app's notifications dialog.
//   3. "Invite someone"       — button that opens the share/invite flow.
//   (The "Ask the assistant" card was removed from the UI; the
//    onAskAssistant hook stays on the API for callers that still
//    want to open the panel.)
//
// The user dismisses by swiping down, tapping the X, or tapping outside.
// In all cases we call markFirstBuildHintSeen so it never appears again.
//
// Call site:
//
//   await showFirstBuildHintSheet(
//     context: context,
//     buildChannelSvc: buildChannel,
//     userChannelSvc: userChannel,
//     onOpenNotifications: () => _showAppNotificationsDialog(context),
//     onInvite: () => _openInvite(context),
//     onAskAssistant: () => _openAssistant(context),
//   );

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../services/build_channel_service.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import '../widgets/mimi_star.dart';
import '../widgets/mimi_ui.dart';

Future<void> showFirstBuildHintSheet({
  required BuildContext context,
  required BuildChannelService buildChannelSvc,
  required UserChannelService userChannelSvc,
  required VoidCallback onOpenNotifications,
  required VoidCallback onInvite,
  required VoidCallback onAskAssistant,
}) {
  return showAdaptiveSheet(
    context: context,
    backgroundColor: Colors.transparent,
    maxWidth: 460,
    builder: (sheetContext) => _FirstBuildHintSheet(
      buildChannelSvc: buildChannelSvc,
      userChannelSvc: userChannelSvc,
      onOpenNotifications: () {
        Navigator.pop(sheetContext);
        onOpenNotifications();
      },
      onInvite: () {
        Navigator.pop(sheetContext);
        onInvite();
      },
      onAskAssistant: () {
        Navigator.pop(sheetContext);
        onAskAssistant();
      },
    ),
  );
}

class _FirstBuildHintSheet extends StatefulWidget {
  final BuildChannelService buildChannelSvc;
  final UserChannelService userChannelSvc;
  final VoidCallback onOpenNotifications;
  final VoidCallback onInvite;
  final VoidCallback onAskAssistant;

  const _FirstBuildHintSheet({
    required this.buildChannelSvc,
    required this.userChannelSvc,
    required this.onOpenNotifications,
    required this.onInvite,
    required this.onAskAssistant,
  });

  @override
  State<_FirstBuildHintSheet> createState() => _FirstBuildHintSheetState();
}

class _FirstBuildHintSheetState extends State<_FirstBuildHintSheet> {
  final _evolveCtrl = TextEditingController();
  bool _evolving = false;

  @override
  void initState() {
    super.initState();
    // Mark seen immediately on open. We do NOT wait for the user to
    // explicitly dismiss because (a) any interaction with this sheet means
    // they saw it, and (b) we never want to risk showing it twice if the
    // user closes the app while the sheet is open.
    widget.userChannelSvc.markFirstBuildHintSeen();
  }

  @override
  void dispose() {
    _evolveCtrl.dispose();
    super.dispose();
  }

  Future<void> _evolve() async {
    final prompt = _evolveCtrl.text.trim();
    if (prompt.isEmpty) return;

    setState(() => _evolving = true);

    try {
      await widget.buildChannelSvc.evolve(prompt);
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text('Got it. Updating your event…')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _evolving = false);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: Text(e.toString().replaceAll('Exception: ', '')),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    // Compute bottom inset for keyboard. isScrollControlled + viewInsets
    // lets the sheet float above the keyboard when the text field is focused.
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        // Cap height so the now-four cards scroll instead of overflowing on
        // short screens.
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Drag handle
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Header
            Row(
              children: [
                Icon(Icons.celebration_outlined,
                    color: theme.colorScheme.primary, size: 24),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your event is live. Evolve to edit or set up custom notifications.',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Dismiss',
                ),
              ],
            ),
            const SizedBox(height: 16),

            // CARD 1: Evolve
            _HintCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      // "Just ask" is asking Mimi: her star.
                      const MimiStar(size: 22),
                      const SizedBox(width: 8),
                      // RENDER-PLAN part 4: the heading wraps (129px over at
                      // iOS's 3.1x text).
                      Expanded(
                        child: Text(
                          'Want more? Just ask.',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Add features, change the look, fix anything that\'s off. '
                    'Just describe what you want.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _evolveCtrl,
                    enabled: !_evolving,
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      hintText: 'e.g. add a dark mode toggle',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: IconButton(
                        icon: _evolving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : const Icon(Icons.send, size: 18),
                        onPressed: _evolving ? null : _evolve,
                        tooltip: 'Send',
                      ),
                    ),
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _evolve(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // CARD 2: Notifications
            _HintCard(
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.notifications_active,
                        color: Colors.blue, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Get custom alerts!',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Your event already reminds everyone a week out, the '
                          'day before and the day of. Add your own in plain '
                          'words – "remind everyone Thursday at 6 to bring '
                          'cash" – and blast the group any time.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: widget.onOpenNotifications,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding:
                          const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text('Set up', style: TextStyle(fontSize: MimiType.caption)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // CARD 3: Invite / share
            _HintCard(
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(Icons.group_add,
                        color: Colors.green, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Invite someone',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Every event is a link. Drop it in the group chat and '
                          'guests are in – no account needed.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: widget.onInvite,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text('Invite', style: TextStyle(fontSize: MimiType.caption)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Footer
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Maybe later'),
              ),
            ),
          ],
        ),
        ),
      ),
      ),
    );
  }
}

class _HintCard extends StatelessWidget {
  final Widget child;
  const _HintCard({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: 1,
        ),
      ),
      child: child,
    );
  }
}