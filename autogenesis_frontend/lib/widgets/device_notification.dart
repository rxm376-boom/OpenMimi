// lib/widgets/device_notification.dart
//
// PLAY-IT-THROUGH-PLAN §3.3 — A NOTIFICATION THAT LOOKS LIKE ONE.
//
// "How your event runs" shows every message landing on the page the way it
// lands on a guest's device. The owner kept exactly one thing from the replay
// draft: the push notifications. So this has to read as the real thing, and
// two rules make it so:
//
//   * THE WORDS ARE NEVER MOCKED. The title and body arrive from the server's
//     own `Notifications.push_face/3` – the same function the sender calls –
//     so the replay cannot word a push differently from the push that goes.
//   * THE SHAPE IS THE HOST'S OWN DEVICE. An iPhone host sees the iOS banner,
//     an Android host the Android one. System font, not the event's face: a
//     notification is the operating system talking, and wearing the event's
//     display font is the tell that it is a mock-up.
//
// It grows with large text rather than clipping (RENDER-PLAN: never cap text
// scaling), and it is decorative in the replay – taps belong to the detail
// card under it.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Which shape to draw. [auto] follows the device the host is holding.
enum NotificationStyle { auto, ios, android }

class DeviceNotification extends StatelessWidget {
  const DeviceNotification({
    super.key,
    required this.title,
    required this.body,
    this.forYou = false,
    this.when = 'now',
    this.style = NotificationStyle.auto,
    this.maxBodyLines = 4,
  });

  /// The push title – the event's name, as the sender signs it.
  final String title;
  final String body;

  /// A host's own notification: the label says only they get it.
  final bool forYou;
  final String when;
  final NotificationStyle style;
  final int maxBodyLines;

  static const String _appName = 'Mimi';

  NotificationStyle _resolved() {
    if (style != NotificationStyle.auto) return style;
    return defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS
        ? NotificationStyle.ios
        : NotificationStyle.android;
  }

  @override
  Widget build(BuildContext context) {
    final s = _resolved();
    final label = forYou ? 'Only you get this' : null;
    return Semantics(
      container: true,
      label: '${forYou ? 'Notification for you' : 'Notification'}: $title. $body',
      excludeSemantics: true,
      child: s == NotificationStyle.ios ? _ios(context, label) : _android(context, label),
    );
  }

  Widget _icon(double size, double radius) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.asset(
          'assets/icon/mimi_icon_96.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Container(
            width: size,
            height: size,
            color: const Color(0xFF87CEEB),
            alignment: Alignment.center,
            child: Text('m', style: TextStyle(fontSize: size * 0.5, fontWeight: FontWeight.w900, color: const Color(0xFF0B1220))),
          ),
        ),
      );

  // iOS: a frosted rounded card, the app icon in its squircle, the title bold
  // with "now" at the right, the body under it.
  Widget _ios(BuildContext context, String? label) {
    const ink = Color(0xFF111111);
    const muted = Color(0xFF6B6B70);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xF2F4F4F6),
        borderRadius: BorderRadius.circular(22),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _icon(38, 9),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ink, height: 1.25)),
                    ),
                    const SizedBox(width: 8),
                    Text(when, style: const TextStyle(fontSize: 13, color: muted, height: 1.3)),
                  ],
                ),
                const SizedBox(height: 1),
                Text(body,
                    maxLines: maxBodyLines,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, color: ink, height: 1.3)),
                if (label != null) ...[
                  const SizedBox(height: 3),
                  Text(label, style: const TextStyle(fontSize: 12.5, color: Color(0xFF2F55B8), fontWeight: FontWeight.w600)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Android: the small icon, "Mimi · now" in the header row, then the bold
  // title and the body.
  Widget _android(BuildContext context, String? label) {
    const ink = Color(0xFF1F1F1F);
    const muted = Color(0xFF5F6368);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 13),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [BoxShadow(color: Color(0x2E000000), blurRadius: 18, offset: Offset(0, 6))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _icon(18, 9),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  forYou ? '$_appName · for you · $when' : '$_appName · $when',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: forYou ? const Color(0xFF2F55B8) : muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: ink, height: 1.25)),
          const SizedBox(height: 2),
          Text(body,
              maxLines: maxBodyLines,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, color: ink, height: 1.35)),
        ],
      ),
    );
  }
}

/// The same message as an email lands in an inbox – for the guests without
/// the app, who get it by email instead (`Notifications.reach_out/2`). Sender,
/// subject, first line: what a person scanning an inbox actually sees.
class EmailPreviewRow extends StatelessWidget {
  const EmailPreviewRow({super.key, required this.from, required this.subject, required this.preview});

  final String from;
  final String subject;
  final String preview;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF1F1F1F);
    const muted = Color(0xFF5F6368);
    return Semantics(
      container: true,
      label: 'Email from $from: $subject. $preview',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE3E6EA)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: const BoxDecoration(color: Color(0xFF87CEEB), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: const Text('M', style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF0B1220))),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(from, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink)),
                  Text(subject, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: ink)),
                  Text(preview, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: muted)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
