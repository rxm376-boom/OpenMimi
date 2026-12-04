/// "20m ago" for an ISO timestamp, prefixed with [prefix]. Null when absent or
/// unparseable – a caller then omits the line rather than showing "never".
///
/// (Kept from the event Alerts panel's old edit sheet, which went with the
/// panel's management half on Sep 26 2026 – UX-AUDIT-12. The desk's alert
/// page still reads it.)
String? relativeTimeLabel(dynamic iso, [String prefix = '']) {
  if (iso is! String || iso.isEmpty) return null;
  final dt = DateTime.tryParse(iso);
  if (dt == null) return null;
  final d = DateTime.now().difference(dt);
  final rel = d.inMinutes < 1
      ? 'just now'
      : d.inMinutes < 60
      ? '${d.inMinutes}m ago'
      : d.inHours < 24
      ? '${d.inHours}h ago'
      : '${d.inDays}d ago';
  return '$prefix$rel';
}
