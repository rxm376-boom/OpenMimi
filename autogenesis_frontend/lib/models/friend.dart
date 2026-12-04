// lib/models/friend.dart
//
// Models for the friends feature. Three shapes:
//
//   - Friend: an accepted friendship (used in friends list, friends apps feed)
//   - FriendRequest: a pending request, incoming or outgoing
//   - UserSearchResult: a user found via search, decorated with the
//     current relationship to the searcher

class Friend {
  final int userId;
  final String? username;
  final String? email; // null if the friend hid their email
  final String? profileIconEmoji;
  final String? profileIconUrl;
  final String? signatureName;
  final String? signatureFont;
  final String displayHandle;
  final int friendId; // the row id in the friends table
  final DateTime? acceptedAt;

  Friend({
    required this.userId,
    required this.displayHandle,
    required this.friendId,
    this.username,
    this.email,
    this.profileIconEmoji,
    this.profileIconUrl,
    this.signatureName,
    this.signatureFont,
    this.acceptedAt,
  });

  factory Friend.fromJson(Map<String, dynamic> json) {
    return Friend(
      userId: json['id'] as int,
      displayHandle: (json['display_handle'] as String?) ?? 'user',
      username: json['username'] as String?,
      email: json['email'] as String?,
      profileIconEmoji: json['profile_icon_emoji'] as String?,
      profileIconUrl: json['profile_icon_url'] as String?,
      signatureName: json['signature_name'] as String?,
      signatureFont: json['signature_font'] as String?,
      friendId: json['friend_id'] as int,
      acceptedAt: _parseDt(json['accepted_at']),
    );
  }

  static DateTime? _parseDt(dynamic v) {
    if (v is String) return DateTime.tryParse(v);
    return null;
  }
}

class FriendRequest {
  final int userId;
  final String? username;
  final String? email;
  final String? profileIconEmoji;
  final String? profileIconUrl;
  final String? signatureName;
  final String? signatureFont;
  final String displayHandle;
  final int friendId;
  final DateTime? sentAt;

  FriendRequest({
    required this.userId,
    required this.displayHandle,
    required this.friendId,
    this.username,
    this.email,
    this.profileIconEmoji,
    this.profileIconUrl,
    this.signatureName,
    this.signatureFont,
    this.sentAt,
  });

  factory FriendRequest.fromJson(Map<String, dynamic> json) {
    return FriendRequest(
      userId: json['id'] as int,
      displayHandle: (json['display_handle'] as String?) ?? 'user',
      username: json['username'] as String?,
      email: json['email'] as String?,
      profileIconEmoji: json['profile_icon_emoji'] as String?,
      profileIconUrl: json['profile_icon_url'] as String?,
      signatureName: json['signature_name'] as String?,
      signatureFont: json['signature_font'] as String?,
      friendId: json['friend_id'] as int,
      sentAt: _parseDt(json['sent_at']),
    );
  }

  static DateTime? _parseDt(dynamic v) {
    if (v is String) return DateTime.tryParse(v);
    return null;
  }
}

/// Relationship status returned in search results. The string `status` is
/// the discriminator: 'none' | 'pending' | 'accepted'. For pending,
/// `direction` is 'you_sent' or 'they_sent'.
class UserRelationship {
  final String status;
  final int? friendId;
  final String? direction;

  UserRelationship({required this.status, this.friendId, this.direction});

  bool get isNone => status == 'none';
  bool get isPending => status == 'pending';
  bool get isAccepted => status == 'accepted';
  bool get youSent => isPending && direction == 'you_sent';
  bool get theySent => isPending && direction == 'they_sent';

  factory UserRelationship.fromJson(Map<String, dynamic> json) {
    return UserRelationship(
      status: (json['status'] as String?) ?? 'none',
      friendId: json['friend_id'] as int?,
      direction: json['direction'] as String?,
    );
  }
}

class UserSearchResult {
  final int userId;
  final String displayHandle;
  final String? username;
  final String? email;
  final String? profileIconEmoji;
  final String? profileIconUrl;
  final String? signatureName;
  final String? signatureFont;
  final UserRelationship relationship;

  UserSearchResult({
    required this.userId,
    required this.displayHandle,
    required this.relationship,
    this.username,
    this.email,
    this.profileIconEmoji,
    this.profileIconUrl,
    this.signatureName,
    this.signatureFont,
  });

  factory UserSearchResult.fromJson(Map<String, dynamic> json) {
    return UserSearchResult(
      userId: json['id'] as int,
      displayHandle: (json['display_handle'] as String?) ?? 'user',
      username: json['username'] as String?,
      email: json['email'] as String?,
      profileIconEmoji: json['profile_icon_emoji'] as String?,
      profileIconUrl: json['profile_icon_url'] as String?,
      signatureName: json['signature_name'] as String?,
      signatureFont: json['signature_font'] as String?,
      relationship: UserRelationship.fromJson(
        Map<String, dynamic>.from(json['relationship'] as Map? ?? {}),
      ),
    );
  }
}
