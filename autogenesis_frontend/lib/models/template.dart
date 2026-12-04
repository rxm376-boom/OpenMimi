/// Gallery artwork for one template: the composed, already-painted card SVG
/// plus the three colours its own vibe resolves to.
///
/// Painted on the SERVER, unlike a live event's motif. A live page paints its
/// artwork from DesignTokens because the drawing belongs to that page's theme;
/// a gallery card belongs to the OCCASION it advertises and has to look the
/// same to everybody. The client only has one theme — its own — so painting
/// these here would put 67 different occasions in one costume.
class TemplateArt {
  final String card;
  final String accent;
  final String ink;
  final String surface;

  const TemplateArt({
    required this.card,
    required this.accent,
    required this.ink,
    required this.surface,
  });

  static TemplateArt? fromJson(Map<String, dynamic> json) {
    final card = json['card'] as String?;
    if (card == null || card.isEmpty) return null;
    return TemplateArt(
      card: card,
      accent: (json['accent'] as String?) ?? '#2E9BC9',
      ink: (json['ink'] as String?) ?? '#0B1220',
      surface: (json['surface'] as String?) ?? '#FFFFFF',
    );
  }
}

class AppTemplate {
  final String slug;
  final String title;
  final String icon;
  final String description;
  final String? photo;
  // Gallery category ("family", "business", "social", "health", "money",
  // "personal", "utility", … or "general") — drives the template filter chips.
  final String category;

  /// The occasion's TIME SHAPE ("dated" | "recurring" | "tbd"),
  /// resolved on the server from the archetype the category
  /// already declares. Null for anything the table does not cover.
  ///
  /// It is what makes the clone's details step able to state the shape and
  /// ask only for its parameter: a template knows what kind of thing it is,
  /// never which day. Resolved there rather than mapped here, so the table
  /// lives in one place.
  final String? timeShape;

  /// WHERE THE ATTENDEES ARE ("in_person" | "virtual" | "hybrid"), when the
  /// template declares one — VIRTUAL-PLAN §3.2. Null is the ordinary case:
  /// most occasions happen wherever the host says, and the create sheet asks.
  ///
  /// It exists here for one job: PRESELECTING the create sheet's channel
  /// chips, so a host cloning the fundraiser is not asked to tell the
  /// platform something the exemplar already knows. Same rule the time shape
  /// follows — a declared value beats the inference.
  final String? channel;

  /// IS THE CHANNEL QUESTION LIVE FOR THIS OCCASION — VIRTUAL-PLAN §3.3/§5.2.
  /// A different fact from `channel`, which is the ANSWER when a template has
  /// one. A book club is the same occasion in a room or on a link, so the host
  /// is asked; a games night around one device and a chore chart are not, and
  /// a fourth chip row on every create is paid by every host on every event.
  final bool channelFlexible;

  /// The template's own artwork, when it has arrived.
  ///
  /// Deliberately NOT part of `fromJson`: the names come down with
  /// `list_templates` and the pictures follow on their own round-trip, so the
  /// gallery paints text immediately and fills in behind it. Null means the
  /// art has not arrived (or the template has none) and the card falls back to
  /// the emoji tile it has always drawn.
  final TemplateArt? art;

  /// The words the occasion is also known by ("when are you free", "trip"),
  /// so the gallery's search finds it by them (WALK-LOG Journeys 30–32:
  /// "cabin weekend", "when are we free" and "tickets" found nothing).
  final List<String> tags;

  AppTemplate({
    required this.slug,
    required this.title,
    required this.icon,
    required this.description,
    this.category = 'general',
    this.photo,
    this.timeShape,
    this.channel,
    this.channelFlexible = false,
    this.art,
    this.tags = const [],
  });

  AppTemplate withArt(TemplateArt? art) => AppTemplate(
    slug: slug,
    title: title,
    icon: icon,
    description: description,
    category: category,
    photo: photo,
    timeShape: timeShape,
    channel: channel,
    channelFlexible: channelFlexible,
    art: art ?? this.art,
    tags: tags,
  );

  factory AppTemplate.fromJson(Map<String, dynamic> json) {
    return AppTemplate(
      slug: (json['slug'] as String?) ?? '',
      title: (json['title'] as String?) ?? 'Untitled',
      icon: (json['icon'] as String?) ?? '✨',
      description: (json['description'] as String?) ?? '',
      photo: json['photo'] as String?,
      category: (json['category'] as String?) ?? 'general',
      timeShape: (json['time_shape'] as String?),
      channel: (json['channel'] as String?),
      channelFlexible: json['channel_flexible'] == true,
      tags: [
        if (json['tags'] is List)
          for (final t in json['tags'] as List)
            if (t is String && t.trim().isNotEmpty) t.trim(),
      ],
    );
  }
}
