// lib/widgets/send_time_picker.dart
//
// WHEN SHOULD IT GO? (owner, Sep 25 2026) – the one day-then-time pick for a
// message that goes later: scheduling one from the chat, and changing the
// time of anything in Coming up or the preview. One picker, so "change the
// time" asks the same question everywhere it is offered.

import 'package:flutter/material.dart';

/// A day, then a time, in the device's clock. Null when either is cancelled,
/// or when the moment picked has already passed (the caller is told so by
/// [onPast], if given, rather than sending a time the server refuses).
Future<DateTime?> pickSendTime(
  BuildContext context, {
  DateTime? initial,
  String? helpText,
  VoidCallback? onPast,
}) async {
  final now = DateTime.now();
  final start = (initial != null && initial.isAfter(now)) ? initial.toLocal() : now.add(const Duration(hours: 1));
  final day = await showDatePicker(
    context: context,
    helpText: helpText,
    initialDate: DateTime(start.year, start.month, start.day),
    firstDate: DateTime(now.year, now.month, now.day),
    lastDate: now.add(const Duration(days: 365)),
  );
  if (day == null || !context.mounted) return null;
  final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(start));
  if (time == null) return null;
  final at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
  if (!at.isAfter(DateTime.now())) {
    onPast?.call();
    return null;
  }
  return at;
}

/// "Fri, Oct 3 · 6:00 PM" – a scheduled message's moment, in the device's
/// clock; "Today" and "Tomorrow" by name.
String sendTimeLabel(DateTime at) {
  final t = at.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final clock = '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  final String dayWords;
  if (day == today) {
    dayWords = 'Today';
  } else if (day == today.add(const Duration(days: 1))) {
    dayWords = 'Tomorrow';
  } else {
    dayWords = '${weekdays[t.weekday - 1]}, ${months[t.month - 1]} ${t.day}${t.year != now.year ? ', ${t.year}' : ''}';
  }
  return '$dayWords · $clock';
}
