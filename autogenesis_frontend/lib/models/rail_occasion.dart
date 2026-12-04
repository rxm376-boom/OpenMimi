/// COLD-START-PLAN §1 — an OCCASION row: a real date, a real template, and
/// the name of the thing that happens on that day.
///
/// It is deliberately NOT a [Build] and must never be made into one. A build
/// is something a person owns; an occasion is a pointer at a template and a
/// day, and tapping it runs the ordinary clone — the template, opened, with
/// its date already set (§1.3). Nothing is seeded (§0.3), so until somebody
/// taps, no event of theirs exists.
///
/// The server stamps the set once, per person, from their own country's
/// public holidays, and each row is deleted like any other row on the rail.
/// The client does no date arithmetic and knows nothing about holidays: it
/// is handed a day and a label, the same way the river's rows are handed a
/// server-projected `lifecycle_next`.
class RailOccasion {
  /// Stable, country-scoped identity ("US-2026-11-21-thanksgiving"). The key
  /// a dismissal names.
  final String key;

  /// What happens that day, in the person's words ("Friendsgiving") — never
  /// the template's own name.
  final String label;

  /// The template this opens (`potluck`, `gift-exchange`, `egg-hunt`).
  final String slug;

  /// The template's OWN emoji, sent by the server rather than mapped here —
  /// so there is only ever one place that decides what a potluck looks like.
  final String icon;
  final String? photo;

  /// The day it sits on: ISO, already offset by the server (Friendsgiving is
  /// the Saturday before Thanksgiving, not Thanksgiving).
  final String date;

  const RailOccasion({
    required this.key,
    required this.label,
    required this.slug,
    required this.icon,
    this.photo,
    required this.date,
  });

  factory RailOccasion.fromJson(Map<String, dynamic> json) => RailOccasion(
    key: (json['key'] as String?) ?? '',
    label: (json['label'] as String?) ?? '',
    slug: (json['slug'] as String?) ?? '',
    icon: (json['icon'] as String?) ?? '📅',
    photo: json['photo'] as String?,
    date: (json['date'] as String?) ?? '',
  );

  /// The rail places rows by date, so a row whose date will not parse has
  /// nowhere to go — [EventRail] drops those rather than guessing at a day.
  DateTime? get day => DateTime.tryParse(date);

  /// Everything a row needs to be renderable and tappable.
  bool get isUsable =>
      key.isNotEmpty && label.isNotEmpty && slug.isNotEmpty && day != null;
}
