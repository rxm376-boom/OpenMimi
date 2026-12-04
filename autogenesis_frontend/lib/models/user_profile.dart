// lib/models/user_profile.dart
//
// Represents the current logged-in user's profile. Different from a "user
// summary" of OTHER users (which omits email when hidden and has a
// different shape).

class UserProfile {
  final int id;
  final String email;
  final String? username;
  final String? profileIconEmoji;
  final String? profileIconUrl;
  final String? signatureName;
  final String? signatureFont;
  final bool hideEmailFromOthers;

  /// DARK MODE (HOUSE-PALETTE-PLAN): the account's own look for the
  /// platform's screens, the same on every device. Off unless set.
  final bool darkMode;

  /// WHO MAY SEE MY EMAIL — 'everyone' | 'friends' | 'nobody'. A signed-in
  /// person never hands their address to an event (Mimi already has it), so
  /// who sees it is theirs to decide. Governs ACCOUNTS only: a link guest has
  /// to give an email or phone to engage with an event at all, and handing it
  /// over is giving it to the host.
  final String contactVisibility;
  /// Whether the account's email is verified (magic-link confirmed). Drives
  /// the verify-your-email card in profile settings.
  final bool emailVerified;
  final bool seenFirstBuildHint;
  final bool seenHomeTour;

  /// SHELL-PLAN §4 — when this person last opened the memories grid, as the
  /// server wrote it. The memories door badges on what has arrived since:
  /// each event carries `memoriesAt` (when its album last changed) and the
  /// badge is the comparison.
  ///
  /// NULL MEANS NEVER OPENED, and it earns no badge rather than one counting
  /// a whole history somebody already lived through. That is why it is a
  /// nullable timestamp and not a bool with a default.
  final String? memoriesSeenAt;

  /// Platform-wide content language (ISO 639-1, default "en"): the person's
  /// `language` primitive, which pages read.
  final String contentLanguage;

  /// CAPABILITY LAYER (Phase 2). Both null = auto (session-derived).
  ///   locale   — BCP-47 ("en-US") formatting preference.
  ///   timezone — IANA published zone other members resolve.
  final String? locale;
  final String? timezone;

  /// Per-category notification preferences (the bell's feed, channels, quiet
  /// hours): {category: bool}. Absent/true =
  /// shown, false = muted.
  final Map<String, dynamic> notificationPrefs;

  /// PROFILE PRIMITIVES (Phase 3): the socials/handles registry
  /// ({field: handle}, only filled fields present). Builds read these through
  /// the owner-fill ($profile.owner.*) / caller-stamp ($context.caller_*)
  /// primitives, never via app inputs.
  final Map<String, dynamic> socials;

  /// CAPABILITY LAYER (Phase 3): the identity registry ({field: value}). v1 is
  /// pronouns only. Round-tripped by settings; builds read it via primitives.
  final Map<String, dynamic> identity;

  /// CAPABILITY LAYER (Phase 5): the payments registry ({provider: handle}).
  /// The user's OWN destinations, shown in settings. A member's is never sent to
  /// another viewer (mediated — reachable only via pay_member).
  final Map<String, dynamic> payments;

  /// CARE-PLAN §1: dietary + access needs ({dietary: [...], access: [...],
  /// note}) — prefills the RSVP step; hosts of events you answer see it.
  final Map<String, dynamic> needs;

  /// The closed needs vocabulary the server ships ([{group, key, label}]).
  final List<Map<String, dynamic>> needsVocabulary;

  /// BRAND (owner, Sep 22 2026): {logo, logo_dark, colors: [main, second],
  /// new_events}. Every key optional; the server keeps only what may be
  /// stored. Events read the logo as `$profile.owner.logo`.
  final Map<String, dynamic> brand;

  String get brandLogo => '${brand['logo'] ?? ''}';
  String get brandLogoDark => '${brand['logo_dark'] ?? ''}';
  bool get hasBrandLogo => brandLogo.isNotEmpty || brandLogoDark.isNotEmpty;

  /// The brand colours as `#RRGGBB`, main first (empty when none).
  List<String> get brandColors => brand['colors'] is List
      ? [for (final c in brand['colors'] as List) if (c is String && c.isNotEmpty) c]
      : const [];

  /// Whether new events start in the brand colours.
  bool get brandOnNewEvents => brand['new_events'] == true;

  /// TEAMS-PLAN §1: the domains this person may open an event to ("Anyone at
  /// lincoln.edu") – their confirmed addresses that are not free mail. Empty
  /// for most people, and then the choice is never offered.
  final List<String> doorDomains;

  /// TEAMS-PLAN §2: the teams this person is on or invited to.
  final List<TeamSummary> teams;

  /// Whether the user actually SET a display name (signatureName is the
  /// server-derived display value and falls back to the handle, so it can't
  /// answer this by itself).
  final bool hasDisplayName;

  UserProfile({
    required this.id,
    required this.email,
    this.username,
    this.profileIconEmoji,
    this.profileIconUrl,
    this.signatureName,
    this.signatureFont,
    this.hideEmailFromOthers = false,
    this.darkMode = false,
    this.contactVisibility = 'friends',
    this.emailVerified = false,
    this.seenFirstBuildHint = true,
    this.seenHomeTour = true,
    this.memoriesSeenAt,
    this.contentLanguage = 'en',
    this.locale,
    this.timezone,
    this.hasDisplayName = true,
    this.notificationPrefs = const {},
    this.socials = const {},
    this.identity = const {},
    this.payments = const {},
    this.needs = const {},
    this.needsVocabulary = const [],
    this.brand = const {},
    this.doorDomains = const [],
    this.teams = const [],
  });

  bool get hasUsername => username != null && username!.isNotEmpty;

  /// The user's pronouns ("" when unset).
  String get pronouns => (identity['pronouns'] as String?) ?? '';
  String get displayName {
    final sig = signatureName?.trim();
    if (sig != null && sig.isNotEmpty) return sig;
    final name = username?.trim();
    if (name != null && name.isNotEmpty) return name;
    return email;
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as int,
      email: (json['email'] as String?) ?? '',
      username: json['username'] as String?,
      profileIconEmoji: json['profile_icon_emoji'] as String?,
      profileIconUrl: json['profile_icon_url'] as String?,
      signatureName: json['signature_name'] as String?,
      signatureFont: json['signature_font'] as String?,
      hideEmailFromOthers: (json['hide_email_from_others'] as bool?) ?? false,
      darkMode: (json['dark_mode'] as bool?) ?? false,
      contactVisibility: (json['contact_visibility'] as String?) ?? 'friends',
      emailVerified: (json['email_verified'] as bool?) ?? false,
      seenFirstBuildHint: (json['seen_first_build_hint'] as bool?) ?? true,
      // Default TRUE (don't show/nag) so an older server never over-prompts.
      seenHomeTour: (json['seen_home_tour'] as bool?) ?? true,
      memoriesSeenAt: json['memories_seen_at'] as String?,
      contentLanguage: (json['content_language'] as String?) ?? 'en',
      locale: json['locale'] as String?,
      timezone: json['timezone'] as String?,
      hasDisplayName: (json['has_display_name'] as bool?) ?? true,
      notificationPrefs: json['notification_prefs'] is Map
          ? Map<String, dynamic>.from(json['notification_prefs'] as Map)
          : const {},
      socials: json['socials'] is Map
          ? Map<String, dynamic>.from(json['socials'] as Map)
          : const {},
      identity: json['identity'] is Map
          ? Map<String, dynamic>.from(json['identity'] as Map)
          : const {},
      payments: json['payments'] is Map
          ? Map<String, dynamic>.from(json['payments'] as Map)
          : const {},
      needs: json['needs'] is Map
          ? Map<String, dynamic>.from(json['needs'] as Map)
          : const {},
      needsVocabulary: json['needs_vocabulary'] is List
          ? (json['needs_vocabulary'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : const [],
      brand: json['brand'] is Map
          ? Map<String, dynamic>.from(json['brand'] as Map)
          : const {},
      doorDomains: json['door_domains'] is List
          ? [for (final d in json['door_domains'] as List) if (d is String && d.isNotEmpty) d]
          : const [],
      teams: json['teams'] is List
          ? [for (final t in json['teams'] as List) if (t is Map) TeamSummary.fromJson(Map<String, dynamic>.from(t))]
          : const [],
    );
  }

  UserProfile copyWith({
    int? id,
    String? email,
    String? username,
    String? profileIconEmoji,
    String? profileIconUrl,
    String? signatureName,
    String? signatureFont,
    bool? hideEmailFromOthers,
    bool? darkMode,
    String? contactVisibility,
    bool? emailVerified,
    bool? seenFirstBuildHint,
    bool? seenHomeTour,
    String? memoriesSeenAt,
    String? contentLanguage,
    String? locale,
    String? timezone,
    bool? hasDisplayName,
    Map<String, dynamic>? notificationPrefs,
    Map<String, dynamic>? socials,
    Map<String, dynamic>? identity,
    Map<String, dynamic>? payments,
    Map<String, dynamic>? needs,
    List<Map<String, dynamic>>? needsVocabulary,
    Map<String, dynamic>? brand,
    List<String>? doorDomains,
    List<TeamSummary>? teams,
  }) {
    return UserProfile(
      id: id ?? this.id,
      email: email ?? this.email,
      username: username ?? this.username,
      profileIconEmoji: profileIconEmoji ?? this.profileIconEmoji,
      profileIconUrl: profileIconUrl ?? this.profileIconUrl,
      signatureName: signatureName ?? this.signatureName,
      signatureFont: signatureFont ?? this.signatureFont,
      hideEmailFromOthers: hideEmailFromOthers ?? this.hideEmailFromOthers,
      darkMode: darkMode ?? this.darkMode,
      contactVisibility: contactVisibility ?? this.contactVisibility,
      emailVerified: emailVerified ?? this.emailVerified,
      seenFirstBuildHint: seenFirstBuildHint ?? this.seenFirstBuildHint,
      seenHomeTour: seenHomeTour ?? this.seenHomeTour,
      memoriesSeenAt: memoriesSeenAt ?? this.memoriesSeenAt,
      contentLanguage: contentLanguage ?? this.contentLanguage,
      locale: locale ?? this.locale,
      timezone: timezone ?? this.timezone,
      hasDisplayName: hasDisplayName ?? this.hasDisplayName,
      notificationPrefs: notificationPrefs ?? this.notificationPrefs,
      socials: socials ?? this.socials,
      identity: identity ?? this.identity,
      payments: payments ?? this.payments,
      needs: needs ?? this.needs,
      needsVocabulary: needsVocabulary ?? this.needsVocabulary,
      brand: brand ?? this.brand,
      doorDomains: doorDomains ?? this.doorDomains,
      teams: teams ?? this.teams,
    );
  }
}

/// TEAMS-PLAN §2: one team this person is on or invited to – its row in
/// Profile settings, a choice in "Host as" and "Hosted by".
class TeamSummary {
  final int id;
  final String name;
  final String? handle;
  final String? logo;

  /// 'owner' | 'organizer'.
  final String role;

  /// 'active' | 'invited'.
  final String state;
  final int organizers;

  /// An invitation's asker and when it was sent (null once answered) – what
  /// its row in Alerts says.
  final String? invitedBy;
  final DateTime? invitedAt;

  const TeamSummary({
    required this.id,
    required this.name,
    this.handle,
    this.logo,
    this.role = 'organizer',
    this.state = 'active',
    this.organizers = 1,
    this.invitedBy,
    this.invitedAt,
  });

  bool get active => state == 'active';
  bool get owner => role == 'owner';

  factory TeamSummary.fromJson(Map<String, dynamic> j) => TeamSummary(
        id: j['id'] is int ? j['id'] as int : int.tryParse('${j['id']}') ?? 0,
        name: '${j['name'] ?? 'Team'}',
        handle: j['handle'] as String?,
        logo: (j['logo'] is String && (j['logo'] as String).isNotEmpty) ? j['logo'] as String : null,
        role: '${j['role'] ?? 'organizer'}',
        state: '${j['state'] ?? 'active'}',
        organizers: j['organizers'] is int ? j['organizers'] as int : 1,
        invitedBy: j['invited_by'] as String?,
        invitedAt: j['invited_at'] is String ? DateTime.tryParse(j['invited_at'] as String)?.toLocal() : null,
      );
}
