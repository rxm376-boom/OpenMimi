// "Move the plan too?" — the confirm a host sees when they change the date of
// an event whose page carries a schedule.
//
// Seed dates expand ONCE, at first open, so moving the event leaves the run of
// show on the old day: two answers to "when is this" on one page, in the
// calendar file and in the day-before push. The server works out what would
// move (Agenda.plan_shift/2, computed where both dates exist) and the host
// taps — the same shape ANNOUNCE uses for "Tell everyone?", and for the same
// reason: a consequence belongs to the moment that caused it, not to a desk
// row hours later.
//
// It lives here rather than inside the details sheet because there are TWO
// doors onto a date — the sheet, and a DatePoll lock-in — and two copies of
// one dialog is how they end up describing the same act differently.

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';

/// The schedule stayed on the old day. Seed dates expand once, at first
/// open, so moving the event leaves the run of show behind — two answers to
/// "when is this" on one page, in the calendar file and in the day-before
/// push. The server works out what would move; this is where the host says
/// yes, in the same breath as the change that caused it.
Future<void> askToMovePlan(BuildContext context, BuildChannelService svc) async {
  final plan = svc.pendingPlanMove;
  svc.clearPendingPlanMove();
  if (plan == null || !context.mounted) return;

  final days = plan['days'] is int ? plan['days'] as int : 0;
  final count = plan['count'] is int ? plan['count'] as int : 0;
  if (days == 0 || count <= 0) return;

  final messenger = ScaffoldMessenger.of(context);

  final move = await showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: const Text('Move the plan too?'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The schedule on the page is still on ${_dayWords(plan['from'])}.',
              style: const TextStyle(fontSize: MimiType.rowLine, color: Colors.black87),
            ),
            const SizedBox(height: 8),
            Text(
              '${plan['line'] ?? '$count items move'}, to ${_dayWords(plan['to'])}.',
              style: const TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              'Times stay exactly as they are – only the day changes.',
              style: TextStyle(fontSize: MimiType.caption, color: Colors.black54),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(false),
          child: const Text('Leave it'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dctx).pop(true),
          child: const Text('Move it'),
        ),
      ],
    ),
  );

  if (!context.mounted || move != true) return;

  final err = await svc.movePlan(days);
  if (!context.mounted) return;
messenger.showSnackBarCapped(
    SnackBar(
      content: Text(err ?? 'The plan moved with it.'),
      backgroundColor: err == null ? null : Colors.red,
    ),
  );
}

/// "Sat 14 Sep" from an ISO date, or the raw value when it will not parse.
String _dayWords(dynamic iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  if (d == null) return '${iso ?? 'the old date'}';
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${days[d.weekday - 1]} ${d.day} ${months[d.month - 1]}';
}
