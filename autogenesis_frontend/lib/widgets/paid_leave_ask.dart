// lib/widgets/paid_leave_ask.dart
//
// UX-AUDIT-6 M3 – somebody who PAID is leaving. Leaving stays private (owner,
// Sep 19 2026), so the host is told only if they say so – but they are asked,
// because the host's Paid tick is the only record of their money and a silent
// leave would take it with them.

import 'package:flutter/material.dart';

/// Ask whether to tell the host so they can pay them back. True: tell them;
/// false: leave quietly; null: they backed out of leaving.
Future<bool?> askTellHostPaid(BuildContext context, {String? price}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(price == null || price.isEmpty ? 'You paid for this one' : 'You paid $price'),
      content: const Text(
        'Let the host know you left, so they can pay you back? If you don\'t, they\'re not told anything.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text("Don't tell them")),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Let them know')),
      ],
    ),
  );
}
