// lib/models/notification_item.dart
//
// A persisted notification delivery. Different from notification *rules*
// (which configure WHEN to alert) — this represents a single fired alert
// that's been delivered to this user.

class NotificationItem {
  final int id;
  final int? ruleId;
  final int? buildId;

  /// The EVENT THIS IS ABOUT, by name, server-projected on both the list and
  /// the live push.
  ///
  /// The timeline used to resolve this itself, by looking [buildId] up in the
  /// launcher list and falling through to a generic "Page" when it missed —
  /// and it missed for every alert about a build that list does not carry:
  /// a page shared with you may not
  /// have landed yet, and the list is not loaded at all on a cold open. Every
  /// row in a full timeline then read "Page" in the slot where the event's
  /// name belongs. One fact, one owner, and the owner is the server.
  ///
  /// null when the alert has no event behind it. The row draws NO chip then,
  /// rather than a placeholder word.
  final String? buildTitle;
  final String? topic;
  final String message;
  final Map<String, dynamic> data;
  final DateTime insertedAt;
  final DateTime? readAt;

  NotificationItem({
    required this.id,
    required this.message,
    required this.insertedAt,
    this.ruleId,
    this.buildId,
    this.buildTitle,
    this.topic,
    this.data = const {},
    this.readAt,
  });

  bool get isUnread => readAt == null;

  factory NotificationItem.fromJson(Map<String, dynamic> json) {
    return NotificationItem(
      id: json['id'] as int,
      ruleId: json['rule_id'] as int?,
      buildId: json['build_id'] as int?,
      buildTitle: (json['build_title'] as String?)?.trim().isEmpty == true
          ? null
          : json['build_title'] as String?,
      topic: json['topic'] as String?,
      message: (json['message'] as String?) ?? 'Alert',
      data: json['data'] is Map
          ? Map<String, dynamic>.from(json['data'] as Map)
          : <String, dynamic>{},
      insertedAt: _parseDt(json['inserted_at']) ?? DateTime.now(),
      readAt: _parseDt(json['read_at']),
    );
  }

  NotificationItem copyWith({DateTime? readAt}) {
    return NotificationItem(
      id: id,
      ruleId: ruleId,
      buildId: buildId,
      buildTitle: buildTitle,
      topic: topic,
      message: message,
      data: data,
      insertedAt: insertedAt,
      readAt: readAt ?? this.readAt,
    );
  }

  /// The server sends UTC ISO8601 ("…Z"), which `DateTime.tryParse` keeps
  /// UTC-FLAGGED. Every `.hour` / `.day` read off that value is then UTC
  /// wall-clock, so an evening alert renders with tomorrow's date and a
  /// time nobody in this timezone recognizes. Convert once, here, rather
  /// than in each of the four places that format it.
  static DateTime? _parseDt(dynamic v) {
    if (v is String) return DateTime.tryParse(v)?.toLocal();
    return null;
  }
}