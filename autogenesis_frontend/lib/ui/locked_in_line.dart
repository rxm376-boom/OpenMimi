import 'package:intl/intl.dart';

/// UX-AUDIT-3 M2: what the host reads after locking a date in. It used to be
/// "Locked in – this event now counts down to 2026-10-12" – a raw date, and an
/// em dash on one of its three call sites. One sentence, said one way. It does
/// not claim guests were told: the host can switch that announcement off.
String lockedInLine(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return 'Locked in.';
  return "Locked in for ${DateFormat('EEEE, MMM d').format(d)}.";
}
