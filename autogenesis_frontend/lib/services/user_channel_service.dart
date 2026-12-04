import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:phoenix_socket/phoenix_socket.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/build.dart';
import '../models/rail_occasion.dart';
import '../transport/socket_client.dart';
import '../models/user_profile.dart';
import '../models/friend.dart';
import '../models/template.dart';
import 'image_shrink.dart';
import 'location_service.dart';
import 'device_locale.dart';
import 'funnel_client.dart';
import '../models/notification_item.dart';
import 'host_scope.dart';

/// A refusal whose message is written for the person reading it (a daily
/// limit, a decline). `toString` is the message alone, so a snackbar can show
/// it as it is instead of "Exception: {code: …}".
class UserFacingException implements Exception {
  final String message;
  const UserFacingException(this.message);

  @override
  String toString() => message;
}

class NeedsUsernameException implements Exception {
  final String message;
  NeedsUsernameException([this.message = 'Set a username to continue.']);

  @override
  String toString() => 'NeedsUsernameException: $message';
}

/// The server refused a people search (rate limited). Carries its message so
/// the dialog can say why the list is empty instead of "No people found".
class PeopleSearchRefused implements Exception {
  final String message;
  PeopleSearchRefused(this.message);

  @override
  String toString() => message;
}

class UserChannelService extends ChangeNotifier implements HostScope {
  final SocketClient _socketClient;
  // The connected, authenticated socket this service runs on. Use this to open
  // mini apps from anywhere (rather than context.read, which can miss the
  // provider when on a pushed route).
  SocketClient get socketClient => _socketClient;
  final int userId;

  /// THE SIGNED-IN ACCOUNT, while its channel is joined — null for a link
  /// guest and after sign-out. For a surface drawn from an event's own
  /// channel that still acts as the account: the person card's Add to
  /// community and Message go through here whichever door opened the card.
  /// Same lifetime as the funnel transport (`FunnelClient.attach`/`detach`).
  static UserChannelService? active;

  PhoenixChannel? _channel;
  StreamSubscription? _buildCompleteSub;
  StreamSubscription? _buildLabeledSub;
  StreamSubscription? _buildArtworkSub;
  StreamSubscription? _buildQuestionSub;
  StreamSubscription? _buildUpdatingSub;
  StreamSubscription? _buildFailedSub;
  StreamSubscription? _evolutionCompleteSub;
  StreamSubscription? _evolutionFailedSub;
  StreamSubscription? _newInviteSub;
  StreamSubscription? _notificationDeliveredSub;
  StreamSubscription? _friendRequestReceivedSub;
  StreamSubscription? _friendRequestAcceptedSub;
  StreamSubscription? _friendRemovedSub;
  StreamSubscription? _activityEventSub;
  StreamSubscription? _activityReactionSub;

  UserProfile? _myProfile;
  UserProfile? get myProfile => _myProfile;

  bool _joined = false;
  String? _lastError;

  // Reconnection tracking
  int _joinedEpoch = -1;
  bool _rejoining = false;

  List<Build> _builds = [];
  bool _hasBuildList = false;
  bool get hasBuildList => _hasBuildList;
  bool _generating = false;
  String? _generatingError;

  // Monotonic failure counter: bumps on every build_failed push so the UI
  // can show each failure's snackbar exactly once (comparing the error TEXT
  // would swallow two identical failures in a row). The rail no longer
  // renders failed builds at all — the snackbar is the whole signal.
  int _generatingErrorSeq = 0;
  int get generatingErrorSeq => _generatingErrorSeq;

  // The build the last failure was about, and whether it can be asked again
  // (the server says: a failure that was ours can, a decline cannot).
  int? _failedBuildId;
  int? get failedBuildId => _failedBuildId;
  bool _failedRetryable = false;
  bool get failedRetryable => _failedRetryable;

  /// TRY AGAIN on a failed build: the same request, on the same row. Returns
  /// null on success, else the words to show.
  Future<String?> retryBuild(int buildId) async {
    if (!_joined) return "Couldn't reach Mimi – check your connection and try again.";
    try {
      final reply = await _channel!.push('retry_build', {'build_id': buildId}).future;
      if (reply.isOk) {
        _generatingError = null;
        if (_failedBuildId == buildId) {
          _failedBuildId = null;
          _failedRetryable = false;
        }
        await listBuilds();
        return null;
      }
      final r = reply.response;
      return (r is Map && r['message'] is String)
          ? r['message'] as String
          : "Couldn't try that again – start it fresh from Create event.";
    } catch (_) {
      return "Couldn't reach Mimi – check your connection and try again.";
    }
  }

  List<Map<String, dynamic>> _receivedInvites = [];
  List<Map<String, dynamic>> _sentInvites = [];
  final Set<String> _receivedInviteHints = {};
  final Set<String> _sentInviteHints = {};
  final Map<int, int> _activityHintsByUser = {};

  List<Friend> _friends = [];
  List<Friend> get friends => List.unmodifiable(_friends);

  List<FriendRequest> _incomingRequests = [];
  List<FriendRequest> get incomingRequests =>
      List.unmodifiable(_incomingRequests);

  List<FriendRequest> _outgoingRequests = [];
  List<FriendRequest> get outgoingRequests =>
      List.unmodifiable(_outgoingRequests);

  // Badge: count of incoming requests the user hasn't acknowledged yet.
  // Increments on `friend_request_received` push. Resets when the user
  // opens the Friends section in Settings (markFriendRequestsSeen).
  // PERSON-MUTE: a request from somebody you muted is in the list, silently.
  int get unseenFriendRequests =>
      _incomingRequests.where((r) => !_mutedIds.contains(r.userId)).length;

  void markFriendRequestsSeen() {}

  /// Is the in-app switch off for [category]? Mirrors
  /// `Accounts.notification_channel_muted?/3`: a nested pref names the channel,
  /// the legacy bool `false` was the in-app mute, and direct messages inherit
  /// the "messages" choice until they have one of their own.
  bool inAppMuted(String category) {
    final prefs = myProfile?.notificationPrefs ?? const {};
    final v = prefs[category];
    if (v is Map && v['in_app'] is bool) return v['in_app'] == false;
    if (v == false) return true;
    if (category == 'direct_messages') return inAppMuted('messages');
    return false;
  }

  /// THE BELL'S ONE NUMBER: deliveries (the server already leaves muted ones
  /// out), plus direct messages and friend requests unless their in-app
  /// switch is off – so the badge never counts what the list will not show.
  int get bellCount =>
      unreadCount +
      (inAppMuted('direct_messages') ? 0 : dmUnreadTotal) +
      (inAppMuted('friend_requests') ? 0 : unseenFriendRequests) +
      // TEAMS-PLAN §2: an invitation to organize waits in Alerts like a
      // friend request does.
      (inAppMuted('app_invites') ? 0 : pendingTeamInvites.length);

  /// TEAMS-PLAN §2: invitations to organize for a team, still to answer.
  List<TeamSummary> get pendingTeamInvites => [for (final t in teams) if (!t.active) t];

  // === NOTIFICATIONS STATE ===
  List<Map<String, dynamic>> _notifications = [];
  List<Map<String, dynamic>> get notifications =>
      List.unmodifiable(_notifications);

  // === ALERT DELIVERIES ===
  // Persistent record of fired alerts, separate from `notifications` (which
  // is the LIST OF CONFIGURED RULES). Backfilled from the server on join,
  // then updated live via notification_delivered pushes.
  List<NotificationItem> _alertDeliveries = [];
  List<NotificationItem> get alertDeliveries =>
      List.unmodifiable(_alertDeliveries);

  final Map<int, DateTime> _evolvingBuilds = {};
  Map<int, DateTime> get evolvingBuilds => Map.unmodifiable(_evolvingBuilds);

  // PHASE-AWARE PROGRESS (Phase 6r3): what STAGE the pipeline is in for each
  // updating build — 'generating' (an LLM evolve is running) vs 'publishing'
  // (an already-seen draft is shipping). Drives honest progress copy: a
  // publish must never re-dress as generation after the owner already saw
  // the result (the "snackbar after success" bug).
  final Map<int, String> _evolvePhases = {};
  String evolvePhaseFor(int buildId) => _evolvePhases[buildId] ?? 'generating';

  // STALL ESCAPE: an evolving marker whose clear signal was lost (dropped
  // push, socket blip mid-pipeline) used to spin forever, backstopped only by
  // the snackbar's fixed duration. Auto-expire markers instead — the snackbar
  // and grid timers key off the marker, so one expiry cleans up every widget.
  static const _evolveMarkerTtl = Duration(minutes: 4);
  final Map<int, Timer> _evolveExpiry = {};

  void _armEvolveExpiry(int buildId) {
    _evolveExpiry[buildId]?.cancel();
    _evolveExpiry[buildId] = Timer(_evolveMarkerTtl, () {
      debugPrint('UserChannel: evolving marker for $buildId expired (stall)');
      clearEvolving(buildId);
    });
  }

  void markEvolving(int buildId, {String phase = 'generating'}) {
    _evolvingBuilds[buildId] =
        DateTime.now(); // Record exactly when it started!
    _evolvePhases[buildId] = phase;
    _armEvolveExpiry(buildId);
    notifyListeners();
  }

  /// Server "build_updating" push — a pipeline STAGE started. Marks the
  /// build evolving so the grid + miniapp show the elapsed timer. Crucial for
  /// evolves this client never marked (another device, a server-run change).
  /// Only sets a start time if one isn't already tracked (a user-initiated
  /// evolve keeps its earlier, more accurate start) — but ALWAYS adopts the
  /// pushed phase, so a generating→publishing transition relabels in place.
  void _onBuildUpdating(dynamic message) {
    final raw = message.payload is Map ? message.payload['build_id'] : null;
    final id = raw is int ? raw : (raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}'));
    if (id == null) return;
    final phase = message.payload is Map
        ? message.payload['phase']?.toString()
        : null;
    final known = _evolvingBuilds.containsKey(id);
    if (!known) _evolvingBuilds[id] = DateTime.now();
    if (phase != null && phase.isNotEmpty) _evolvePhases[id] = phase;
    _armEvolveExpiry(id);
    if (!known || phase != null) notifyListeners();
  }

  /// Clear the "evolving" state for a build. Normally the server's
  /// build_complete push clears it, but if the evolve request itself fails to
  /// send (offline, rejected) we clear here so the UI doesn't spin forever.
  void clearEvolving(int buildId) {
    _evolvePhases.remove(buildId);
    _evolveExpiry.remove(buildId)?.cancel();
    if (_evolvingBuilds.remove(buildId) != null) notifyListeners();
  }

  /// Set when a build_complete push arrives. Consumers (HomeScreen) check
  /// this, optionally navigate, and call consumeCompletedBuild() to clear.
  int? _lastCompletedBuildId;

  /// Set when a build_question push arrives (generation paused to ask "who
  /// will use this app?"). Consumers (HomeScreen) show the one-tap chip sheet
  /// and call consumeQuestionedBuild() to clear. The question itself also
  /// lives on the build row (pendingQuestion), so an unanswered question
  /// survives restarts as the tile's "needs your answer" state.
  int? _lastQuestionedBuildId;

  // === TEMPLATES STATE ===
  List<AppTemplate> _templates = [];
  List<AppTemplate> get templates => List.unmodifiable(_templates);

  List<Map<String, dynamic>> _friendsApps = [];
  List<Map<String, dynamic>> get friendsApps => List.unmodifiable(_friendsApps);

  /// The home rail's events from people you know: upcoming events by
  /// friends (and mutuals who opened theirs up), soonest first.
  List<Map<String, dynamic>> _friendsEvents = [];
  List<Map<String, dynamic>> get friendsEvents => List.unmodifiable(_friendsEvents);

  /// MEMORIES-PLAN §5 — events you were AT and are no longer on, because a
  /// host removed you afterwards or you left. They are not in `builds` on
  /// purpose: that list is what you can act on, and these you cannot. They
  /// ride the archive wall beside the ones you still have.
  List<Map<String, dynamic>> _memories = [];
  List<Map<String, dynamic>> get memories => List.unmodifiable(_memories);

  /// "People you've met at events": co-attendance friend suggestions.
  List<Map<String, dynamic>> _suggestedPeople = [];
  List<Map<String, dynamic>> get suggestedPeople => List.unmodifiable(_suggestedPeople);

  // Friend activity feed: recent actions by others in your shared apps.
  List<Map<String, dynamic>> _activityFeed = [];
  List<Map<String, dynamic>> get activityFeed =>
      List.unmodifiable(_activityFeed);

  // === BADGE STATE ===
  //
  // _unreadCount: total unread alerts across all of this user's builds.
  //   Drives the red dot on the home screen's notifications icon.
  //
  // _unreadByBuild: per-build unread count.
  //   Drives the per-app badge in miniapp_screen and any future "alerts on
  //   this app" dot in the launcher's app tiles.
  //
  // Both increment on each notification_delivered push. Reset only when the
  // user explicitly opens the corresponding menu (markAllRead / markBuildRead).
  // We deliberately do NOT reset on receipt — a user who got an alert while
  // the app was backgrounded should still see the badge when they come back.
  int _unreadCount = 0;
  final Map<int, int> _unreadByBuild = {};

  int get unreadCount => _unreadCount;
  Map<int, int> get unreadByBuild => Map.unmodifiable(_unreadByBuild);

  int unreadForBuild(int buildId) => _unreadByBuild[buildId] ?? 0;
  StreamSubscription? _msgUnreadSub;
  StreamSubscription? _houseLookSub;
  final Map<int, int> _msgUnreadByBuild = {};
  int unreadMessagesForBuild(int buildId) => _msgUnreadByBuild[buildId] ?? 0;

  // ---- Direct messages (1:1) ----
  StreamSubscription? _newDmSub;
  final StreamController<Map<String, dynamic>> _dmController =
      StreamController<Map<String, dynamic>>.broadcast();
  // Live stream of incoming/echoed DM payloads; thread screens filter by peer.
  Stream<Map<String, dynamic>> get incomingDms => _dmController.stream;
  // Ids of direct messages that left this person's threads: taken back by
  // their sender, or reported by this person. Thread screens drop them.
  StreamSubscription? _dmDeletedSub;
  final StreamController<int> _dmDeletedController = StreamController<int>.broadcast();
  Stream<int> get deletedDms => _dmDeletedController.stream;
  // A direct message its sender corrected: the whole updated message. Thread
  // screens replace it in place.
  StreamSubscription? _dmEditedSub;
  final StreamController<Map<String, dynamic>> _dmEditedController =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get editedDms => _dmEditedController.stream;
  // A host corrected a message this person got: the in-app copy changes.
  StreamSubscription? _notificationEditedSub;
  // Per-peer unread DM counts, updated live as messages arrive.
  final Map<int, int> _dmUnread = {};
  int dmUnreadFrom(int userId) => _dmUnread[userId] ?? 0;
  // Total unread DMs across all peers — drives the Community button badge.
  // PERSON-MUTE: a thread from somebody you muted keeps its own count on the
  // thread; it never adds to a badge.
  int get dmUnreadTotal => _dmUnread.entries
      .where((e) => !_mutedIds.contains(e.key))
      .fold(0, (a, e) => a + e.value);

  // === PERSON-MUTE (Sep 18 2026) ===
  // The people this account muted: what they send still arrives, silently
  // (the server writes it read and pushes nothing – `Autogenesis.PersonMutes`).
  // Held here for the badges and the settings list.
  final Set<int> _mutedIds = {};
  List<Map<String, dynamic>> _mutedPeople = [];
  List<Map<String, dynamic>> get mutedPeople => List.unmodifiable(_mutedPeople);
  bool isMuted(int userId) => _mutedIds.contains(userId);

  void _setMutedPeople(Object? raw) {
    _mutedPeople = raw is List
        ? raw.whereType<Map>().map((m) => Map<String, dynamic>.from(_normalizeMap(m))).toList()
        : <Map<String, dynamic>>[];
    _mutedIds
      ..clear()
      ..addAll(_mutedPeople.map((m) => m['user_id']).whereType<int>());
  }

  Future<void> listMutedPeople() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_muted_people', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return;
      _setMutedPeople(_normalizeMap(reply.response)['people']);
      notifyListeners();
    } catch (e) {
      debugPrint('list_muted_people error: $e');
    }
  }

  /// Mute or unmute one person. Null on success, the server's words otherwise.
  Future<String?> setPersonMuted(int userId, bool muted) async {
    if (_channel == null || !_joined) return "You're offline – try again in a moment.";
    try {
      final reply = await _channel!
          .push('mute_person', {'user_id': userId, 'muted': muted})
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (!reply.isOk) return '${body['message'] ?? "Couldn't change that just now."}';
      _setMutedPeople(body['people']);
      notifyListeners();
      return null;
    } catch (e) {
      return "Couldn't change that just now.";
    }
  }

  UserChannelService({required SocketClient socketClient, required this.userId})
    : _socketClient = socketClient {
    _socketClient.addListener(_onSocketChange);
  }

  bool get isJoined => _joined;
  String? get lastError => _lastError;
  List<Build> get builds => List.unmodifiable(_builds);
  bool get isGenerating => _generating;
  String? get generatingError => _generatingError;
  int? get lastCompletedBuildId => _lastCompletedBuildId;
  int? get lastQuestionedBuildId => _lastQuestionedBuildId;
  List<Map<String, dynamic>> get receivedInvites =>
      List.unmodifiable(_receivedInvites);

  /// Received invites still awaiting a response — what badges and response
  /// UIs count. [receivedInvites] carries resolved ones too (timeline history).
  List<Map<String, dynamic>> get pendingReceivedInvites => List.unmodifiable(
        _receivedInvites.where((i) => i['status'] == 'pending').toList(),
      );
  List<Map<String, dynamic>> get sentInvites => List.unmodifiable(_sentInvites);
  int activityHintCount(int userId) => _activityHintsByUser[userId] ?? 0;
  // Total unseen activity hints across all community members — for the
  // Community button badge on the home screen.
  int get activityHintTotal =>
      _activityHintsByUser.values.fold(0, (a, b) => a + b);


  void markActivitySeen(int userId) {
    if (_activityHintsByUser.remove(userId) != null) notifyListeners();
  }

  bool get isReconnecting =>
      _rejoining || (!_socketClient.isConnected && _joinedEpoch != -1);

  void consumeQuestionedBuild() {
    _lastQuestionedBuildId = null;
  }

  void consumeCompletedBuild() {
    _lastCompletedBuildId = null;
  }


  // The gallery's ARTWORK, a second round-trip on purpose.
  //
  // Every offerable template ships hand-authored artwork and the gallery has
  // never drawn any of it. Splitting it from listTemplates keeps that payload
  // byte-identical for every existing caller and lets the names paint straight
  // away while the pictures fill in behind them.
  //
  // Silent on failure, like listTemplates: a card with no art is the card this
  // product has always shown, so there is nothing to tell anyone about.
  Future<void> listTemplateArt() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_template_art', {}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (!reply.isOk) return;
      final raw = (_normalizeMap(reply.response)['art'] as Map?) ?? {};
      if (raw.isEmpty) return;
      _templates = _templates.map((t) {
        final entry = raw[t.slug];
        if (entry is! Map) return t;
        return t.withArt(
          TemplateArt.fromJson(Map<String, dynamic>.from(entry)),
        );
      }).toList();
      notifyListeners();
    } catch (e) {
      debugPrint('list_template_art error: $e');
    }
  }

  // ══ ARCHIVE-PLAN §1: the archive wall ═════════════════════════════════════
  //
  // Artwork for PAST events, fetched when somebody opens the rail's past-events
  // fold and never before — the rail's own payload (`build_summary`)
  // deliberately carries no motif, because a picture on every row means
  // composing an SVG per row on every home load. This is the same trade the
  // template gallery makes: names now, pictures behind them.
  //
  // Painted SERVER-side, unlike a live event's motif, because a tile belongs to
  // the occasion rather than to this device's theme.
  final Map<int, Map<String, dynamic>> _archiveArt = {};
  final Set<int> _askedArchiveArt = {};

  /// One past event's tile: `card` (an SVG string), or `photo` (a URL), plus
  /// the occasion's own `accent` / `ink` / `surface`. Null until it arrives —
  /// and for an event with no artwork at all, which is a tile the wall still
  /// draws as its emoji on the event's own colours.
  Map<String, dynamic>? archiveArtFor(int buildId) => _archiveArt[buildId];

  /// WHAT DELETING THIS EVENT WOULD DESTROY, for the confirm dialog to say out
  /// loud. Owner-only server-side; null when there is nothing worth naming, in
  /// which case the generic warning is honest enough on its own.
  Future<String?> deletePreview(int buildId) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('delete_preview', {'build_id': buildId})
          .future
          .timeout(const Duration(seconds: 6));
      if (!reply.isOk) return null;
      final w = _normalizeMap(reply.response)['warning'];
      final text = w?.toString() ?? '';
      return text.isEmpty ? null : text;
    } catch (e) {
      debugPrint('delete_preview error: $e');
      return null;
    }
  }

  /// ONE MEMORY, off the wall, without opening the event.
  ///
  /// Not cached: a memory gains photos and people while it sits there, and a
  /// stale one is the whole point of the surface missed. The tile's picture is
  /// cached (it is composed artwork); this is the live read behind it.
  Future<Map<String, dynamic>?> archiveMemory(int buildId) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('archive_memory', {'id': buildId}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (!reply.isOk) return null;
      final raw = _normalizeMap(reply.response)['memory'];
      return raw is Map ? Map<String, dynamic>.from(_normalizeMap(raw)) : null;
    } catch (e) {
      debugPrint('archive_memory error: $e');
      return null;
    }
  }

  /// WHO IS THIS — the same card an event page draws, off an event.
  ///
  /// The build channel has the other door. This one's gate is the
  /// relationship rather than a roster: a friend, or somebody you have been at
  /// an event with. Null when they are neither, which the sheet renders as its
  /// own empty state rather than an error.
  Future<Map<String, dynamic>?> personCard(String memberKey) async {
    if (_channel == null || !_joined || memberKey.isEmpty) return null;
    try {
      final reply = await _channel!
          .push('person_card', {'member_key': memberKey})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('person_card error: $e');
      return null;
    }
  }

  /// THE ALBUM — every picture from every event, newest first.
  ///
  /// One page at a time. The server recomposes the merged list per request
  /// (there is no index to seek into), so paging is an offset and the reply
  /// carries `total` — which is what lets the surface say how many there are
  /// rather than "some".
  ///
  /// Deliberately NOT held on the service the way `archiveArtFor` is: the
  /// wall's artwork is cached by id because a tile is asked for again every
  /// time the grid paints, while this is one screen that fetches on the way in
  /// and would otherwise hold a person's whole camera roll in memory for the
  /// rest of the session.
  ///
  /// [buildId] narrows it to ONE memory (owner, Sep 29 2026): the memory
  /// tile's preview, swiped through without opening the event.
  Future<Map<String, dynamic>?> listAlbum({int? limit, int offset = 0, int? buildId}) async {
    if (_channel == null || !_joined) return null;
    try {
      final params = <String, dynamic>{'offset': offset};
      if (limit != null) params['limit'] = limit;
      if (buildId != null) params['build_id'] = buildId;
      final reply = await _channel!
          .push('list_album', params, const Duration(seconds: 25))
          .future
          .timeout(const Duration(seconds: 25));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('list_album error: $e');
      return null;
    }
  }

  /// A LIKE ON ONE PHOTOGRAPH — MEMORIES-PLAN §2.
  ///
  /// Returns the picture's count as the SERVER has it, so the view reconciles
  /// its optimistic toggle against the truth rather than counting for itself:
  /// somebody else may have liked the same picture while this one sat open.
  /// Null when the call failed, which is the view's cue to put the heart back.
  Future<Map<String, dynamic>?> memoryLike(
    int buildId,
    String mediaRef, {
    required bool liked,
  }) async {
    if (_channel == null || !_joined) return null;
    if (mediaRef.isEmpty) return null;
    try {
      final reply = await _channel!
          .push(liked ? 'memory_like' : 'memory_unlike',
              {'id': buildId, 'media': mediaRef})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('memory_like error: $e');
      return null;
    }
  }

  /// HIDE FROM MY MEMORIES (owner, Sep 25 2026). What this session changed,
  /// laid over the builds list's own `memory_hidden` until the next list.
  final Map<int, bool> _memoryHiddenNow = {};

  /// Is this past event hidden from this viewer's own memories?
  bool isMemoryHidden(Build b) => _memoryRemovedNow.contains(b.id) || (_memoryHiddenNow[b.id] ?? b.memoryHidden);

  /// REMOVE FOR GOOD (owner, Sep 27 2026): the ones removed this session,
  /// laid over the builds list's own `memory_removed`.
  final Set<int> _memoryRemovedNow = {};

  /// Removed for good – hidden, and off the Hidden memories page too.
  bool isMemoryRemoved(Build b) => _memoryRemovedNow.contains(b.id) || b.memoryRemoved;

  /// The past events this viewer hid from their own memories, newest first –
  /// what profile settings lists (owner, Sep 25 2026: hidden memories live
  /// there, not in the gallery). The gallery's own rows and rule: the builds
  /// plus the memory-only events this person is no longer on, whatever
  /// `Build.inMemories` admits.
  List<Build> hiddenMemories() {
    final pages = builds.where((b) => !b.failed).toList();
    final have = pages.map((b) => b.id).toSet();
    for (final card in _memories) {
      try {
        final b = Build.fromJson(card);
        if (!have.contains(b.id)) pages.add(b);
      } catch (e) {
        debugPrint('memory build parse error: $e');
      }
    }
    final hidden = pages
        .where((b) => !b.isGenerating && b.inMemories() && isMemoryHidden(b) && !isMemoryRemoved(b))
        .toList();
    hidden.sort((a, b) => b.pastDay.compareTo(a.pastDay));
    return hidden;
  }

  /// Hide one past event from this viewer's own memories gallery, or bring it
  /// back. Null on success, else a line to show.
  Future<String?> setMemoryHidden(int buildId, bool hidden) async {
    if (_channel == null || !_joined) return "You're not connected.";
    final before = _memoryHiddenNow[buildId];
    _memoryHiddenNow[buildId] = hidden;
    notifyListeners();
    try {
      final reply = await _channel!
          .push('memory_hide', {'id': buildId, 'hidden': hidden})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final msg = _normalizeMap(reply.response)['message']?.toString();
      throw Exception(msg ?? "Couldn't change that just now.");
    } catch (e) {
      if (before == null) {
        _memoryHiddenNow.remove(buildId);
      } else {
        _memoryHiddenNow[buildId] = before;
      }
      notifyListeners();
      debugPrint('memory_hide error: $e');
      return "Couldn't change that just now.";
    }
  }

  /// Remove one hidden memory for good (the Hidden memories page's second
  /// act): it never comes back, and the event stops reaching this person.
  /// Null on success, else a line to show.
  Future<String?> removeMemoryForGood(int buildId) async {
    if (_channel == null || !_joined) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('memory_remove', {'id': buildId})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't change that just now.";
      }
      _memoryRemovedNow.add(buildId);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('memory_remove error: $e');
      return "Couldn't change that just now.";
    }
  }

  /// THE HOST'S PIN — the first link of the memories cover precedence
  /// (MEMORIES-PLAN §4). An empty ref unpins, which restores the automatic
  /// order. Returns the pin the server ended up with, or null on failure.
  ///
  /// The tile art is cached by id, so a successful pin drops this event's
  /// cached picture: the next time the wall draws it, it asks again and gets
  /// the face the host just chose.
  Future<String?> memoryPin(int buildId, String mediaRef) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('memory_pin', {'id': buildId, 'media': mediaRef})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      _archiveArt.remove(buildId);
      _askedArchiveArt.remove(buildId);
      notifyListeners();
      return _normalizeMap(reply.response)['pin']?.toString() ?? '';
    } catch (e) {
      debugPrint('memory_pin error: $e');
      return null;
    }
  }

  /// PUBLIC-MEMORIES-PLAN — every event in this person's memory gallery, with
  /// the host's answer (`public`), their own (`shown`), whether they host it
  /// and whether their photos are in its public memory. Null on a failed read.
  // ── TEAMS-PLAN §2 ────────────────────────────────────────────────────────
  //
  // The person's own settings are a HostScope (the team's are a TeamScope,
  // speaking through [hostPush] with its id); and the teams themselves.

  @override
  int? get teamId => null;

  @override
  Map<String, dynamic> get brand => myProfile?.brand ?? const {};

  @override
  List<String> get brandColors => myProfile?.brandColors ?? const [];

  @override
  Future<void> saveBrand(Map<String, dynamic> next) async {
    await updateProfile({'brand': next});
  }

  @override
  Future<void> refreshBrand() async {
    await getMyProfile();
  }

  /// Push [event] and hand back the reply's body, or throw the server's
  /// words. What a team's settings speak through.
  Future<Map<String, dynamic>> hostPush(String event, Map<String, dynamic> payload) async {
    if (_channel == null || !_joined) throw Exception("You're offline – try again in a moment.");
    final reply = await _channel!.push(event, payload, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
    final body = Map<String, dynamic>.from(_normalizeMap(reply.response));
    if (!reply.isOk) throw Exception('${body['message'] ?? "Couldn't do that just now – try again."}');
    return body;
  }

  /// The teams this person is on or invited to (Profile settings' rows, the
  /// create sheet's "Host as", Event settings' "Hosted by").
  List<TeamSummary> get teams => myProfile?.teams ?? const [];

  /// The teams this person may host as (on them, not only invited).
  List<TeamSummary> get hostingTeams => [for (final t in teams) if (t.active) t];

  static const _hostAsKey = 'mimi_host_as_team';

  /// "Host as" – the create sheet's last pick (a team id, or null for
  /// yourself), kept on this device. A team this person is no longer on
  /// reads as yourself.
  Future<int?> rememberedHostAs() async {
    try {
      final id = (await SharedPreferences.getInstance()).getInt(_hostAsKey);
      return hostingTeams.any((t) => t.id == id) ? id : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> rememberHostAs(int? teamId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (teamId == null) {
        await prefs.remove(_hostAsKey);
      } else {
        await prefs.setInt(_hostAsKey, teamId);
      }
    } catch (_) {}
  }

  /// Read the teams again (on them, or invited) – Alerts' invitations.
  Future<void> refreshTeams() => _tracked('teams', () async {
        try {
          await teamCall('teams', const {});
          _markLoaded('teams');
        } catch (_) {}
      }());

  /// Any team call whose reply carries `teams` keeps the profile's list true.
  Future<Map<String, dynamic>> teamCall(String event, Map<String, dynamic> payload) async {
    final body = await hostPush(event, payload);
    final list = body['teams'];
    final p = myProfile;
    if (list is List && p != null) {
      _myProfile = p.copyWith(teams: [for (final t in list) if (t is Map) TeamSummary.fromJson(Map<String, dynamic>.from(t))]);
      notifyListeners();
    }
    return body;
  }

  /// PUBLIC-PAGE-PLAN: the signed-in person's public page –
  /// `{has_page, handle, url, embed_code, embed_preview, events}`, or null.
  Future<Map<String, dynamic>?> publicPage() async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('public_page', {}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('public_page error: $e');
      return null;
    }
  }

  /// PUBLIC-PAGE-PLAN part 2: change the public page – any of `theme`
  /// (partial, or 'mimi'), `look_id`, `words`, `layout`, `pins`, `pin`.
  /// Answers the whole page as [publicPage] does; throws the server's words
  /// on a refusal ("Keep that one to 24 characters.").
  Future<Map<String, dynamic>> setPublicPage(Map<String, dynamic> params) async {
    if (_channel == null || !_joined) throw Exception("You're offline – try again in a moment.");
    final reply = await _channel!
        .push('set_public_page', params, const Duration(seconds: 15))
        .future
        .timeout(const Duration(seconds: 15));
    final body = Map<String, dynamic>.from(_normalizeMap(reply.response));
    if (!reply.isOk) throw Exception('${body['message'] ?? "Couldn't change that just now."}');
    return body;
  }

  Future<List<Map<String, dynamic>>?> profileMemories() async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('profile_memories', {}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return _memoryRows(_normalizeMap(reply.response)['memories']);
    } catch (e) {
      debugPrint('profile_memories error: $e');
      return null;
    }
  }

  /// One memory on or off this person's profile ([shown]) – from the
  /// memories gallery or their own card ([door], `gallery` | `profile`, for
  /// telemetry). Answers the whole list again, as the server now has it;
  /// throws the server's words on a refusal ("The host keeps this one
  /// private.").
  Future<List<Map<String, dynamic>>> setProfileMemory(int buildId,
      {bool? shown, String? door}) async {
    if (_channel == null || !_joined) throw Exception("You're offline – try again in a moment.");
    final params = <String, dynamic>{'id': buildId};
    if (shown != null) params['shown'] = shown;
    if (door != null) params['door'] = door;
    final reply = await _channel!
        .push('set_profile_memory', params)
        .future
        .timeout(const Duration(seconds: 10));
    final body = _normalizeMap(reply.response);
    if (!reply.isOk) {
      throw Exception('${body['message'] ?? "Couldn't change that just now."}');
    }
    return _memoryRows(body['memories']);
  }

  /// A PUBLIC memory, for somebody who was not there – off a profile
  /// (`door: profile`) or a friend's alert (`door: alert`). The same payload
  /// `archiveMemory` returns, narrowed by the server: no names, only photos
  /// their owners made public. Null when it is not shared any more.
  Future<Map<String, dynamic>?> publicMemory(int buildId, {String door = 'profile'}) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('public_memory', {'id': buildId, 'door': door}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (!reply.isOk) return null;
      final raw = _normalizeMap(reply.response)['memory'];
      return raw is Map ? Map<String, dynamic>.from(_normalizeMap(raw)) : null;
    } catch (e) {
      debugPrint('public_memory error: $e');
      return null;
    }
  }

  List<Map<String, dynamic>> _memoryRows(Object? raw) => raw is List
      ? raw.whereType<Map>().map((m) => Map<String, dynamic>.from(_normalizeMap(m))).toList()
      : <Map<String, dynamic>>[];

  /// What to fetch to keep one picture or clip from the memory or the album:
  /// `{url}` or `{pending: true}` for a clip still being made, or null.
  Future<Map<String, dynamic>?> mediaDownloadUrl(String url) async {
    if (_channel == null || !_joined || url.isEmpty) return null;
    try {
      final reply = await _channel!
          .push('media_download_url', {'url': url}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('media_download_url error: $e');
      return null;
    }
  }

  /// A browser's one-file download of one event's photos and videos.
  Future<String?> memoryZipUrl(int buildId) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('memory_zip_url', {'id': buildId})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response)['url']?.toString();
    } catch (e) {
      debugPrint('memory_zip_url error: $e');
      return null;
    }
  }

  /// Ask again for ONE event's tile, keeping the old one on screen until the
  /// new one lands. The cache below never expires on its own, so a photo added
  /// on the page (which now wins the tile server-side) never reached the wall —
  /// the tile had been asked for before the photo existed. Called on the way
  /// back out of an event, which is where a face can have changed.
  Future<void> refreshArchiveArt(int buildId) {
    _askedArchiveArt.remove(buildId);
    return listArchiveArt([buildId]);
  }

  /// DROP ONE EVENT'S CACHED TILE, without asking again yet — for a host who
  /// just approved, kept hidden or took back a photograph. The tile wears only
  /// approved pictures, so its face may be the one that was just hidden, and
  /// this cache never expires on its own. The next draw asks afresh.
  ///
  /// This device only: other people's walls refresh their tile the next time
  /// they back out of the event (`refreshArchiveArt`) or reopen the app.
  void forgetArchiveArt(int buildId) {
    _askedArchiveArt.remove(buildId);
    if (_archiveArt.remove(buildId) != null) notifyListeners();
  }

  /// Ask for the tiles of the ids the wall is showing. Ids already asked for
  /// are skipped, so re-opening the fold costs nothing; a failed request is
  /// forgotten so the next open retries it.
  Future<void> listArchiveArt(List<int> ids) async {
    if (_channel == null || !_joined) return;
    final want = ids.where((id) => !_askedArchiveArt.contains(id)).toList();
    if (want.isEmpty) return;
    _askedArchiveArt.addAll(want);
    try {
      final reply = await _channel!
          .push('list_archive_art', {'ids': want}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (!reply.isOk) {
        _askedArchiveArt.removeAll(want);
        return;
      }
      final raw = (_normalizeMap(reply.response)['art'] as Map?) ?? {};
      if (raw.isEmpty) return;
      raw.forEach((k, v) {
        final id = int.tryParse('$k');
        if (id != null && v is Map) {
          _archiveArt[id] = Map<String, dynamic>.from(_normalizeMap(v));
        }
      });
      notifyListeners();
    } catch (e) {
      _askedArchiveArt.removeAll(want);
      debugPrint('list_archive_art error: $e');
    }
  }

  Future<void> listTemplates() async {
    if (_channel == null || !_joined) return;
    final push = _channel!.push('list_templates', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['templates'] as List? ?? [];
      _templates = raw
          .map((t) => AppTemplate.fromJson(Map<String, dynamic>.from(t as Map)))
          .toList();
      notifyListeners();
    }
  }

  /// Clone a template into a new private build owned by the current user.
  /// Returns the new Build on success. After this resolves, _builds is also
  /// refreshed via the server reply, so the new build appears in "Your Apps"
  /// immediately.
  // Read-only preview: fetch {ast, state, title, icon} so the launcher can
  // render a miniapp without adding it (no build created, no membership).
  Future<Map<String, dynamic>> previewTemplate(String slug) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final reply = await _channel!.push('preview_template', {
      'slug': slug,
    }).future;
    if (reply.isOk) return _normalizeMap(reply.response);
    throw Exception('Could not load preview');
  }

  /// THE GALLERY LANE'S CREATE. The declarations are the same ones the create
  /// sheet sends, under the same keys, through the same server whitelist — the
  /// details step after "Use this template" is where the host answers them.
  /// Every one is optional: a skipped step pushes the slug alone, which is
  /// byte-identical to every clone this method made before it existed.
  Future<Build> cloneTemplate(
    String slug, {
    String? title,
    Map<String, dynamic>? timeShape,
    String? audience,
    Map<String, dynamic>? details,
    List<String> cohostEmails = const [],
    bool? placeVote,
    // Which way in, for the funnel: "gallery" (Use this template) or
    // "occasion" (a rail suggestion).
    String? door,
    // TEAMS-PLAN §2: "Host as" – a team, else the remembered pick.
    int? teamId,
  }) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final payload = <String, dynamic>{'slug': slug};
    if (door != null) payload['door'] = door;
    final hostAs = teamId ?? await rememberedHostAs();
    if (hostAs != null) payload['team_id'] = hostAs;
    // The name is clone-only: the prompt lane's title comes back from
    // generation, so it is not one of the declared facts both doors share.
    if (title != null && title.isNotEmpty) payload['title'] = title;
    if (timeShape != null) payload['time_shape'] = timeShape;
    if (audience != null) payload['audience'] = audience;
    if (details != null && details.isNotEmpty) payload['details'] = details;
    if (cohostEmails.isNotEmpty) payload['cohost_emails'] = cohostEmails;
    // GROUP-PICKS: the platform inserts the place vote itself, so a clone can
    // take one as well as a generated page — it is no longer a generation hint.
    if (placeVote != null) payload['place_vote'] = placeVote;

    return _createFromPage('clone_template_to_build', payload);
  }

  Future<Build> createBlankEvent(String title) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    return _createFromPage('create_blank_event', {
      'title': title,
      'team_id': ?await rememberedHostAs(),
    });
  }

  Future<Build> _createFromPage(String operation, Map<String, dynamic> payload) async {
    final push = _channel!.push(operation, payload);
    final reply = await push.future;

    if (reply.isOk) {
      final body = reply.response as Map;
      final rawBuilds = body['builds'] as List? ?? [];
      _builds = rawBuilds
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();

      return Build.fromJson(Map<String, dynamic>.from(body['build'] as Map));
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Could not create the event.');
    }
  }

  /// ADD PAST EVENT (PAST-PLAN §1) — record something that already happened.
  ///
  /// Deliberately NOT `cloneTemplate` with a slug: which page a record is, is
  /// the SERVER's decision (`Templates.record_slug/0`), so this door sends the
  /// host's facts and never names an exemplar. The reply is the same
  /// {build, builds} pair every create door returns, so the rail has the event
  /// on its first paint rather than after a push.
  ///
  /// There is no wait screen on this lane because there is nothing to wait
  /// for: no model call, and the artwork is a bank pick the server makes
  /// before it replies.
  Future<Build> createPastEvent({
    String? title,
    required Map<String, dynamic> timeShape,
    String? audience,
    Map<String, dynamic>? details,
    List<String> cohostEmails = const [],
    int? teamId,
  }) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final payload = <String, dynamic>{'time_shape': timeShape};
    final hostAs = teamId ?? await rememberedHostAs();
    if (hostAs != null) payload['team_id'] = hostAs;
    if (title != null && title.isNotEmpty) payload['title'] = title;
    if (audience != null) payload['audience'] = audience;
    if (details != null && details.isNotEmpty) payload['details'] = details;
    if (cohostEmails.isNotEmpty) payload['cohost_emails'] = cohostEmails;

    final push = _channel!.push('create_past_event', payload);
    final reply = await push.future;

    if (reply.isOk) {
      final body = reply.response as Map;
      final rawBuilds = body['builds'] as List? ?? [];
      _builds = rawBuilds
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();

      return Build.fromJson(Map<String, dynamic>.from(body['build'] as Map));
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Could not add the past event');
    }
  }

  /// Returns how many people came by the link when this switch made the event
  /// invite-only (0 otherwise): the server stops letting them in until the
  /// host keeps them, so the caller asks.
  ///
  /// TEAMS-PLAN §1: [domain] names which of the host's domains the 'domain'
  /// rung ("Anyone at lincoln.edu") opens to; left out, the event keeps the
  /// one it has.
  Future<int> setVisibility(int buildId, String visibility, {String? domain}) async {
    if (!_joined) return 0;
    final push = _channel!.push('set_visibility', {
      'build_id': buildId,
      'visibility': visibility,
      if (domain != null && domain.isNotEmpty) 'domain': domain,
    });
    final reply = await push.future;
    if (reply.isOk) {
      final body = reply.response as Map;
      final raw = body['builds'] as List?;
      if (raw != null) {
        _builds = raw
            .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
            .toList();
      }
      notifyListeners();
      final n = body['link_participants'];
      return n is int ? n : 0;
    } else {
      final r = _normalizeMap(reply.response);
      // Distinguish the needs_username gate so the UI can intercept it.
      if (r['code'] == 'needs_username') {
        throw NeedsUsernameException(
          r['message']?.toString() ?? 'Set a username to continue.',
        );
      }
      throw Exception(
        r['message']?.toString() ?? 'Failed to change visibility',
      );
    }
  }


  /// REQUEST TO JOIN (Phase 6r2): ask an app's owner to invite you. The
  /// server notifies the owner (rate-capped) and always replies ok, so this
  /// never leaks whether the request landed.
  final StreamController<int> _joinedBuilds = StreamController<int>.broadcast();

  /// The events this account has just landed on (`build_joined`), by id.
  Stream<int> get joinedBuilds => _joinedBuilds.stream;

  Future<void> requestJoin(int buildId) async {
    if (!_joined) throw Exception('Not connected');
    final push = _channel!.push('request_join', {'build_id': buildId});
    await push.future;
  }

  /// Inline approve/decline on a join-request alert (Phase 6r2). The server
  /// re-derives requester/build from the delivery itself; on success the
  /// local copy is stamped handled so the buttons settle instantly.
  Future<String> respondJoinRequest(int deliveryId, bool approve) async {
    if (!_joined) throw Exception('Not connected');
    final push = _channel!.push('respond_join_request', {
      'delivery_id': deliveryId,
      'approve': approve,
    });
    final reply = await push.future;
    if (!reply.isOk) {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Could not update');
    }
    final handled =
        _normalizeMap(reply.response)['handled']?.toString() ??
        (approve ? 'approved' : 'declined');

    final idx = _alertDeliveries.indexWhere((n) => n.id == deliveryId);
    if (idx != -1) {
      final o = _alertDeliveries[idx];
      // FIELD BY FIELD, so every field has to be listed — and one that is
      // NOT listed is dropped silently, with no error anywhere. `buildTitle`
      // is here for that reason: without it, handling a join request would
      // erase the event's name from its own row and the chip would vanish
      // the moment you acted on it.
      _alertDeliveries[idx] = NotificationItem(
        id: o.id,
        ruleId: o.ruleId,
        buildId: o.buildId,
        buildTitle: o.buildTitle,
        topic: o.topic,
        message: o.message,
        data: {...o.data, 'handled': handled},
        insertedAt: o.insertedAt,
        readAt: o.readAt,
      );
      notifyListeners();
      // Settle the unread badge too — acting on it is reading it (the
      // server already stamped read_at; this syncs the local counters).
      await markNotificationRead(deliveryId);
    } else {
      notifyListeners();
    }
    return handled;
  }


  // ====================================================================
  // RECONNECTION
  // ====================================================================

  bool _disposed = false;

  void _onSocketChange() {
    if (_disposed) return; // dead instance, ignore

    if (_socketClient.isConnected &&
        _socketClient.connectionEpoch > _joinedEpoch &&
        _joinedEpoch != -1 &&
        !_rejoining) {
      debugPrint(
        'UserChannel: socket reconnected (epoch ${_socketClient.connectionEpoch}), re-joining',
      );
      _rejoin();
    } else {
      notifyListeners();
    }
  }

  Future<void> _rejoin() async {
    // phoenix_socket 0.8.0 auto-rejoins the channel itself via its internal
    // _rejoinTimer. We must NOT call channel.join() again — that trips
    // assert(!_joinedOnce). We only refresh application-level state that the
    // library doesn't know to reload.
    _rejoining = true;
    notifyListeners();

    // Give the library a beat to finish its own channel rejoin.
    await Future.delayed(const Duration(milliseconds: 500));

    try {
      _joinedEpoch = _socketClient.connectionEpoch; // mark this epoch handled
      await listBuilds();
      await listInvites();
      await listNotificationRules(); //  Refresh alert RULES on reconnect
      // Also reconcile the unread BADGE from server truth — a notification that
      // fired while we were disconnected (deferred/scheduled alerts arrive
      // minutes later, often while backgrounded) would otherwise be missed by
      // the fire-and-forget live push and leave the badge stale until opened.
      unawaited(_backfillNotifications());
      // The People overlay's lists are not re-read here for the
      // same reason they are not read at launch (see _doJoin): hidden, or
      // read by their own surface when it opens. The activity feed IS, since
      // a mounted alerts pane will not mount again to catch up.
      unawaited(listFriendsEvents());
      unawaited(listMemories());
      unawaited(listActivityFeed());
      await listFriends();
      await listFriendRequests();
      await listDmUnread();
      await listMutedPeople();
      await listTemplates();
      unawaited(_reportLocation());
      debugPrint('UserChannel: state refreshed after reconnect');
    } catch (e) {
      debugPrint('UserChannel: post-reconnect refresh failed: $e');
      _lastError = 'Reconnection refresh failed: $e';
    } finally {
      _rejoining = false;
      notifyListeners();
    }
  }

  Future<void> markBuildChatRead(int buildId) async {
    // Optimistic local clear so the badge disappears immediately.
    if (_msgUnreadByBuild.remove(buildId) != null) notifyListeners();

    final ch = _channel;
    if (ch == null) return;
    try {
      await ch
          .push('mark_build_chat_read', {'build_id': buildId})
          .future
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Non-fatal: the server may still mark it on the next open. The live
      // push will reconcile the true count if this failed.
    }
  }

  // ====================================================================
  // JOIN
  // ====================================================================

  Future<void> join() async {
    if (_joined) return;
    if (!_socketClient.isConnected) {
      await _socketClient.waitUntilConnected();
    }
    await _doJoin();
  }

  Future<void> _doJoin() async {
    final topic = 'user:$userId';
    // The device's own locale, which the BUILD channel has sent since Phase 2
    // and this one never did — so every caller facet derived on this socket
    // fell back to a stored preference almost nobody sets. It is what tells a
    // new event whose money it is in.
    _channel = _socketClient.channel(topic, DeviceLocale.joinFields());

    // Intake names the app seconds into a build; this is the push that carries
    // that name to the launcher so a generating tile stops being anonymous.
    _buildLabeledSub = _channel!.messages
        .where((m) => m.event.value == 'build_labeled')
        .listen(_onBuildLabeled);
    // Generation paused on the subject-model question — show the chip sheet.
    _buildQuestionSub = _channel!.messages
        .where((m) => m.event.value == 'build_question')
        .listen(_onBuildQuestion);
    // The event's ARTWORK landed, which is a different moment from the page
    // landing and usually an earlier one — the motif is one cheap model call
    // and generation is many. The wait screen's second beat.
    _buildArtworkSub = _channel!.messages
        .where((m) => m.event.value == 'build_artwork')
        .listen(_onBuildArtwork);
    _buildCompleteSub = _channel!.messages
        .where((m) => m.event.value == 'build_complete')
        .listen(_onBuildComplete);
    _buildFailedSub = _channel!.messages
        .where((m) => m.event.value == 'build_failed')
        .listen(_onBuildFailed);
    _evolutionCompleteSub = _channel!.messages
        .where((m) => m.event.value == 'evolution_complete')
        .listen(_onEvolutionComplete);
    _buildUpdatingSub = _channel!.messages
        .where((m) => m.event.value == 'build_updating')
        .listen(_onBuildUpdating);
    _evolutionFailedSub = _channel!.messages
        .where((m) => m.event.value == 'evolution_failed')
        .listen(_onEvolutionFailed);
    _newInviteSub = _channel!.messages
        .where((m) => m.event.value == 'new_invite')
        .listen(_onNewInvite);
    // This account just joined an event by acting on it (RSVP, chat, a
    // vote): the rail re-lists so the row appears (and a friend's "From
    // <name>" row becomes an ordinary joined one) without a refresh.
    _buildJoinedSub = _channel!.messages
        .where((m) =>
            m.event.value == 'build_joined' || m.event.value == 'rail_changed')
        .listen((m) {
      unawaited(listBuilds());
      unawaited(listFriendsEvents());
      // A host let this account in: a screen waiting at that event's door
      // opens it (walk, Journey 67).
      final b = m.event.value == 'build_joined' && m.payload is Map ? m.payload['build'] : null;
      final id = b is Map ? int.tryParse('${b['id']}') : null;
      if (id != null) _joinedBuilds.add(id);
    });
    _friendRequestReceivedSub = _channel!.messages
        .where((m) => m.event.value == 'friend_request_received')
        .listen(_onFriendRequestReceived);
    _friendRequestAcceptedSub = _channel!.messages
        .where((m) => m.event.value == 'friend_request_accepted')
        .listen(_onFriendRequestAccepted);
    _friendRemovedSub = _channel!.messages
        .where((m) => m.event.value == 'friend_removed')
        .listen(_onFriendRemoved);

    // Live activity feed: new events prepend, reaction changes update in place.
    _activityEventSub = _channel!.messages
        .where((m) => m.event.value == 'activity_event')
        .listen(_onActivityEvent);
    _activityReactionSub = _channel!.messages
        .where((m) => m.event.value == 'activity_reaction')
        .listen(_onActivityReaction);

    // Listen for live background trigger alerts!
    _notificationDeliveredSub = _channel!.messages
        .where((m) => m.event.value == 'notification_delivered')
        .listen(_onNotificationDelivered);

    _msgUnreadSub = _channel!.messages
        .where((m) => m.event.value == 'build_message_unread')
        .listen(_onBuildMessageUnread);

    // DARK MODE, set on another of this account's devices
    // (HOUSE-PALETTE-PLAN): it is the account's, so this device follows.
    _houseLookSub = _channel!.messages
        .where((m) => m.event.value == 'house_look')
        .listen((m) {
      final on = _normalizeMap(m.payload)['dark_mode'];
      if (on is bool && _myProfile != null && _myProfile!.darkMode != on) {
        _myProfile = _myProfile!.copyWith(darkMode: on);
        notifyListeners();
      }
    });

    _newDmSub = _channel!.messages
        .where((m) => m.event.value == 'new_dm')
        .listen(_onNewDm);
    _dmDeletedSub = _channel!.messages
        .where((m) => m.event.value == 'dm_deleted')
        .listen((m) {
      final id = _normalizeMap(m.payload)['id'];
      if (id is num && !_dmDeletedController.isClosed) _dmDeletedController.add(id.toInt());
    });
    _dmEditedSub = _channel!.messages
        .where((m) => m.event.value == 'dm_edited')
        .listen((m) {
      if (!_dmEditedController.isClosed) _dmEditedController.add(_normalizeMap(m.payload));
    });
    _notificationEditedSub = _channel!.messages
        .where((m) => m.event.value == 'notification_edited')
        .listen((m) => _onNotificationEdited(_normalizeMap(m.payload)));

    final push = _channel!.join();
    final reply = await push.future;

    if (reply.isOk) {
      _joined = true;
      _lastError = null;
      _joinedEpoch = _socketClient.connectionEpoch;
      active = this;
      // Funnel transport: batched client events ride this channel (never a
      // separate connection, never one push per screen). Anything queued
      // before join (app_open at launch) flushes on attach.
      FunnelClient.instance.attach((events) {
        final ch = _channel;
        if (ch != null && _joined) ch.push('track_events', {'events': events});
      });
      notifyListeners();
      await listBuilds();
      await listInvites();
      await listNotificationRules(); // Fetch alerts on initial join
      // NOT FETCHED AT LAUNCH, deliberately:
      //   • listFriendsApps / listSuggestedPeople — only the People overlay
      //     draws them, and FriendsSection reads both when it opens.
      //   • listActivityFeed — read by the two surfaces that draw it
      //     (FriendsSection, the alerts timeline) when they mount.
      // Launch used to spend ten-plus queries on lists nobody could see.
      unawaited(listFriendsEvents());
      unawaited(listMemories());
      await getMyProfile();
      await listFriends();
      await listFriendRequests();
      await listDmUnread();
      await listMutedPeople();
      await listTemplates();
      await listBuildChatUnread(); // current message-unread counts for badges
      unawaited(_absorbGuestIdentity());
      unawaited(_reportLocation());
      unawaited(_backfillNotifications());
    } else {
      _lastError = 'Failed to join user channel: ${reply.response}';
      notifyListeners();
      throw Exception(_lastError);
    }
  }

  /// ONE PERSON, ONE IDENTITY (IDENTITY-PLAN §4) — the same-device merge.
  ///
  /// Most people arrive as a guest: answering an RSVP takes a name and an
  /// email and never an account. Everything they do lands against a
  /// server-signed "guest:<uuid>" this device is holding, and when they later
  /// sign up none of it follows them — not the events, not their RSVPs, not
  /// their photos.
  ///
  /// Handing that token back IS the proof: it is server-signed, so verifying
  /// it is the whole check. Deliberately not an email match — a guest's email
  /// is self-typed and unverified, so trusting it would let somebody type a
  /// stranger's address into an RSVP and be handed that stranger's history.
  ///
  /// Runs once per device: a successful reply retires the token on the server,
  /// so the local copy comes off with it.
  Future<void> _absorbGuestIdentity() async {
    final ch = _channel;
    if (ch == null || !_joined) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('guest_token') ?? '';
      if (token.isEmpty) return;

      final absorbPush = ch.push('absorb_guest', {'guest_token': token});
      final absorbReply = await absorbPush.future;
      if (!absorbReply.isOk) return;

      await prefs.remove('guest_token');

      // WALK 2026-10-09 F04: the merge gives a nameless account the name the
      // guest gave the event – read it back, or the app asks for it again.
      if (myProfile?.hasDisplayName == false) await getMyProfile();

      final moved = _normalizeMap(absorbReply.response)['builds'];
      final count = moved is int ? moved : int.tryParse('$moved') ?? 0;
      if (count > 0) {
        // The events they went to as a guest are on their rail now.
        await listBuilds();
        notifyListeners();
      }
    } catch (_) {
      // Best-effort: anything unexpected leaves the token where it was, and
      // the next open tries again.
    }
  }

  Future<void> _reportLocation() async {
    if (_channel == null || !_joined) return;

    final coords = await LocationService.getCurrentCoords();

    final payload = coords != null
        ? {'lat': coords.lat, 'lon': coords.lon}
        : {'unavailable': true};

    try {
      _channel!.push('report_location', payload);
    } catch (_) {
      // Server unavailable — we'll re-report on next reconnect.
    }
  }

  void _onBuildMessageUnread(dynamic message) {
    try {
      final body = _normalizeMap(message.payload);
      final id = (body['build_id'] as num?)?.toInt();
      final unread = (body['unread'] as num?)?.toInt() ?? 0;
      if (id == null) return;
      if (unread > 0) {
        _msgUnreadByBuild[id] = unread;
      } else {
        _msgUnreadByBuild.remove(id);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('_onBuildMessageUnread error: $e');
    }
  }

  Future<void> listBuildChatUnread() async {
    final ch = _channel;
    if (ch == null) return;
    try {
      final reply = await ch
          .push('list_build_chat_unread', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (!reply.isOk) return;
      final body = _normalizeMap(reply.response);
      final counts = (body['counts'] as Map?) ?? const {};
      _msgUnreadByBuild.clear();
      counts.forEach((k, v) {
        final id = int.tryParse(k.toString());
        final n = (v as num?)?.toInt() ?? 0;
        if (id != null && n > 0) _msgUnreadByBuild[id] = n;
      });
      notifyListeners();
    } catch (e) {
      debugPrint('list_build_chat_unread error: $e');
    }
  }

  // ====================================================================
  // BUILD OPERATIONS
  // ====================================================================

  Future<void> listBuilds() async {
    if (_channel == null || !_joined) {
      throw StateError('UserChannelService not joined');
    }

    final push = _channel!.push('list_builds', {});
    final reply = await push.future;

    if (reply.isOk) {
      _absorbBuildList((reply.response as Map)['builds'] as List);
      notifyListeners();
    } else {
      _lastError = 'Failed to list builds: ${reply.response}';
      notifyListeners();
    }
  }

  /// The home list as `list_builds` sends it, read in one place for
  /// [listBuilds] and the contract test (test/contract_fixtures_test.dart).
  void _absorbBuildList(List raw) {
    _absorbCards(raw);
    _builds = raw
        .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
        .toList();
    _hasBuildList = true;
  }

  @visibleForTesting
  void absorbBuildListForTest(Map<String, dynamic> reply) => _absorbBuildList(reply['builds'] as List);

  // ====================================================================
  // OCCASIONS — COLD-START-PLAN §1
  // ====================================================================
  // A SEPARATE CALL FROM listBuilds ON PURPOSE. The server's first read for a
  // person may have to reach the holidays provider, and listBuilds is on the
  // path of every rail paint in the product; the rail's first paint must
  // never wait on a network call it can live without. A failure here is
  // silence, never an error the person sees — a missing occasion row is not
  // something anybody can act on.

  List<RailOccasion> _occasions = const [];

  /// The occasions this person's rail is prefilled with, soonest first.
  /// Empty until [listOccasions] has answered, and empty forever for a
  /// country the server's table cannot speak to.
  List<RailOccasion> get occasions => _occasions;

  Future<void> listOccasions() async {
    if (_channel == null || !_joined) return;

    try {
      final reply = await _channel!.push('list_occasions', {}).future;
      if (!reply.isOk) return;

      _occasions = _parseOccasions(reply.response);
      notifyListeners();
    } catch (e) {
      debugPrint('list_occasions error: $e');
    }
  }

  /// Delete one occasion row, per person, like any other row on the rail.
  /// The server replies with what is left, so nothing is removed locally
  /// until it has.
  /// SHELL-PLAN §3 — answer an event from its card on the home rail.
  ///
  /// [status] is going | maybe | no | clear and nothing else. Plus-ones, the
  /// event's own questions, needs and transport all stay on the page: a rail
  /// row is an ANSWER and the Going step is a conversation.
  ///
  /// The server replies with the WHOLE ROW re-serialized, and this replaces
  /// its copy rather than patching the fields it thinks changed. One answer
  /// moves `my_rsvp`, the going count, the outstanding count and the pulse,
  /// and a client that patched a subset would be a second reading of the same
  /// facts — which is how a card comes to disagree with the page behind it.
  ///
  /// Returns the server's error message, or null on success. The caller shows
  /// it: "This event is full", "RSVPs are closed" and "Open the event to
  /// answer this one" are all real answers a row has to be able to give.
  ///
  /// UX-AUDIT-5 H2: [lastAnswerCode] says WHY a refusal happened – `open_step`
  /// means this Going has to be finished on the event's own Going step.
  String? lastAnswerCode;

  Future<String?> answerRsvp(int buildId, String status) async {
    lastAnswerCode = null;
    if (_channel == null || !_joined) return 'Not connected – try again.';

    try {
      final reply = await _channel!
          .push('rsvp_set', {'build_id': buildId, 'status': status}).future;

      if (!reply.isOk) {
        final res = reply.response;
        final message = res is Map ? res['message'] : null;
        lastAnswerCode = res is Map ? res['code']?.toString() : null;
        return message is String ? message : "Couldn't save your answer.";
      }

      final raw = (reply.response as Map)['build'];
      if (raw is Map) {
        final updated = Build.fromJson(Map<String, dynamic>.from(raw));
        final i = _builds.indexWhere((b) => b.id == updated.id);
        if (i >= 0) {
          _builds[i] = updated;
        }
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('rsvp_set error: $e');
      return "Couldn't save your answer – try again.";
    }
  }

  /// Pick an image and upload it, returning its hosted URL.
  ///
  /// ARTWORK-PLAN — upload as the front door. The presign and the PUT already
  /// live here (`requestPromptUploadUrl` + `uploadBytesToUrl`); this wraps the
  /// picker around them so a surface that is not the miniapp screen can offer a
  /// picture without carrying its own copy of the flow.
  ///
  /// Returns `(url: …, error: null)` on success, `(url: null, error: null)`
  /// when the person backed out of the picker, and an error string when it
  /// actually failed — three outcomes, because "they changed their mind" must
  /// not show a red snackbar.
  ///
  /// KNOWN OVERLAP, recorded rather than left to be discovered: the miniapp
  /// screen's `_pickAndUploadFile` still has its own picker, because it handles
  /// four accept kinds with per-stage logging and rewriting it blind is a worse
  /// risk than one duplicated picker. Its `image` branch should be pointed here
  /// on a pass that can run Flutter.
  Future<({String? url, String? error})> pickAndUploadImage() async {
    const mimeByExt = {
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'webp': 'image/webp',
      'gif': 'image/gif',
    };

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );

      if (result == null || result.files.isEmpty) return (url: null, error: null);
      final file = result.files.first;
      // Backing out of the picker and a web `withData` that came back empty are
      // different things, but neither is worth a red snackbar: one is a choice
      // and the other is already logged below by the catch when the PUT fails.
      if (file.bytes == null) return (url: null, error: null);

      final ext = (file.extension ?? '').toLowerCase();
      var picked = file.bytes!;
      var name = file.name;
      // An iPhone HEIC photo goes up as a JPEG (MEDIA-AUDIT U7).
      if (isHeicExt(ext)) {
        final heic = await uploadableHeic(picked, name);
        if (heic == null) return (url: null, error: kHeicUnreadable);
        (picked, name) = heic;
      }
      final contentType = isHeicExt(ext) ? 'image/jpeg' : mimeByExt[ext];
      if (contentType == null) {
        return (url: null, error: 'Use a PNG, JPG, WEBP, GIF or an iPhone photo.');
      }

      // Shrunk BEFORE the presign: the link is signed for these exact bytes.
      final bytes = await prepareUploadBytes(picked, contentType);
      final urls = await requestPromptUploadUrl(name, contentType, 'image', size: bytes.length);
      final uploadUrl = urls['upload_url'];
      final fileUrl = urls['file_url'];
      if (uploadUrl == null || fileUrl == null) {
        return (url: null, error: "Couldn't start that upload – try again.");
      }

      await UserChannelService.uploadBytesToUrl(uploadUrl, bytes, contentType);
      return (url: fileUrl, error: null);
    } catch (e) {
      debugPrint('pickAndUploadImage failed: $e');
      return (
        url: null,
        error:
            "Couldn't upload that picture – check your connection, or a browser "
            "extension may be blocking it.",
      );
    }
  }

  /// Put a host's own picture on an event, or clear it with an empty string.
  ///
  /// Returns the server's error message, or null on success.
  Future<String?> setCoverImage(int buildId, String url) async {
    if (_channel == null || !_joined) return 'Not connected – try again.';

    try {
      final reply = await _channel!
          .push('set_cover_image', {'build_id': buildId, 'url': url}).future;

      if (!reply.isOk) {
        final res = reply.response;
        final message = res is Map ? res['message'] : null;
        return message is String ? message : "That didn't save.";
      }

      _repaintCard(buildId);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('set_cover_image error: $e');
      return "That didn't save – try again.";
    }
  }

  // ── THE ARTWORK PICKER (ARTWORK-PLAN §2) ─────────────────────────────────

  /// The looks this event could wear, best first, excluding the one it wears.
  ///
  /// The wait screen is on THIS channel while the page is still being made, so
  /// the two handlers it needs are mirrored from the build channel rather than
  /// re-implemented — one implementation, two doors, the same shape
  /// `answerRsvp` above takes.
  ///
  /// Returns an empty list on any failure. A strip that cannot be drawn is a
  /// wait screen with no strip, which is exactly what it looked like before
  /// this existed; it is never an error a host has to read.
  /// WAIT-SCREEN THEME — what the wait screen needs to draw the event's
  /// opening the way the page will: the artwork (role names still in), the
  /// band's height, the theme the event wears now, and the presets to try.
  /// Null when it could not be read.
  Future<Map<String, dynamic>?> buildLook(int buildId) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!.push('build_look', {'build_id': buildId}).future;
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(reply.response as Map);
    } catch (e) {
      debugPrint('build_look error: $e');
      return null;
    }
  }

  /// The host's theme picks. Returns the theme the event now wears, or null
  /// when the write did not land.
  Future<Map<String, dynamic>?> setBuildTheme(int buildId, Map<String, dynamic> theme) async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!
          .push('set_build_theme', {'build_id': buildId, 'theme': theme})
          .future;
      if (!reply.isOk) return null;
      final t = (reply.response as Map)['theme'];
      return t is Map ? Map<String, dynamic>.from(t) : null;
    } catch (e) {
      debugPrint('set_build_theme error: $e');
      return null;
    }
  }

  // ── SAVED LOOKS ──────────────────────────────────────────────────────────
  //
  // A host's own looks: an event's theme saved under a name, offered first in
  // every look strip they style an event from, and one of them optionally
  // "Use on new events" (the server applies it to each new event). They
  // belong to the ACCOUNT, so they live here rather than on an event's
  // channel — the strip inside an event, the setup dock and Profile settings
  // all read this one list and repaint together.
  //
  // Each look is `{id, name, theme, default}`, in the server's order; a save
  // puts the new one first. Writes return null on success, else the words to
  // show.

  List<Map<String, dynamic>> _looks = const [];
  bool _looksLoaded = false;

  /// The account's saved looks. Empty until [listLooks] lands.
  List<Map<String, dynamic>> get looks => _looks;

  /// Whether [looks] has been read at least once (an empty list before that
  /// means "not asked yet", not "none").
  bool get looksLoaded => _looksLoaded;

  List<Map<String, dynamic>> _lookList(dynamic raw) => raw is List
      ? [for (final l in raw) if (l is Map) _normalizeMap(l)]
      : const [];

  String _lookError(PushResponse reply, String fallback) {
    final message = _normalizeMap(reply.response)['message'];
    return message is String && message.isNotEmpty ? message : fallback;
  }

  /// Read the saved looks. Returns the list (also kept on [looks]); on any
  /// failure the last known list stands.
  Future<List<Map<String, dynamic>>> listLooks() async {
    if (_channel == null || !_joined) return _looks;
    try {
      final reply = await _channel!
          .push('list_looks', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _looks;
      _looks = _lookList(_normalizeMap(reply.response)['looks']);
      _looksLoaded = true;
      notifyListeners();
      return _looks;
    } catch (e) {
      debugPrint('list_looks error: $e');
      return _looks;
    }
  }

  /// Save [theme] as a look. [door] is telemetry only ("make_it_yours",
  /// "edit_mode").
  Future<String?> saveLook(
    Map<String, dynamic> theme, {
    String? name,
    String? door,
  }) async {
    if (_channel == null || !_joined) return "You're not connected – try again.";
    try {
      final reply = await _channel!
          .push('save_look', {
            'theme': theme,
            'name': ?name,
            'door': ?door,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _lookError(reply, "Couldn't save that look.");
      final look = _normalizeMap(_normalizeMap(reply.response)['look']);
      if (look.isNotEmpty) {
        _looks = [look, ..._looks.where((l) => '${l['id']}' != '${look['id']}')];
        _looksLoaded = true;
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('save_look error: $e');
      return "Couldn't save that look – try again.";
    }
  }

  Future<String?> renameLook(int id, String name) async {
    if (_channel == null || !_joined) return "You're not connected – try again.";
    try {
      final reply = await _channel!
          .push('rename_look', {'id': id, 'name': name})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _lookError(reply, "Couldn't rename that look.");
      final look = _normalizeMap(_normalizeMap(reply.response)['look']);
      if (look.isNotEmpty) {
        _looks = [for (final l in _looks) '${l['id']}' == '$id' ? look : l];
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('rename_look error: $e');
      return "Couldn't rename that look – try again.";
    }
  }

  Future<String?> deleteLook(int id) async {
    if (_channel == null || !_joined) return "You're not connected – try again.";
    try {
      final reply = await _channel!
          .push('delete_look', {'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _lookError(reply, "Couldn't delete that look.");
      _looks = [for (final l in _looks) if ('${l['id']}' != '$id') l];
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('delete_look error: $e');
      return "Couldn't delete that look – try again.";
    }
  }

  /// Make [id] the look every new event starts in, or none with null. Only
  /// one look is ever the default; the reply is the whole list.
  Future<String?> setDefaultLook(int? id) async {
    if (_channel == null || !_joined) return "You're not connected – try again.";
    try {
      final reply = await _channel!
          .push('set_default_look', {'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _lookError(reply, "Couldn't change that.");
      final body = _normalizeMap(reply.response);
      if (body['looks'] is List) {
        _looks = _lookList(body['looks']);
        _looksLoaded = true;
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('set_default_look error: $e');
      return "Couldn't change that – try again.";
    }
  }

  // ── SAVED PLACES (owner, Sep 26 2026) ───────────────────────────────────
  //
  // A host's places – `{id, name, address, lat, lon, arrival_note,
  // starts_events}` – theirs across every event, with at most one marked
  // "Start events with this address". The account's, so they live here: the
  // Where editor on any event and Profile settings read this one list. It
  // comes with the host's RECENT streets (their own events', minus the saved
  // ones), which the address search offers first. Writes return null on
  // success, else the words to show.

  List<Map<String, dynamic>> _places = const [];
  List<Map<String, dynamic>> _recentPlaces = const [];
  bool _placesLoaded = false;

  /// The account's saved places. Empty until [listPlaces] lands.
  List<Map<String, dynamic>> get places => _places;

  /// Streets the host's own events have used, newest first.
  List<Map<String, dynamic>> get recentPlaces => _recentPlaces;

  bool get placesLoaded => _placesLoaded;

  void _absorbPlaces(Map<String, dynamic> body) {
    if (body['places'] is List) _places = _lookList(body['places']);
    if (body['recent'] is List) _recentPlaces = _lookList(body['recent']);
    _placesLoaded = true;
    notifyListeners();
  }

  Future<PushResponse?> _placePush(String event, Map<String, dynamic> payload) async {
    if (_channel == null || !_joined) return null;
    try {
      return await _channel!.push(event, payload).future.timeout(const Duration(seconds: 12));
    } catch (e) {
      debugPrint('$event error: $e');
      return null;
    }
  }

  /// Read the places (and the recent streets). On any failure the last
  /// known lists stand.
  Future<List<Map<String, dynamic>>> listPlaces() async {
    final reply = await _placePush('list_places', {});
    if (reply != null && reply.isOk) _absorbPlaces(_normalizeMap(reply.response));
    return _places;
  }

  /// Save a place: `{name, address, lat?, lon?, arrival_note}`.
  Future<String?> savePlace(Map<String, dynamic> place) async {
    final reply = await _placePush('save_place', {'place': place});
    if (reply == null) return "You're not connected – try again.";
    if (!reply.isOk) return _lookError(reply, "Couldn't save that place.");
    _absorbPlaces(_normalizeMap(reply.response));
    return null;
  }

  /// Edit a place with the whole form.
  Future<String?> updatePlace(int id, Map<String, dynamic> place) async {
    final reply = await _placePush('update_place', {'id': id, 'place': place});
    if (reply == null) return "You're not connected – try again.";
    if (!reply.isOk) return _lookError(reply, "Couldn't change that place.");
    _absorbPlaces(_normalizeMap(reply.response));
    return null;
  }

  Future<String?> deletePlace(int id) async {
    final reply = await _placePush('delete_place', {'id': id});
    if (reply == null) return "You're not connected – try again.";
    if (!reply.isOk) return _lookError(reply, "Couldn't delete that place.");
    _absorbPlaces(_normalizeMap(reply.response));
    return null;
  }

  /// "Start events with this address" on for [id] (the place that had it
  /// loses it), or off with null.
  Future<String?> setPlaceStartsEvents(int? id) async {
    final reply = await _placePush('set_place_starts_events', {'id': id});
    if (reply == null) return "You're not connected – try again.";
    if (!reply.isOk) return _lookError(reply, "Couldn't change that.");
    _absorbPlaces(_normalizeMap(reply.response));
    return null;
  }

  /// Typed text -> place suggestions, off any event (Profile settings' place
  /// form). The same answer as the event channel's search: `null` when the
  /// lookup failed, `[]` only when there were genuinely no matches.
  Future<List<Map<String, dynamic>>?> searchPlaces(String query) async {
    final q = query.trim();
    if (q.length < 3) return const [];
    final reply = await _placePush('place_search', {'query': q});
    if (reply == null || !reply.isOk) return null;
    final r = _normalizeMap(reply.response);
    if (r['ok'] == false) return null;
    return _lookList(r['results']);
  }

  Future<List<Map<String, dynamic>>> motifOptions(int buildId) async {
    if (_channel == null || !_joined) return const [];

    try {
      final reply =
          await _channel!.push('list_motif_options', {'build_id': buildId}).future;
      if (!reply.isOk) return const [];

      final raw = (reply.response as Map)['options'];
      if (raw is! List) return const [];

      return raw
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      debugPrint('list_motif_options error: $e');
      return const [];
    }
  }

  /// Put one look on the event, by its stable id.
  ///
  /// Returns the server's error message, or null on success.
  ///
  /// The CARD is a server render keyed off the build, so the picture only
  /// changes once this has landed — which is why the version bump happens on
  /// the reply rather than optimistically. Bumping early would swap the card to
  /// a URL that still serves the old picture out of the route's 15-minute
  /// cache, and it would never correct itself.
  Future<String?> pickMotif(int buildId, String id) async {
    if (_channel == null || !_joined) return 'Not connected – try again.';

    try {
      final reply = await _channel!
          .push('pick_motif', {'build_id': buildId, 'id': id}).future;

      if (!reply.isOk) {
        final res = reply.response;
        final message = res is Map ? res['message'] : null;
        return message is String ? message : "That didn't save.";
      }

      _repaintCard(buildId);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('pick_motif error: $e');
      return "That didn't save – try again.";
    }
  }

  /// SHELL-PLAN §4 — opening the memories grid is what clears its badge.
  ///
  /// Called by the act of looking and by nothing else. The reply carries the
  /// stamp the SERVER wrote: the badge compares two timestamps and taking one
  /// of them off this device's clock is how a badge comes back on a phone
  /// whose time is a minute slow.
  Future<void> markMemoriesSeen() async {
    if (_channel == null || !_joined) return;

    try {
      final reply = await _channel!.push('memories_seen', {}).future;
      if (!reply.isOk) return;

      final at = (reply.response as Map)['memories_seen_at'];
      if (at is String && _myProfile != null) {
        _myProfile = _myProfile!.copyWith(memoriesSeenAt: at);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('memories_seen error: $e');
    }
  }

  /// HOW MANY OF THIS PERSON'S MEMORIES HAVE SOMETHING NEW IN THEM.
  ///
  /// AN UNREAD, NOT A SCOREBOARD (SHELL-PLAN §4). MEMORIES-PLAN §4 bans a
  /// count at the top of your own memories, and that ban is about how many
  /// nights you have had; this counts what ARRIVED since you last looked,
  /// which is a different object. It is deliberately a count of EVENTS rather
  /// than of photographs — "3" meaning three nights have new pictures reads
  /// as an inbox, where "47" would read as a score.
  ///
  /// Never opened the grid = no badge. Somebody arriving at this door for the
  /// first time is not behind on anything.
  int newMemories(Iterable<Build> past) {
    final seen = _myProfile?.memoriesSeenAt;
    if (seen == null) return 0;
    final since = DateTime.tryParse(seen);
    if (since == null) return 0;

    return past.where((b) {
      final at = b.memoriesAt;
      if (at == null) return false;
      final changed = DateTime.tryParse(at);
      return changed != null && changed.isAfter(since);
    }).length;
  }

  /// Does this one event have something new behind it? The per-tile half of
  /// the same comparison, so the door's number and the tiles under it can
  /// never disagree about which nights are the new ones.
  bool hasNewMemories(Build b) => newMemories([b]) > 0;

  Future<void> dismissOccasion(String key) async {
    if (_channel == null || !_joined) return;

    try {
      final reply = await _channel!.push('dismiss_occasion', {'key': key}).future;
      if (!reply.isOk) return;

      _occasions = _parseOccasions(reply.response);
      notifyListeners();
    } catch (e) {
      debugPrint('dismiss_occasion error: $e');
    }
  }

  // A row the client cannot place has nowhere to go, so it is dropped here
  // rather than guessed at further down (RailOccasion.isUsable).
  List<RailOccasion> _parseOccasions(dynamic response) {
    final raw = (response as Map?)?['occasions'] as List? ?? const [];

    return raw
        .map((o) => RailOccasion.fromJson(Map<String, dynamic>.from(o as Map)))
        .where((o) => o.isUsable)
        .toList();
  }

  /// Presign a prompt-time attachment upload. kind: "image" | "csv" | "pdf".
  /// Returns {'upload_url': ..., 'file_url': ...}.
  ///
  /// [size] is the EXACT byte length that will be PUT: the server signs it
  /// into the link, and storage refuses any other body. Get the bytes from
  /// [prepareUploadBytes] first and pass their length.
  Future<Map<String, String>> requestPromptUploadUrl(
    String filename,
    String contentType,
    String kind, {
    required int size,
  }) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('request_prompt_upload_url', {
      'filename': filename,
      'content_type': contentType,
      'kind': kind,
      'size': size,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));

    if (reply.isOk) {
      final r = _normalizeMap(reply.response);
      return {
        'upload_url': r['upload_url'].toString(),
        'file_url': r['file_url'].toString(),
      };
    }
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not prepare upload');
  }

  /// Register this device's push token so the server can target it for push
  /// notifications. Fire-and-forget; harmless if not joined yet (the token
  /// re-registers on the next refresh / next app open).
  Future<void> registerPushToken(String token, String platform) async {
    if (_channel == null || !_joined) return;
    _channel!.push('register_push_token', {
      'token': token,
      'platform': platform,
    });
  }

  /// The bytes as they should be uploaded — a large JPEG/PNG shrunk
  /// (services/image_shrink.dart), anything else unchanged.
  ///
  /// Call it BEFORE asking for the upload link, and ask for the link with
  /// these bytes' length: the link is signed for exactly that many bytes.
  /// Shrinking used to happen inside [uploadBytesToUrl], after the presign,
  /// which is why it cannot any more — the body would no longer match.
  static Future<Uint8List> prepareUploadBytes(List<int> bytes, String contentType) =>
      shrinkImageForUpload(
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
        contentType,
      );

  /// PUT bytes to a presigned URL. The content type AND the byte length must
  /// match what was presigned (both are signed into the link), so the bytes go
  /// up exactly as given — prepare them with [prepareUploadBytes] first.
  static Future<void> uploadBytesToUrl(
    String uploadUrl,
    List<int> bytes,
    String contentType,
  ) async {
    final body = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final resp = await http
        .put(
          Uri.parse(uploadUrl),
          headers: {'Content-Type': contentType},
          body: body,
        )
        .timeout(const Duration(seconds: 60));
    if (resp.statusCode >= 300) {
      throw Exception('Upload failed (HTTP ${resp.statusCode})');
    }
  }

  /// Request a RESUMABLE (tus) Cloudflare Stream upload for a VideoEmbed
  /// video. Requires the exact byte size up front. Returns
  /// {tus_url, playback_url, thumbnail_url, uid} or null (uploads not
  /// configured, older server, or not connected) — callers fall back to
  /// [requestVideoUploadUrl] + multipart when null.
  Future<Map<String, String>?> requestVideoTusUpload(int sizeBytes) async {
    if (_channel == null || !_joined) return null;
    final push = _channel!.push('request_video_tus_upload', {
      'size': sizeBytes,
    }, const Duration(seconds: 15));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 15));
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        final tusUrl = (r['tus_url'] ?? '').toString();
        if (tusUrl.isEmpty) return null;
        return {
          'tus_url': tusUrl,
          'playback_url': r['playback_url'].toString(),
          'thumbnail_url': (r['thumbnail_url'] ?? '').toString(),
          'uid': (r['uid'] ?? '').toString(),
        };
      }
    } catch (e) {
      debugPrint('request_video_tus_upload error: $e');
    }
    return null;
  }

  /// Request a Cloudflare Stream one-time direct-upload URL for a VideoEmbed
  /// video (Stream transcodes for cross-device playback). Returns
  /// {upload_url, playback_url, thumbnail_url, uid} or null (uploads not
  /// configured / not connected). LEGACY one-shot path — kept as the
  /// fallback when the tus flow is unavailable.
  Future<Map<String, String>?> requestVideoUploadUrl() async {
    if (_channel == null || !_joined) return null;
    final push = _channel!.push('request_video_upload_url', {}, const Duration(seconds: 15));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 15));
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        return {
          'upload_url': r['upload_url'].toString(),
          'playback_url': r['playback_url'].toString(),
          'thumbnail_url': (r['thumbnail_url'] ?? '').toString(),
          'uid': (r['uid'] ?? '').toString(),
        };
      }
    } catch (e) {
      debugPrint('request_video_upload_url error: $e');
    }
    return null;
  }

  // NOTE: ingest_csv / list_members / remove_member are BUILD-scoped and live
  // on BuildChannelService (they're handled by build_channel.ex). Do not add
  // them here — this is the user (discovery/account) channel.

  /// POST video bytes to a Cloudflare Stream one-time upload URL as
  /// multipart/form-data (field "file") — the shape Stream's direct_upload
  /// endpoint expects. Returns a result with the real reason on failure so the
  /// caller can show/log it (a bare bool hid whether it was a timeout, a reject,
  /// or a network drop). Generous 30-min timeout — big videos on slow uplinks
  /// legitimately take a while, and this runs in the background anyway.
  static Future<({bool ok, int? status, String? error})> uploadVideoMultipart(
    String uploadUrl,
    List<int> bytes,
    String filename, {
    void Function(double fraction)? onProgress,
  }) async {
    try {
      // Plain, reliable multipart POST — the same request Cloudflare's basic
      // direct_upload expects. (A hand-streamed variant for a live % bar risked
      // sending a malformed body that 2xx-accepts but fails to encode; not worth
      // it. Real progress comes with tus later.)
      final req = http.MultipartRequest('POST', Uri.parse(uploadUrl))
        ..files.add(
            http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final streamed = await req.send().timeout(const Duration(minutes: 30));
      if (streamed.statusCode < 300) {
        onProgress?.call(1.0);
        return (ok: true, status: streamed.statusCode, error: null);
      }
      // Pull a little of the body so a Cloudflare rejection reason is logged.
      final body =
          await streamed.stream.bytesToString().timeout(const Duration(seconds: 10)).catchError((_) => '');
      debugPrint('uploadVideoMultipart HTTP ${streamed.statusCode}: '
          '${body.substring(0, body.length.clamp(0, 400))}');
      return (
        ok: false,
        status: streamed.statusCode,
        error: 'the video service rejected it (HTTP ${streamed.statusCode})'
      );
    } on TimeoutException {
      debugPrint('uploadVideoMultipart: timed out');
      return (ok: false, status: null, error: 'the upload timed out');
    } catch (e) {
      debugPrint('uploadVideoMultipart error: $e');
      return (ok: false, status: null, error: 'a network error');
    }
  }

  Future<Build> createBuild(
    String prompt, {
    double? lat,
    double? lon,
    List<Map<String, dynamic>>? attachments,
    // CREATION CONTRACT (events pivot): the create sheet's declared time
    // shape ({"lifecycle": ..., "param": ...}) and audience shape
    // ("invite_only" | "link" | "public"). Server-whitelisted; omitted =
    // "didn't say" and intake classifies as before.
    Map<String, dynamic>? timeShape,
    String? audience,
    // HOST-PLAN §2: the "More details" declarations + co-host emails.
    Map<String, dynamic>? details,
    List<String> cohostEmails = const [],
    // The group picks the PLACE. Server-whitelisted; false (the default, and
    // every build today) leaves the create payload byte-identical.
    bool placeVote = false,
    // TEAMS-PLAN §2: "Host as" – the team the sheet picked (null: yourself).
    int? teamId,
  }) async {
    if (_channel == null || !_joined) {
      throw StateError('UserChannelService not joined');
    }

    _generating = true;
    _generatingError = null;
    notifyListeners();

    // CREATE-PLAN §0 — THE DAY WHERE THE PERSON IS. The classifier resolves
    // "tonight" and "the 4th" against a day, and until now that day was the
    // server's UTC one: a host in UTC-5 typing at 8pm was asking about a date
    // the server had already moved past. Sent as a DATE, not an offset — an
    // offset has to be applied and applying it is where DST goes wrong. The
    // server clamps it to within a day of its own.
    final now = DateTime.now();
    final today =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';

    final payload = <String, dynamic>{'prompt': prompt, 'today': today};
    if (lat != null && lon != null) {
      payload['user_context'] = {'lat': lat, 'lon': lon};
    }
    if (attachments != null && attachments.isNotEmpty) {
      payload['attachments'] = attachments;
    }
    if (timeShape != null) payload['time_shape'] = timeShape;
    if (audience != null) payload['audience'] = audience;
    if (placeVote) payload['place_vote'] = true;
    if (details != null && details.isNotEmpty) payload['details'] = details;
    if (cohostEmails.isNotEmpty) payload['cohost_emails'] = cohostEmails;
    if (teamId != null) payload['team_id'] = teamId;

    // OPTIMISTIC TILE. The launcher used to get its first tile from this
    // method's REPLY, so between the dialog popping and the server acking there
    // was nothing on screen at all — the create read as "nothing happened".
    // Show the building state on the tap instead and reconcile when the row
    // comes back. The id is negative so it can never collide with a real one.
    final pendingId = --_pendingCreateSeq;
    _builds = [
      Build(
        id: pendingId,
        title: 'Building…',
        icon: '⏳',
        status: 'generating',
        prompt: prompt,
      ),
      ..._builds,
    ];
    notifyListeners();

    try {
      final push = _channel!.push('create_build', payload);
      final reply = await push.future;

      if (reply.isOk) {
        final buildJson = Map<String, dynamic>.from(
          (reply.response as Map)['build'] as Map,
        );
        final build = Build.fromJson(buildJson);
        final card = (reply.response as Map)['card'];
        if (card is String && card.isNotEmpty) _cardUrls[build.id] = card;
        _builds = [
          build,
          ..._builds.where((b) => b.id != pendingId),
        ];
        notifyListeners();
        return build;
      }

      _generating = false;
      // The server's own words (a limit, a refusal), never the raw reply map.
      final r = reply.response;
      _generatingError = (r is Map && r['message'] is String)
          ? r['message'] as String
          : "Couldn't make that event – try again.";
      _builds = _builds.where((b) => b.id != pendingId).toList();
      notifyListeners();
      throw UserFacingException(_generatingError!);
    } catch (_) {
      // Never strand the placeholder: a dropped socket or a thrown reply must
      // not leave a tile that builds forever.
      if (_builds.any((b) => b.id == pendingId)) {
        _builds = _builds.where((b) => b.id != pendingId).toList();
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Monotonically decreasing id for not-yet-acked creates (see createBuild).
  int _pendingCreateSeq = 0;

  Future<void> deleteBuild(int buildId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('delete_build', {'build_id': buildId});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['builds'] as List;
      _builds = raw
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();
    } else {
      _lastError = 'Failed to delete build: ${reply.response}';
      notifyListeners();
    }
  }

  /// UX-AUDIT-6 M3: [tellPaid] – they paid, and chose to let the host know.
  Future<void> leaveBuild(int buildId, {bool tellPaid = false}) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('leave_build', {'build_id': buildId, if (tellPaid) 'tell_paid': true});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['builds'] as List;
      _builds = raw
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();
    } else {
      _lastError = 'Failed to leave build: ${reply.response}';
      notifyListeners();
    }
  }

  Future<void> updateTitle(int buildId, String title) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('update_title', {
      'build_id': buildId,
      'title': title,
    });
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['builds'] as List;
      _builds = raw
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();
    }
  }

  /// Change an app's emoji/icon (the launcher tile face). Server authorizes
  /// the same as a rename (owner or collaborator). Reconciles the builds list
  /// from the reply, like updateTitle.
  Future<void> updateIcon(int buildId, String icon) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('update_icon', {
      'build_id': buildId,
      'icon': icon,
    });
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['builds'] as List;
      _builds = raw
          .map((b) => Build.fromJson(Map<String, dynamic>.from(b as Map)))
          .toList();
      notifyListeners();
    }
  }


  Future<void> _backfillNotifications() =>
      _tracked('notifications', _backfillNotificationsRead());

  Future<void> _backfillNotificationsRead() async {
    if (_channel == null || !_joined) return;

    try {
      final push = _channel!.push('list_notifications', {'limit': 50});
      final reply = await push.future.timeout(const Duration(seconds: 8));

      if (!reply.isOk) return;

      final data = _normalizeMap(reply.response);
      final list = (data['notifications'] as List?) ?? [];
      final serverUnread = data['unread_count'] as int?;

      _alertDeliveries = list
          .map((j) => NotificationItem.fromJson(_normalizeMap(j)))
          .toList();
      final open = data['open_decisions'];
      openDecisions = open is List ? open.whereType<Map>().map((m) => _normalizeMap(m)).toList() : const [];

      if (serverUnread != null) _unreadCount = serverUnread;
      _markLoaded('notifications');

      _unreadByBuild.clear();
      for (final n in _alertDeliveries.where((n) => n.isUnread)) {
        if (n.buildId != null) {
          _unreadByBuild[n.buildId!] = (_unreadByBuild[n.buildId!] ?? 0) + 1;
        }
      }

      notifyListeners();
    } catch (e) {
      debugPrint('_backfillNotifications failed: $e');
    }
  }

  Future<void> refreshNotifications() => _backfillNotifications();

  /// ASSISTANT-BLUEPRINT §3.6 – WHAT WAITS ON THIS HOST, ACROSS THEIR EVENTS:
  /// per event, how many things need them (`needs`, `top`) and what Mimi is
  /// about to send by herself (`held`, `held_count`). HOME NEEDS (owner, Sep
  /// 27 2026): and each thing on its own (`items` – the home's Waiting on
  /// you rows), the event's missing setup (`gaps` – drawn on its card), and
  /// its next sends (`coming` – the home's Coming up).
  List<Map<String, dynamic>> openDecisions = const [];

  /// The event's entry in [openDecisions], or null.
  Map<String, dynamic>? openDecisionFor(int buildId) {
    for (final d in openDecisions) {
      if ((d['build_id'] as num?)?.toInt() == buildId) return d;
    }
    return null;
  }

  /// HOME NEEDS: "Not now" on a Waiting on you row – the desk's own put-down
  /// (`Care.dismiss` at the row's severity), from the home. The reply is the
  /// fresh list. Returns null on success, or the line to show.
  Future<String?> homePutDown(int buildId, Map<String, dynamic> row) =>
      _homeNeeds('home_put_down', {
        'build_id': buildId,
        'id': '${row['id']}',
        'severity': '${row['severity'] ?? 'attention'}',
        'family': row['family'],
      }, "Couldn't put that down.");

  /// Its Undo.
  Future<String?> homePickUp(int buildId, String id) =>
      _homeNeeds('home_pick_up', {'build_id': buildId, 'id': id}, "Couldn't undo that.");

  Future<String?> _homeNeeds(String event, Map<String, dynamic> payload, String fallback) async {
    if (_channel == null || !_joined) return "You're not connected.";
    try {
      final reply = await _channel!.push(event, payload).future.timeout(const Duration(seconds: 10));
      final data = _normalizeMap(reply.response);
      if (!reply.isOk) return data['message']?.toString() ?? fallback;
      final open = data['open_decisions'];
      if (open is List) {
        openDecisions = open.whereType<Map>().map((m) => _normalizeMap(m)).toList();
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('$event failed: $e');
      return fallback;
    }
  }

  // ── FRESHNESS (a surface mounting is not a reason to re-read) ─────────────
  //
  // When each list last came back OK from the server. Only
  // `refreshTimelineSources` consults it; every other caller of the loaders
  // (a mutation's follow-up read, pull-to-refresh, the reconnect refresh)
  // still reads unconditionally, so nothing a person just DID can be masked
  // by a window. Between reads the live pushes (notification_delivered,
  // new_invite, friend_request_*, activity_event) keep these lists current,
  // which is what makes skipping a just-loaded one safe.
  final Map<String, DateTime> _loadedAt = {};
  // The read of each list currently on the wire. Direct callers never JOIN
  // one (a mutation's follow-up read must not be answered by a read that left
  // before the mutation landed); only refreshTimelineSources waits on it.
  final Map<String, Future<void>> _inflight = {};

  void _markLoaded(String key) => _loadedAt[key] = DateTime.now();

  /// Whether what waits on this host has been read at least once. Until it
  /// has, the Rundown has nothing to say – "Nothing needs you right now"
  /// before the read was a claim nobody had checked, and a question was
  /// waiting (WALK-LOG Journey 37, Found broken 11).
  bool get openDecisionsRead => _loadedAt.containsKey('notifications');

  Future<void> _tracked(String key, Future<void> read) {
    _inflight[key] = read;
    return read.whenComplete(() {
      if (identical(_inflight[key], read)) _inflight.remove(key);
    });
  }

  bool _loadedWithin(String key, Duration window) {
    final at = _loadedAt[key];
    return at != null && DateTime.now().difference(at) < window;
  }

  /// The alerts timeline's sources, skipping any the session loaded moments
  /// ago. The embedded Alerts pane mounts on the same frame the join fan-out
  /// is reading these very lists, and used to fetch them all again.
  /// [force] is pull-to-refresh: read everything.
  Future<void> refreshTimelineSources({bool force = false}) async {
    const window = Duration(seconds: 30);
    Future<void> ensure(String key, Future<void> Function() read) {
      if (!force) {
        final pending = _inflight[key];
        if (pending != null) return pending;
        if (_loadedWithin(key, window)) return Future.value();
      }
      return read();
    }

    await Future.wait([
      ensure('notifications', _backfillNotifications),
      ensure('friend_requests', listFriendRequests),
      ensure('invites', listInvites),
      ensure('activity_feed', listActivityFeed),
      // TEAMS-PLAN §2: the team invitations Alerts draws.
      ensure('teams', refreshTeams),
    ]);
  }

  /// Load more (older) notifications. Used by the alerts list's pagination.
  /// Returns true if more pages exist after this call.
  Future<bool> loadMoreNotifications() async {
    if (_channel == null || !_joined) return false;
    if (_alertDeliveries.isEmpty) return false;

    final oldestId = _alertDeliveries.last.id;

    try {
      final push = _channel!.push('list_notifications', {
        'before_id': oldestId,
        'limit': 30,
      });
      final reply = await push.future.timeout(const Duration(seconds: 8));

      if (!reply.isOk) return false;

      final data = _normalizeMap(reply.response);
      final list = (data['notifications'] as List?) ?? [];
      final hasMore = data['has_more'] == true;

      final newItems = list
          .map((j) => NotificationItem.fromJson(_normalizeMap(j)))
          .where(
            (item) =>
                !_alertDeliveries.any((existing) => existing.id == item.id),
          )
          .toList();

      _alertDeliveries.addAll(newItems);
      notifyListeners();
      return hasMore;
    } catch (e) {
      debugPrint('loadMoreNotifications failed: $e');
      return false;
    }
  }

  /// Mark a single notification read on the server, then update local state.
  Future<void> markNotificationRead(int id) async {
    if (_channel == null || !_joined) return;

    final idx = _alertDeliveries.indexWhere((n) => n.id == id);
    if (idx == -1) return;
    if (!_alertDeliveries[idx].isUnread) return;

    final original = _alertDeliveries[idx];
    _alertDeliveries[idx] = original.copyWith(readAt: DateTime.now());

    _unreadCount = (_unreadCount - 1).clamp(0, 1 << 30);
    if (original.buildId != null) {
      final next = (_unreadByBuild[original.buildId!] ?? 1) - 1;
      if (next <= 0) {
        _unreadByBuild.remove(original.buildId!);
      } else {
        _unreadByBuild[original.buildId!] = next;
      }
    }
    notifyListeners();

    try {
      final push = _channel!.push('mark_notification_read', {'id': id});
      final reply = await push.future.timeout(const Duration(seconds: 5));

      if (reply.isOk) {
        final data = _normalizeMap(reply.response);
        final serverUnread = data['unread_count'] as int?;
        if (serverUnread != null) _unreadCount = serverUnread;
        notifyListeners();
      } else {
        _alertDeliveries[idx] = original;
        _unreadCount += 1;
        if (original.buildId != null) {
          _unreadByBuild[original.buildId!] =
              (_unreadByBuild[original.buildId!] ?? 0) + 1;
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('markNotificationRead failed: $e');
    }
  }

  Future<void> deleteNotifications(List<int> ids) async {
    if (_channel == null || !_joined || ids.isEmpty) return;

    final idSet = ids.toSet();
    final removed = _alertDeliveries
        .where((notification) => idSet.contains(notification.id))
        .toList();
    if (removed.isEmpty) return;

    _alertDeliveries = _alertDeliveries
        .where((notification) => !idSet.contains(notification.id))
        .toList();
    final unreadRemoved = removed.where(
      (notification) => notification.isUnread,
    );
    _unreadCount = (_unreadCount - unreadRemoved.length).clamp(0, 1 << 30);
    for (final notification in unreadRemoved) {
      final buildId = notification.buildId;
      if (buildId == null) continue;
      final next = (_unreadByBuild[buildId] ?? 0) - 1;
      if (next <= 0) {
        _unreadByBuild.remove(buildId);
      } else {
        _unreadByBuild[buildId] = next;
      }
    }
    notifyListeners();

    try {
      final push = _channel!.push('delete_notifications', {'ids': ids});
      final reply = await push.future.timeout(const Duration(seconds: 5));
      if (reply.isOk) {
        final data = _normalizeMap(reply.response);
        final serverUnread = data['unread_count'] as int?;
        if (serverUnread != null) _unreadCount = serverUnread;
        notifyListeners();
      } else {
        _alertDeliveries = [...removed, ..._alertDeliveries]
          ..sort((a, b) => b.insertedAt.compareTo(a.insertedAt));
        _recomputeUnreadFromDeliveries();
        notifyListeners();
      }
    } catch (e) {
      _alertDeliveries = [...removed, ..._alertDeliveries]
        ..sort((a, b) => b.insertedAt.compareTo(a.insertedAt));
      _recomputeUnreadFromDeliveries();
      notifyListeners();
      debugPrint('deleteNotifications failed: $e');
    }
  }

  void _recomputeUnreadFromDeliveries() {
    _unreadCount = 0;
    _unreadByBuild.clear();
    for (final notification in _alertDeliveries.where((n) => n.isUnread)) {
      _unreadCount += 1;
      final buildId = notification.buildId;
      if (buildId != null) {
        _unreadByBuild[buildId] = (_unreadByBuild[buildId] ?? 0) + 1;
      }
    }
  }

  /// Mark all the user's notifications read.
  Future<void> markAllNotificationsRead() async {
    if (_channel == null || !_joined) return;

    _alertDeliveries = _alertDeliveries
        .map((n) => n.isUnread ? n.copyWith(readAt: DateTime.now()) : n)
        .toList();
    _unreadCount = 0;
    _unreadByBuild.clear();
    notifyListeners();

    try {
      final push = _channel!.push('mark_all_notifications_read', {});
      await push.future.timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('markAllNotificationsRead failed: $e');
    }
  }

  // ====================================================================
  // INVITES
  // ====================================================================

  Future<void> listFriendsApps() async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('list_friends_apps', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['builds'] as List? ?? [];
      _friendsApps = raw
          .map((b) => Map<String, dynamic>.from(b as Map))
          .toList();
      notifyListeners();
    }
  }

  Future<void> listFriendsEvents() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_friends_events', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        final raw = (reply.response as Map)['events'] as List? ?? [];
        _friendsEvents = raw.map((b) => Map<String, dynamic>.from(b as Map)).toList();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('list_friends_events error: $e');
    }
  }

  /// The events you were at but are no longer on. Cheap and rarely non-empty
  /// — most people are never removed from anything — so it rides the same
  /// join fan-out as the friends' events above rather than waiting for the
  /// past fold to open.
  Future<void> listMemories() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_memories', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        final raw = (_normalizeMap(reply.response)['builds'] as List?) ?? const [];
        _memories = raw
            .whereType<Map>()
            .map((b) => Map<String, dynamic>.from(b))
            .toList();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('list_memories error: $e');
    }
  }

  Future<void> listSuggestedPeople() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_suggested_people', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        final raw = (reply.response as Map)['people'] as List? ?? [];
        _suggestedPeople = raw.map((b) => Map<String, dynamic>.from(b as Map)).toList();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('list_suggested_people error: $e');
    }
  }

  /// Friend request to an account id (the suggestions carry no handle the
  /// client could type); the server resolves it.
  Future<void> sendFriendRequestToUser(int userId) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final reply = await _channel!.push('send_friend_request', {'user_id': userId}).future;
    if (reply.isOk) {
      _suggestedPeople = _suggestedPeople.where((p) => p['id'] != userId).toList();
      notifyListeners();
      await listFriendRequests();
    } else {
      final r = _normalizeMap(reply.response);
      if (r['code'] == 'needs_username') {
        throw NeedsUsernameException(r['message']?.toString() ?? 'Set a username to add people.');
      }
      throw Exception(r['message']?.toString() ?? 'Failed to send request');
    }
  }

  /// Load the friend activity feed (recent actions by others in shared apps).
  Future<void> listActivityFeed() =>
      _tracked('activity_feed', _listActivityFeedRead());

  Future<void> _listActivityFeedRead() async {
    if (_channel == null || !_joined) return;
    try {
      final reply = await _channel!
          .push('list_activity_feed', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        final raw = _normalizeMap(reply.response);
        _activityFeed = ((raw['events'] as List?) ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _markLoaded('activity_feed');
        notifyListeners();
      }
    } catch (e) {
      debugPrint('list_activity_feed error: $e');
    }
  }

  // A friend acted in one of our shared apps — prepend it live (deduped by id).
  void _onActivityEvent(dynamic message) {
    try {
      final ev = _normalizeMap(message.payload);
      if (ev.isEmpty || ev['id'] == null) return;
      final userId = (ev['user_id'] as num?)?.toInt();
      if (userId != null) {
        _activityHintsByUser[userId] = (_activityHintsByUser[userId] ?? 0) + 1;
      }
      _activityFeed.removeWhere((e) => e['id'] == ev['id']);
      _activityFeed.insert(0, Map<String, dynamic>.from(ev));
      if (_activityFeed.length > 100) {
        _activityFeed = _activityFeed.sublist(0, 100);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('activity_event handler error: $e');
    }
  }

  // Someone toggled a reaction on a feed event — refresh that row's counts.
  // (my_reactions is left as-is: another person's toggle doesn't change ours.)
  void _onActivityReaction(dynamic message) {
    try {
      final p = _normalizeMap(message.payload);
      final eventId = p['event_id'];
      final idx = _activityFeed.indexWhere((e) => e['id'] == eventId);
      if (idx == -1) return;
      _activityFeed[idx] = {
        ..._activityFeed[idx],
        'reactions': Map<String, dynamic>.from((p['reactions'] as Map?) ?? {}),
      };
      notifyListeners();
    } catch (e) {
      debugPrint('activity_reaction handler error: $e');
    }
  }

  // Toggle this user's emoji reaction on a feed event. Optimistic: flip locally
  // first for snappiness, then reconcile against the server's authoritative reply.
  Future<void> reactToActivity(
    int buildId,
    dynamic eventId,
    String emoji,
  ) async {
    if (_channel == null || !_joined) return;

    final idx = _activityFeed.indexWhere((e) => e['id'] == eventId);
    if (idx != -1) {
      _applyOptimisticReaction(idx, emoji);
      notifyListeners();
    }

    try {
      final reply = await _channel!
          .push('react_to_activity', {
            'build_id': buildId,
            'event_id': eventId,
            'emoji': emoji,
          })
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        final raw = _normalizeMap(reply.response);
        final i = _activityFeed.indexWhere((e) => e['id'] == eventId);
        if (i != -1) {
          _activityFeed[i] = {
            ..._activityFeed[i],
            'reactions': Map<String, dynamic>.from(
              (raw['reactions'] as Map?) ?? {},
            ),
            'my_reactions': List<String>.from(
              (raw['my_reactions'] as List?) ?? [],
            ),
          };
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('react_to_activity error: $e');
    }
  }

  void _applyOptimisticReaction(int idx, String emoji) {
    final ev = Map<String, dynamic>.from(_activityFeed[idx]);
    final reactions = Map<String, dynamic>.from(
      (ev['reactions'] as Map?) ?? {},
    );
    final mine = List<String>.from((ev['my_reactions'] as List?) ?? []);
    final cur = (reactions[emoji] is int)
        ? reactions[emoji] as int
        : int.tryParse('${reactions[emoji] ?? 0}') ?? 0;

    if (mine.contains(emoji)) {
      mine.remove(emoji);
      final n = cur - 1;
      if (n <= 0) {
        reactions.remove(emoji);
      } else {
        reactions[emoji] = n;
      }
    } else {
      mine.add(emoji);
      reactions[emoji] = cur + 1;
    }

    ev['reactions'] = reactions;
    ev['my_reactions'] = mine;
    _activityFeed[idx] = ev;
  }

  void _onFriendRequestReceived(Message message) {
    listFriendRequests(); // refresh the actual data
  }

  void _onFriendRequestAccepted(Message message) {
    // Our outgoing request was accepted — they're now in our friends list.
    listFriends();
    listFriendRequests();
  }

  void _onFriendRemoved(Message message) {
    listFriends();
  }

  Future<void> listFriends() async {
    if (_channel == null || !_joined) return;
    final push = _channel!.push('list_friends', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['friends'] as List? ?? [];
      _friends = raw
          .map((f) => Friend.fromJson(Map<String, dynamic>.from(f as Map)))
          .toList();
      notifyListeners();
    }
  }

  Future<void> listFriendRequests() =>
      _tracked('friend_requests', _listFriendRequestsRead());

  Future<void> _listFriendRequestsRead() async {
    if (_channel == null || !_joined) return;
    final push = _channel!.push('list_friend_requests', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = reply.response as Map;
      final incoming = (raw['incoming'] as List?) ?? [];
      final outgoing = (raw['outgoing'] as List?) ?? [];

      _incomingRequests = incoming
          .map(
            (r) => FriendRequest.fromJson(Map<String, dynamic>.from(r as Map)),
          )
          .toList();
      _outgoingRequests = outgoing
          .map(
            (r) => FriendRequest.fromJson(Map<String, dynamic>.from(r as Map)),
          )
          .toList();
      _markLoaded('friend_requests');
      notifyListeners();
    }
  }

  /// Throws NeedsUsernameException if the user has no username (per Batch A
  /// gating). Caller catches and shows the username dialog, then retries.
  Future<void> sendFriendRequest(String identifier) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('send_friend_request', {
      'identifier': identifier,
    });
    final reply = await push.future;

    if (reply.isOk) {
      await listFriendRequests(); // refresh outgoing list so UI updates
    } else {
      final r = _normalizeMap(reply.response);
      if (r['code'] == 'needs_username') {
        throw NeedsUsernameException(
          r['message']?.toString() ?? 'Set a username to add people.',
        );
      }
      throw Exception(r['message']?.toString() ?? 'Failed to send request');
    }
  }

  Future<void> respondToFriendRequest(int friendId, String response) async {
    if (_channel == null || !_joined) return;
    assert(response == 'accept' || response == 'decline');

    final push = _channel!.push('respond_friend_request', {
      'friend_id': friendId,
      'response': response,
    });
    final reply = await push.future;

    if (reply.isOk) {
      // Refresh both lists — accepting promotes the request to a friend.
      await listFriends();
      await listFriendRequests();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to respond');
    }
  }

  Future<void> cancelFriendRequest(int friendId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('cancel_friend_request', {
      'friend_id': friendId,
    });
    final reply = await push.future;

    if (reply.isOk) {
      _outgoingRequests.removeWhere((r) => r.friendId == friendId);
      notifyListeners();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to cancel');
    }
  }

  Future<void> unfriend(int otherUserId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('unfriend', {'user_id': otherUserId});
    final reply = await push.future;

    if (reply.isOk) {
      _friends.removeWhere((f) => f.userId == otherUserId);
      notifyListeners();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to unfriend');
    }
  }

  Future<void> blockUser(int otherUserId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('block_user', {'user_id': otherUserId});
    final reply = await push.future;

    if (reply.isOk) {
      // A block can affect friends, incoming, outgoing — refresh all.
      await listFriends();
      await listFriendRequests();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to block');
    }
  }

  Future<void> unblockUser(int otherUserId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('unblock_user', {'user_id': otherUserId});
    final reply = await push.future;

    if (!reply.isOk) {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to unblock');
    }
  }

  Future<List<Map<String, dynamic>>> listBlockedUsers() async {
    if (_channel == null || !_joined) return [];

    final push = _channel!.push('list_blocked', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['blocked'] as List? ?? [];
      return raw.map((u) => Map<String, dynamic>.from(u as Map)).toList();
    }
    return [];
  }

  Future<List<UserSearchResult>> searchUsers(String query) async {
    if (_channel == null || !_joined) return [];
    if (query.trim().length < 2) return [];

    final push = _channel!.push('search_users', {'query': query});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['results'] as List? ?? [];
      return raw
          .map(
            (r) =>
                UserSearchResult.fromJson(Map<String, dynamic>.from(r as Map)),
          )
          .toList();
    } else {
      final r = _normalizeMap(reply.response);
      if (r['code'] == 'rate_limited') {
        throw PeopleSearchRefused(
          r['message']?.toString() ?? 'Try again in a minute.',
        );
      }
      return [];
    }
  }

  /// THE TOLL before deleting the account: what happens to each event this
  /// person hosts and what leaves other people's events with them. The same
  /// plan the deletion carries out, so the dialog can only say what happens.
  /// null when it could not be read – the dialog then falls back to the
  /// general warning rather than blocking the person.
  Future<Map<String, dynamic>?> deleteAccountPreview() async {
    if (_channel == null || !_joined) return null;
    try {
      final reply = await _channel!.push('delete_account_preview', {}).future;
      if (!reply.isOk) return null;
      final raw = (reply.response as Map)['preview'];
      return raw is Map ? Map<String, dynamic>.from(raw) : null;
    } catch (e) {
      debugPrint('delete_account_preview error: $e');
      return null;
    }
  }

  Future<UserProfile?> getMyProfile() async {
    if (_channel == null || !_joined) return null;

    final push = _channel!.push('get_my_profile', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['profile'];
      if (raw is Map) {
        _myProfile = UserProfile.fromJson(Map<String, dynamic>.from(raw));
        notifyListeners();
      }
      return _myProfile;
    }
    return null;
  }

  /// Account-level "seen the home tour" flag (same contract as
  /// markFirstBuildHintSeen: local state updates immediately, the server call
  /// is idempotent, and a lost ack never re-shows the tour).
  Future<void> markHomeTourSeen() async {
    if (_channel == null || !_joined) return;

    if (_myProfile != null) {
      _myProfile = _myProfile!.copyWith(seenHomeTour: true);
      notifyListeners();
    }

    final push = _channel!.push('mark_home_tour_seen', {});
    try {
      final reply = await push.future;
      if (reply.isOk) {
        final raw = (reply.response as Map)['profile'];
        if (raw is Map) {
          _myProfile = UserProfile.fromJson(Map<String, dynamic>.from(raw));
          notifyListeners();
        }
      }
    } catch (_) {
      // Local state already marked; next getMyProfile corrects drift.
    }
  }

  Future<void> markFirstBuildHintSeen() async {
    if (_channel == null || !_joined) return;

    // Update local state immediately so the popup doesn't re-trigger if
    // the user navigates back home and creates another build before the
    // server roundtrip lands. Idempotent on the server side, so a duplicate
    // call is harmless if the server reply somehow arrives faster than we
    // expect.
    if (_myProfile != null) {
      _myProfile = _myProfile!.copyWith(seenFirstBuildHint: true);
      notifyListeners();
    }

    final push = _channel!.push('mark_first_build_hint_seen', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['profile'];
      if (raw is Map) {
        _myProfile = UserProfile.fromJson(Map<String, dynamic>.from(raw));
        notifyListeners();
      }
    }
    // If it fails, we don't roll back the local state — the user shouldn't
    // see the popup again just because a network blip lost the
    // acknowledgement. Next successful getMyProfile call corrects any
    // server/client drift.
  }

  /// Returns the updated profile on success, or throws on validation error.
  /// field_errors (if present in the reply) are also surfaced via the
  /// exception's message so the settings UI can mark specific fields.
  Future<UserProfile> updateProfile(Map<String, dynamic> updates) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('update_profile', updates);
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['profile'];
      _myProfile = UserProfile.fromJson(Map<String, dynamic>.from(raw as Map));
      notifyListeners();
      return _myProfile!;
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to update profile');
    }
  }

  Future<void> deleteAccount() async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('delete_account', {'confirmation': 'DELETE'});
    final reply = await push.future;

    if (!reply.isOk) {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Could not delete account');
    }
  }

  /// Change — or set for the first time — the signed-in user's password.
  ///
  /// [currentPassword] is required when the account already HAS a password; the
  /// server verifies it before allowing the change. Accounts created via magic
  /// link (no password yet) may set one for the first time with a null/empty
  /// [currentPassword], since the socket token already proves identity. Throws
  /// with the server's message on failure (wrong current password, too short,
  /// etc.). The app's session token survives the change, so the caller stays
  /// signed in.
  Future<void> changePassword({
    required String newPassword,
    String? currentPassword,
  }) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('change_password', {
      'new_password': newPassword,
      if (currentPassword != null && currentPassword.isNotEmpty)
        'current_password': currentPassword,
    });
    final reply = await push.future;

    if (!reply.isOk) {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Could not change password');
    }
  }

  /// Username-only update. Used by the "set username" popup. Behaviorally
  /// identical to updateProfile({"username": value}) but provides a more
  /// honest signature for callers that only care about username.
  Future<UserProfile> setUsername(String username) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('set_username', {'username': username});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = (reply.response as Map)['profile'];
      _myProfile = UserProfile.fromJson(Map<String, dynamic>.from(raw as Map));
      notifyListeners();
      return _myProfile!;
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message']?.toString() ?? 'Failed to set username');
    }
  }

  /// Inline availability check for the settings UI's username field.
  /// Returns true if the username is free (or is the user's current one).
  Future<bool> checkUsernameAvailable(String username) async {
    if (_channel == null || !_joined) return false;

    final push = _channel!.push('check_username_available', {
      'username': username,
    });
    final reply = await push.future;

    if (reply.isOk) {
      return (reply.response as Map)['available'] == true;
    }
    return false;
  }

  Future<void> listInvites() => _tracked('invites', _listInvitesRead());

  Future<void> _listInvitesRead() async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('list_invites', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = reply.response as Map;
      _receivedInvites = List<Map<String, dynamic>>.from(raw['received'] ?? []);
      _sentInvites = List<Map<String, dynamic>>.from(raw['sent'] ?? []);
      _markLoaded('invites');
      // Hints (the "new invite" dots) track PENDING invites only — resolved
      // invites persist in the list as timeline history and must not pin a
      // stale dot.
      _receivedInviteHints.removeWhere(
        (key) => !_receivedInvites.any(
          (invite) =>
              invite['status'] == 'pending' &&
              _invitePersonKey(invite, true) == key,
        ),
      );
      _sentInviteHints.removeWhere(
        (key) => !_sentInvites.any(
          (invite) => _invitePersonKey(invite, false) == key,
        ),
      );
      notifyListeners();
    }
  }

  Future<void> respondToInvite(int inviteId, String response) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('respond_invite', {
      'invite_id': inviteId,
      'response': response,
    });
    final reply = await push.future;

    if (reply.isOk) {
      await listInvites();
      if (response == 'accepted')
        await listBuilds(); // Refresh apps so the shared one appears
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message'] ?? 'Failed to respond to invite');
    }
  }

  /// UX-AUDIT-2 H2: answer an invitation in one tap – going | maybe | no.
  /// Joins the event and records the answer through the one RSVP write.
  /// Returns the reply: `rsvp_error` is set when they joined but the answer
  /// itself was refused (full, closed), so the caller can open the page.
  Future<Map<String, dynamic>> answerInvite(int inviteId, String answer) async {
    if (_channel == null || !_joined) {
      throw Exception('Not connected – try again in a moment.');
    }

    final reply = await _channel!.push('respond_invite', {
      'invite_id': inviteId,
      'answer': answer,
    }).future;

    final r = _normalizeMap(reply.response);
    if (!reply.isOk) {
      throw Exception(r['message'] ?? 'That answer didn\'t go through.');
    }

    await listInvites();
    await listBuilds();
    return r;
  }

  // ====================================================================
  // NOTIFICATIONS (ADDED SECTION)
  // ====================================================================

  Future<void> listNotificationRules() async {
    if (_channel == null || !_joined) return;
    final push = _channel!.push('list_notification_rules', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = reply.response as Map;
      _notifications = List<Map<String, dynamic>>.from(raw['rules'] ?? []);
      notifyListeners();
    }
  }

  /// Pause or resume a rule. The rule (and its history) survives; it just
  /// stops/starts being evaluated. Updates the local list in place.
  Future<void> setNotificationRuleEnabled(int ruleId, bool enabled) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('set_notification_rule_enabled', {
      'rule_id': ruleId,
      'enabled': enabled,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));

    if (reply.isOk) {
      final r = _normalizeMap(reply.response);
      final updated = Map<String, dynamic>.from(r['rule'] as Map? ?? {});
      final i = _notifications.indexWhere((n) => n['id'] == ruleId);
      if (i != -1 && updated.isNotEmpty) _notifications[i] = updated;
      notifyListeners();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message'] ?? 'Could not update alert');
    }
  }

  // ---- In-app automations (scheduled actions + date reminders) ------------
  // These are the app's BAKED automations (not notification monitors). The
  // panel reads/edits them per-build, so these return the fresh map rather than
  // holding service-level state.

  /// Unified natural-language add. The server classifies the request and either
  /// creates a monitor, a scheduled action, or a date reminder. Returns the
  /// reply map (includes "kind"/"status"/"summary"). If the request needs data
  /// this app doesn't track, it throws with a message pointing to global
  /// Notifications on the home screen.
  Future<Map<String, dynamic>> addAutomation(
    int buildId,
    String prompt, {
    int? tzOffset,
    List<String>? channels,
    // The suggested chip this request started from, for discovery telemetry.
    String? suggestion,
    // Origin surface override ('assistant' for assistant handoffs; null =
    // the default automation_chip attribution).
    String? source,
  }) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('add_automation', {
      'build_id': buildId,
      'prompt': prompt,
      'tz_offset': tzOffset ?? DateTime.now().timeZoneOffset.inMinutes,
      if (channels != null) 'channels': channels,
      if (suggestion != null && suggestion.isNotEmpty)
        'suggestion': suggestion,
      if (source != null && source.isNotEmpty) 'source': source,
    }, const Duration(seconds: 20));
    final reply = await push.future.timeout(const Duration(seconds: 20));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not add that automation');
  }

  /// Suggested automation prompts for a build — deterministic chips computed
  /// server-side from what the app contains. Empty on any failure.
  Future<List<String>> automationSuggestions(int buildId) async {
    if (_channel == null || !_joined) return const [];
    try {
      final push = _channel!.push('automation_suggestions', {
        'build_id': buildId,
      });
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final raw = (reply.response as Map)['suggestions'];
        if (raw is List) return raw.map((s) => s.toString()).toList();
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Natural-language notification creation from the global Notifications
  /// screen. This is intentionally buildless: it reuses the server-side
  /// notification pipeline, but does not attach the request to a mini app.
  /// Manually test-fire a notification rule with LIVE data (runs the real
  /// fire path: state write + effects + delivery). Returns null on success,
  /// or a human error message.
  Future<String?> runRuleNow(int ruleId) async {
    if (_channel == null || !_joined) return 'Not connected';
    final push = _channel!.push('run_rule_now', {'rule_id': ruleId}, const Duration(seconds: 20));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 20));
      if (reply.isOk) return null;
      final msg = (reply.response is Map)
          ? reply.response['message']?.toString()
          : null;
      return msg ?? "Couldn't run that alert.";
    } catch (_) {
      return "Couldn't run that alert.";
    }
  }



  /// Save the push do-not-disturb window server-side. [start]/[end] are
  /// "HH:MM" local wall-clock; the device's CURRENT utc offset rides along
  /// so the server can evaluate the window without a tz database.
  Future<bool> setQuietHours({
    required bool enabled,
    required String start,
    required String end,
  }) async {
    final ch = _channel;
    if (ch == null || !_joined) return false;
    try {
      final reply = await ch.push('set_quiet_hours', {
        'quiet_hours': {
          'enabled': enabled,
          'start': start,
          'end': end,
          'utc_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
        },
      }).future.timeout(const Duration(seconds: 10));
      return reply.isOk;
    } catch (e) {
      debugPrint('set_quiet_hours error: $e');
      return false;
    }
  }

  /// Fetch the app's automations: {"scheduled": [...], "reminders": [...]}.
  /// Owner-only on the server.
  Future<Map<String, dynamic>> listAutomations(int buildId) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('list_automations', {'build_id': buildId});
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not load automations');
  }

  /// Cancel a pending one-shot reminder. Returns the refreshed automations map.
  Future<Map<String, dynamic>> cancelOneOff(int buildId, String id) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('cancel_one_off', {
      'build_id': buildId,
      'id': id,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not cancel reminder');
  }


  /// Delete one automation. kind: "scheduled" | "reminder" | "condition" |
  /// "once". AST-derived kinds are soft-deleted server-side (disabled + hidden,
  /// surviving re-syncs); one-offs are removed outright. Returns the refreshed
  /// automations map.
  Future<Map<String, dynamic>> deleteAutomation(
    int buildId,
    String kind,
    String id,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('delete_automation', {
      'build_id': buildId,
      'kind': kind,
      'id': id,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not delete automation');
  }

  // ---- Direct messages (1:1, community members only) ----------------------

  /// Send a private message. Returns the created message map. Server-side this
  /// is gated to people you're connected with in your community.
  Future<Map<String, dynamic>> sendDirectMessage(
    int toUserId,
    String body,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('send_dm', {
      'to_user_id': toUserId,
      'body': body,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not send message');
  }

  /// Load the conversation with [userId] (oldest first) and mark it read.
  Future<List<Map<String, dynamic>>> listDmThread(int userId) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('list_dm_thread', {'user_id': userId});
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) {
      _dmUnread[userId] = 0;
      notifyListeners();
      final raw = _normalizeMap(reply.response);
      return List<Map<String, dynamic>>.from(raw['messages'] ?? []);
    }
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not load messages');
  }

  /// Load unread DM counts (total + per-peer) so badges reflect messages that
  /// arrived while the app was closed, not just live ones.
  Future<void> listDmUnread() async {
    if (_channel == null || !_joined) return;
    final push = _channel!.push('list_dm_unread', {});
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) {
      final raw = _normalizeMap(reply.response);
      final byUser = _normalizeMap(raw['by_user']);
      _dmUnread.clear();
      byUser.forEach((k, v) {
        final id = int.tryParse(k.toString());
        final count = (v is num) ? v.toInt() : int.tryParse('$v') ?? 0;
        if (id != null) _dmUnread[id] = count;
      });
      notifyListeners();
    }
  }

  /// Correct a direct message you sent. Returns null on success, an error
  /// sentence otherwise. Nothing is sent again; both threads get the new
  /// words, marked edited, through `dm_edited`.
  Future<String?> editDm(int id, String body) async {
    if (_channel == null || !_joined) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('edit_dm', {'id': id, 'body': body})
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (reply.isOk) {
        final message = r['message'];
        if (message is Map && !_dmEditedController.isClosed) {
          _dmEditedController.add(_normalizeMap(message));
        }
        return null;
      }
      return (r['message'] ?? "Couldn't save that.").toString();
    } catch (e) {
      debugPrint('edit_dm error: $e');
      return "Couldn't save that.";
    }
  }

  // A host corrected a message this person got: replace the in-app copy's
  // words and data, field by field (NotificationItem has no copyWith, and a
  // field left out here is a field silently dropped).
  void _onNotificationEdited(Map<String, dynamic> payload) {
    final id = payload['id'];
    if (id is! num) return;
    final idx = _alertDeliveries.indexWhere((n) => n.id == id.toInt());
    if (idx == -1) return;
    final o = _alertDeliveries[idx];
    final data = payload['data'];
    _alertDeliveries[idx] = NotificationItem(
      id: o.id,
      ruleId: o.ruleId,
      buildId: o.buildId,
      buildTitle: o.buildTitle,
      topic: o.topic,
      message: payload['message']?.toString() ?? o.message,
      data: data is Map ? _normalizeMap(data) : o.data,
      insertedAt: o.insertedAt,
      readAt: o.readAt,
    );
    notifyListeners();
  }

  /// Take back a direct message you sent. Returns null on success, an error
  /// sentence otherwise. Both threads lose it through `dm_deleted`.
  Future<String?> deleteDm(int id) async {
    if (_channel == null || !_joined) return 'Not connected.';
    try {
      final reply = await _channel!.push('delete_dm', {'id': id}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (reply.isOk || r['code'] == 'not_found') {
        if (!_dmDeletedController.isClosed) _dmDeletedController.add(id);
        return null;
      }
      return (r['message'] ?? "Couldn't delete that.").toString();
    } catch (e) {
      debugPrint('delete_dm error: $e');
      return "Couldn't delete that.";
    }
  }

  /// Report a direct message you received, with an optional reason (the same
  /// closed list as the event chat). It is hidden for you at once.
  Future<String?> reportDm(int id, {String? reason}) async {
    if (_channel == null || !_joined) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('report_dm', {'id': id, if (reason != null) 'reason': reason})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        if (!_dmDeletedController.isClosed) _dmDeletedController.add(id);
        return null;
      }
      final r = _normalizeMap(reply.response);
      return (r['message'] ?? "Couldn't send that.").toString();
    } catch (e) {
      debugPrint('report_dm error: $e');
      return "Couldn't send that.";
    }
  }

  /// Mark the conversation with [userId] as read (clears its unread badge).
  Future<void> markDmRead(int userId) async {
    _dmUnread[userId] = 0;
    notifyListeners();
    if (_channel == null || !_joined) return;
    final push = _channel!.push('mark_dm_read', {'user_id': userId});
    await push.future.timeout(const Duration(seconds: 10));
  }

  /// Pause/resume one automation. kind: "scheduled" | "reminder".
  /// Returns the refreshed automations map.
  Future<Map<String, dynamic>> setAutomationEnabled(
    int buildId,
    String kind,
    String id,
    bool enabled,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('set_automation_enabled', {
      'build_id': buildId,
      'kind': kind,
      'id': id,
      'enabled': enabled,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not update automation');
  }

  /// Retime one automation (run cadence for scheduled, lead time for
  /// reminders), in minutes. Returns the refreshed automations map.
  Future<Map<String, dynamic>> setAutomationCadence(
    int buildId,
    String kind,
    String id,
    int minutes,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('set_automation_cadence', {
      'build_id': buildId,
      'kind': kind,
      'id': id,
      'minutes': minutes,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not update automation');
  }

  /// Put a scheduled automation on a daily clock time. [atMinute] is minutes
  /// since local midnight; [tzOffset] is the device UTC offset in minutes.
  Future<Map<String, dynamic>> setAutomationTime(
    int buildId,
    String id,
    int atMinute,
    int tzOffset,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('set_automation_time', {
      'build_id': buildId,
      'id': id,
      'at_minute': atMinute,
      'tz_offset': tzOffset,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not update automation');
  }

  /// Preview an automation: the server sends its notification to you and
  /// nothing else — no state writes, no messages to anyone else. Returns how
  /// many notifications it sent; throws with a user-facing message when the
  /// automation has none to preview.
  Future<int> testAutomation(int buildId, String kind, String id) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('test_automation', {
      'build_id': buildId,
      'kind': kind,
      'id': id,
    }, const Duration(seconds: 15));
    final reply = await push.future.timeout(const Duration(seconds: 15));
    if (reply.isOk) {
      final r = _normalizeMap(reply.response);
      return (r['sent'] as num?)?.toInt() ?? 0;
    }
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not test that automation');
  }

  /// Where an automation's notifications go. Send only the opt-ins ("email",
  /// "push") — in-app is always on and the server normalizes it back in, so it
  /// can never be switched off and leave a fired alert with no trace.
  Future<Map<String, dynamic>> setAutomationChannels(
    int buildId,
    String kind,
    String id,
    List<String> channels,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');
    final push = _channel!.push('set_automation_channels', {
      'build_id': buildId,
      'kind': kind,
      'id': id,
      'channels': channels,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));
    if (reply.isOk) return Map<String, dynamic>.from(reply.response as Map);
    final r = _normalizeMap(reply.response);
    throw Exception(r['message'] ?? 'Could not update delivery');
  }

  /// STRUCTURED edit: cadence / labels / threshold clauses only. The server
  /// rejects anything else (topic, target, params are immutable on an
  /// existing rule). Check the rule's `editable` map before offering fields.
  Future<Map<String, dynamic>> updateNotificationRule(
    int ruleId,
    Map<String, dynamic> attrs,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('update_notification_rule', {
      'rule_id': ruleId,
      ...attrs,
    });
    final reply = await push.future.timeout(const Duration(seconds: 10));

    if (reply.isOk) {
      final r = _normalizeMap(reply.response);
      final updated = Map<String, dynamic>.from(r['rule'] as Map? ?? {});
      final i = _notifications.indexWhere((n) => n['id'] == ruleId);
      if (i != -1 && updated.isNotEmpty) _notifications[i] = updated;
      notifyListeners();
      return updated;
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message'] ?? 'Could not update alert');
    }
  }

  /// SEMANTIC edit: free-text change request, re-translated by the LLM and
  /// applied in place. Only offered when the rule's editable.semantic is true.
  /// Throws with a user-facing message on topic_change / not_editable.
  Future<Map<String, dynamic>> editNotificationRulePrompt(
    int ruleId,
    String prompt,
  ) async {
    if (_channel == null || !_joined) throw Exception('Not connected');

    final push = _channel!.push('edit_notification_rule_prompt', {
      'rule_id': ruleId,
      'prompt': prompt,
    }, const Duration(seconds: 20));
    final reply = await push.future.timeout(const Duration(seconds: 20));

    if (reply.isOk) {
      final r = _normalizeMap(reply.response);
      final updated = Map<String, dynamic>.from(r['rule'] as Map? ?? {});
      final i = _notifications.indexWhere((n) => n['id'] == ruleId);
      if (i != -1 && updated.isNotEmpty) _notifications[i] = updated;
      notifyListeners();
      return updated;
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message'] ?? 'Could not edit alert');
    }
  }

  Future<void> deleteNotificationRule(int ruleId) async {
    if (_channel == null || !_joined) return;

    final push = _channel!.push('delete_notification_rule', {
      'rule_id': ruleId,
    });
    final reply = await push.future;

    if (reply.isOk) {
      _notifications.removeWhere((n) => n['id'] == ruleId);
      notifyListeners();
    } else {
      final r = _normalizeMap(reply.response);
      throw Exception(r['message'] ?? 'Failed to delete rule');
    }
  }

  /// Mark alerts for one specific build as read. Called when the user opens
  /// the per-app notifications dialog inside that miniapp. We subtract from
  /// the global counter rather than zero it, so opening one app's menu doesn't
  /// wipe out the badge for unread alerts from other apps.
  void markBuildRead(int buildId) {
    final wasUnread = _unreadByBuild[buildId] ?? 0;
    if (wasUnread == 0) return;

    // RUN-IT-PLAN part 2, §B: tell the SERVER. This used to clear only the
    // counters below, so the rows stayed unread and the next refresh rebuilt
    // the badge from them. Fire-and-forget: the counters are the UI's answer
    // now, and a failed write costs one badge that comes back, as before.
    if (_channel != null && _joined) {
      _channel!.push('mark_build_read', {'build_id': buildId});
    }
    final now = DateTime.now();
    _alertDeliveries = [
      for (final n in _alertDeliveries)
        n.buildId == buildId && n.isUnread ? n.copyWith(readAt: now) : n,
    ];

    _unreadByBuild.remove(buildId);
    _unreadCount = (_unreadCount - wasUnread).clamp(
      0,
      double.maxFinite.toInt(),
    );
    notifyListeners();
  }

  // ====================================================================
  // PUSH HANDLERS
  // ====================================================================

  /// The app just got its real name and emoji, mid-build.
  ///
  /// The server writes them as soon as intake returns (a couple of seconds in)
  /// specifically so the launcher can show them while generation continues —
  /// but that write never notified anyone, so the tile sat on the ⏳ placeholder
  /// until the whole build landed. The payload is a full build summary, so the
  /// row is swapped wholesale rather than patched field by field; `generating`
  /// still comes from the server's own status, so the timer keeps running.
  // === THE EVENT'S SHARE CARD WHILE IT IS BEING BUILT ===
  //
  // The card is rendered by the server from the signed image route, so there is
  // ONE composition of it and this end only ever loads a picture. It changes
  // twice during a build — the artwork lands, then the page lands and the whole
  // card repaints into the event's real theme — and the route sets a 15-minute
  // cache-control, so a second load of the same URL would serve the first
  // picture back. The version counter is what makes each beat a different URL.
  // CREATE-PLAN §3 — AN EVENT'S SETUP FACTS while it is being made, as the
  // server's own table (`Autogenesis.EventFacts`). Keyed by build because a
  // host can leave the wait screen, start another event and come back.
  //
  // NOT ON `Build`: these arrive on their own push and their own reply, for
  // exactly one build at a time, and putting them on the model would put them
  // on every row of every home load.
  final Map<int, Map<String, dynamic>> _buildFacts = {};

  /// The setup facts for a build being made, or null before intake answers.
  Map<String, dynamic>? factsFor(int buildId) => _buildFacts[buildId];

  final Map<int, String> _cardUrls = {};
  final Map<int, int> _cardVersion = {};

  // WHICH beat the card is on, so the wait screen can say what is happening
  // rather than guess it from the picture changing. 'named' (intake wrote the
  // real title), 'artwork' (the motif landed), 'ready' (the page exists).
  final Map<int, String> _cardBeat = {};

  /// The last thing that changed this build's card, or null before anything has.
  String? cardBeatFor(int buildId) => _cardBeat[buildId];

  /// The build's share-card URL, versioned so each beat defeats the HTTP cache.
  /// Null until the create reply carries it (or for a build made elsewhere).
  String? cardUrlFor(int buildId) {
    final url = _cardUrls[buildId];
    if (url == null) return null;
    final v = _cardVersion[buildId] ?? 0;
    return url.contains('?') ? '$url&v=$v' : '$url?v=$v';
  }

  // A still-building row carries its card URL on the list payload too, so a
  // host who leaves the wait and taps the row again (or reloads) can get back
  // to the same picture. putIfAbsent, never overwrite: the URL is deterministic
  // and the version counter beside it is the part that must survive.
  void _absorbCards(List raw) {
    _absorbRowFacts(raw);
    for (final row in raw) {
      if (row is! Map) continue;
      final id = row['id'];
      final card = row['card'];
      if (id is int && card is String && card.isNotEmpty) {
        _cardUrls.putIfAbsent(id, () => card);
      }
    }
  }

  /// A new picture at the SAME stage.
  ///
  /// A pick changes what the card looks like, not what the build is doing —
  /// so it must not move the beat. Bumping through `_bumpCard` would have the
  /// wait screen announce "Building the page" again on an event whose page had
  /// already landed, and re-announce a stage it had passed.
  void _repaintCard(int buildId) {
    if (!_cardUrls.containsKey(buildId)) return;
    _cardVersion[buildId] = (_cardVersion[buildId] ?? 0) + 1;
  }

  void _bumpCard(int buildId, String beat) {
    _cardBeat[buildId] = beat;
    if (!_cardUrls.containsKey(buildId)) return;
    _cardVersion[buildId] = (_cardVersion[buildId] ?? 0) + 1;
  }

  /// The setup facts as they ride a BUILD ROW (`build_summary` carries them
  /// while a build is generating, exactly like the card URL) — which is what a
  /// wait screen re-entered from the rail, or after a reload, has instead of
  /// the push it missed.
  void _absorbRowFacts(List raw) {
    for (final r in raw) {
      if (r is! Map) continue;
      final id = r['id'];
      final facts = r['facts'];
      if (id is int && facts is List) {
        _buildFacts[id] = {
          'build_id': id,
          'facts': facts,
          // WAIT-SCREEN FORM: the whole form rides the row the same way.
          if (r['form'] is List) 'form': r['form'],
        };
      }
    }
  }

  void _absorbFacts(dynamic payload) {
    if (payload is! Map) return;
    final id = payload['build_id'];
    if (id is! int) return;
    _buildFacts[id] = Map<String, dynamic>.from(payload);
  }

  /// CREATE-PLAN §3 — one correction from the wait screen's confirm.
  ///
  /// Goes through `set_build_facts`, which is the same whitelist and the same
  /// writer the create sheet and the gallery clone use. Returns null on
  /// success, or a sentence to show; the fresh facts land on the service
  /// either way, so a caller only has to repaint.
  Future<String?> setBuildFacts(
    int buildId, {
    Map<String, dynamic>? timeShape,
    String? audience,
    Map<String, dynamic>? details,
    bool? placeVote,
    List<String> cohostEmails = const [],
    // WAIT-SCREEN FORM: facts to take back ("no end time after all").
    List<String> clear = const [],
    // GROUP-PICKS: asked when these facts would take a vote away that people
    // have already answered. True resends with the host's go-ahead; false
    // (or no callback) leaves everything as it was.
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
    // TIME-SHAPE-PLAN §3: the server re-declares a SHAPE here only while the
    // event is still fresh; once people know it, the refusal comes back as
    // `shape_locked` and the change belongs to Settings. Given, this runs
    // instead of returning the refusal's sentence, so the caller can offer
    // the door rather than a dead end.
    VoidCallback? onShapeLocked,
    // CALLS-PLAN §3.2: have Mimi make the event's Zoom meeting.
    bool createCall = false,
    // SAVED PLACES: one of the host's places by id (the server fills it in),
    // how the place was set, and "Save to my places".
    int? placeId,
    String? placeHow,
    Map<String, dynamic>? savePlace,
    // The Name chip (owner, Sep 26 2026).
    String? name,
  }) async {
    if (_channel == null || !_joined) return 'Not connected';

    final payload = <String, dynamic>{'build_id': buildId};
    if (name != null && name.trim().isNotEmpty) payload['name'] = name.trim();
    if (placeId != null) payload['place_id'] = placeId;
    if (placeHow != null) payload['place_how'] = placeHow;
    if (savePlace != null) payload['save_place'] = savePlace;
    if (timeShape != null) payload['time_shape'] = timeShape;
    if (audience != null) payload['audience'] = audience;
    if (details != null && details.isNotEmpty) payload['details'] = details;
    if (placeVote != null) payload['place_vote'] = placeVote;
    if (cohostEmails.isNotEmpty) payload['cohost_emails'] = cohostEmails;
    if (clear.isNotEmpty) payload['clear'] = clear;
    if (createCall) payload['create_call'] = true;

    try {
      var reply = await _channel!.push('set_build_facts', payload).future;

      if (!reply.isOk) {
        final r = reply.response;
        if (r is Map && r['code'] == 'votes_cast') {
          final ok = confirmVoteRemoval != null &&
              await confirmVoteRemoval(
                '${r['kind']}',
                (r['votes'] as num?)?.toInt() ?? 0,
              );
          if (!ok) return null;
          payload['confirm_retract'] = true;
          reply = await _channel!.push('set_build_facts', payload).future;
        }
      }

      if (!reply.isOk) {
        final r = reply.response;
        if (r is Map && r['code'] == 'shape_locked' && onShapeLocked != null) {
          onShapeLocked();
          return null;
        }
        return (r is Map && r['message'] is String)
            ? r['message'] as String
            : "That didn't save";
      }

      final res = reply.response as Map;
      _absorbFacts(res['facts']);

      // The row too: the rail's card carries the day and the place, and the
      // host has just changed one of them.
      final b = res['build'];
      if (b is Map) {
        final build = Build.fromJson(Map<String, dynamic>.from(b));
        final i = _builds.indexWhere((x) => x.id == build.id);
        if (i >= 0) _builds = [..._builds]..[i] = build;
      }

      notifyListeners();
      // A place saved on the way, or one just used: the list and its order
      // (the most recently used first) are the server's.
      if (savePlace != null || placeId != null || details?['location'] != null) {
        unawaited(listPlaces());
      }
      return null;
    } catch (e) {
      return "That didn't save";
    }
  }

  /// LET MIMI HANDLE IT ALL from the create wait screen (Sep 17 2026) – the
  /// same shortcut as the desk's, for the one screen with no event channel
  /// yet. Null on success, else the server's sentence.
  Future<String?> mimiHandleAll(int buildId) async {
    if (_channel == null || !_joined) return 'Not connected';
    try {
      final reply = await _channel!
          .push('mimi_handle_all', {'build_id': buildId, 'door': 'create'}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      final r = reply.response;
      return (r is Map && r['message'] is String) ? r['message'] as String : "Couldn't hand that over";
    } catch (e) {
      return "Couldn't hand that over";
    }
  }

  /// The shortcut's preview: what guests may get from Mimi on this event.
  Future<List<Map<String, dynamic>>> mimiHandleAllPreview(int buildId) async {
    if (_channel == null || !_joined) return const [];
    try {
      final reply = await _channel!
          .push('mimi_handle_all_preview', {'build_id': buildId})
          .future
          .timeout(const Duration(seconds: 10));
      final r = reply.response;
      final raw = r is Map ? r['messages'] : null;
      if (!reply.isOk || raw is! List) return const [];
      return raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (e) {
      return const [];
    }
  }

  void _onBuildArtwork(Message message) {
    final payload = message.payload;
    final id = payload is Map ? payload['build_id'] : null;
    if (id is! int) return;
    _bumpCard(id, 'artwork');
    // MEDIA-AUDIT U1: fetch the tile again, so a row still building (and every
    // card) shows the drawing that just landed. The old tile stays until the
    // new one replaces it – no flash back to the emoji.
    _askedArchiveArt.remove(id);
    unawaited(listArchiveArt([id]));
    notifyListeners();
  }

  void _onBuildLabeled(Message message) {
    final raw = message.payload is Map ? message.payload['build'] : null;
    if (raw is! Map) return;
    _absorbCards([raw]);
    // CREATE-PLAN §3: intake has just read the sentence, so this is the first
    // moment there is anything to confirm.
    _absorbFacts(message.payload is Map ? message.payload['facts'] : null);
    final labeled = Build.fromJson(Map<String, dynamic>.from(raw));
    // Intake just named the event, and the card draws its title — until now it
    // was showing the person's own words back. That is a new picture.
    _bumpCard(labeled.id, 'named');
    final i = _builds.indexWhere((b) => b.id == labeled.id);
    if (i < 0) return;
    _builds = [..._builds]..[i] = labeled;
    notifyListeners();
  }

  /// Generation paused: the server needs one answer ("who will use this
  /// app?") before spending build tokens. Same wholesale row swap as
  /// build_labeled — the payload build carries pendingQuestion, which flips
  /// the tile into its "needs your answer" state — plus a consumable id so
  /// HomeScreen can raise the chip sheet immediately if the user is watching.
  void _onBuildQuestion(Message message) {
    final raw = message.payload is Map ? message.payload['build'] : null;
    if (raw is! Map) return;
    final questioned = Build.fromJson(Map<String, dynamic>.from(raw));
    final i = _builds.indexWhere((b) => b.id == questioned.id);
    if (i >= 0) {
      _builds = [..._builds]..[i] = questioned;
    } else {
      _builds = [questioned, ..._builds];
    }
    _lastQuestionedBuildId = questioned.id;
    notifyListeners();
  }

  /// Answer a pending build question. choice is one of the option ids or
  /// "auto" ("You choose"). On success the server swaps the tile back to its
  /// building state (build_labeled) and generation resumes. Returns true when
  /// the answer landed; false when the timed fallback already proceeded (the
  /// app is simply building — not an error worth surfacing loudly).
  Future<bool> answerBuildQuestion(int buildId, String choice) async {
    if (_channel == null) return false;
    final push = _channel!.push('answer_build_question', {
      'build_id': buildId,
      'choice': choice,
    });
    try {
      final resp = await push.future;
      if (resp.isOk) {
        final raw = (resp.response as Map?)?['build'];
        if (raw is Map) {
          final updated = Build.fromJson(Map<String, dynamic>.from(raw));
          final i = _builds.indexWhere((b) => b.id == updated.id);
          if (i >= 0) {
            _builds = [..._builds]..[i] = updated;
            notifyListeners();
          }
        }
        return true;
      }
      // no_pending_question → the fallback already resumed; refresh the list
      // so the tile drops its "needs your answer" state.
      listBuilds();
      return false;
    } catch (_) {
      return false;
    }
  }

  void _onBuildComplete(Message message) {
    debugPrint('UserChannel: build_complete received');
    _generating = false;
    _generatingError = null;

    final payload = message.payload;
    if (payload is Map && payload['build'] is Map) {
      final buildJson = Map<String, dynamic>.from(payload['build'] as Map);
      final id = buildJson['id'];
      if (id is int) {
        _lastCompletedBuildId = id;
        // The page exists, so the card can finally read the event's own theme
        // (its accent comes out of the stored AST) and the artwork repaints
        // with it. The last beat of the wait.
        _bumpCard(id, 'ready');
      }
    }

    listBuilds(); // also notifies
    // A suggestion row steps aside once its event exists (Occasions.drop_taken,
    // owner Oct 1 2026) – re-read so it leaves now, not on the next visit.
    unawaited(listOccasions());
  }

  void _onBuildFailed(Message message) {
    final payload = Map<String, dynamic>.from(message.payload ?? {});
    _generating = false;
    _generatingError =
        payload['error']?.toString() ?? 'Something went wrong making this event – try again.';
    final id = payload['build_id'];
    _failedBuildId = id is int ? id : int.tryParse('$id');
    _failedRetryable = payload['retryable'] == true;
    _generatingErrorSeq++;
    debugPrint('UserChannel: build_failed: $_generatingError');
    listBuilds();
  }

  void _onEvolutionComplete(Message message) {
    debugPrint('UserChannel: evolution_complete received');
    final payload = _normalizeMap(message.payload);
    if (payload['build'] is Map) {
      final doneId = payload['build']['id'];
      _evolvingBuilds.remove(doneId);
      if (doneId is int) {
        _evolvePhases.remove(doneId);
        _evolveExpiry.remove(doneId)?.cancel();
      }
    }
    listBuilds();
  }

  void _onEvolutionFailed(Message message) {
    final payload = Map<String, dynamic>.from(message.payload ?? {});
    final failedId = payload['build_id'];
    _evolvingBuilds.remove(failedId);
    if (failedId is int) {
      _evolvePhases.remove(failedId);
      _evolveExpiry.remove(failedId)?.cancel();
    }
    debugPrint('UserChannel: evolution_failed: ${payload['error']}');
    listBuilds();
  }

  StreamSubscription? _buildJoinedSub;

  void _onNewInvite(Message message) {
    debugPrint('UserChannel: new_invite received');
    final payload = _normalizeMap(message.payload);
    final invite = _normalizeMap(payload['invite']);
    final key = _invitePersonKey(invite, true);
    if (key != null) _receivedInviteHints.add(key);
    listInvites();
  }

  void _onNewDm(Message message) {
    final payload = _normalizeMap(message.payload);
    final myId = _myProfile?.id;
    final senderId = payload['sender_id'];
    // Bump the unread badge only for messages we received (not our own echoes).
    if (senderId is int && senderId != myId) {
      _dmUnread[senderId] = (_dmUnread[senderId] ?? 0) + 1;
    }
    if (!_dmController.isClosed) _dmController.add(payload);
    notifyListeners();
  }

  void _onNotificationDelivered(Message message) {
    final payload = _normalizeMap(message.payload);
    debugPrint('🔔 LIVE BACKGROUND ALERT FIRED: $payload');

    final hasId = payload['id'] is int;

    NotificationItem? item;
    if (hasId) {
      final delivered = NotificationItem.fromJson(payload);
      item = delivered;

      final existingIdx = _alertDeliveries.indexWhere(
        (n) => n.id == delivered.id,
      );
      if (existingIdx == -1) {
        _alertDeliveries.insert(0, delivered);
        if (_alertDeliveries.length > 200) {
          _alertDeliveries = _alertDeliveries.sublist(0, 200);
        }
      }
    }

    final isUnread = item?.isUnread ?? payload['read_at'] == null;
    if (isUnread) {
      _unreadCount += 1;
      final buildId = payload['build_id'];
      if (buildId is int) {
        _unreadByBuild[buildId] = (_unreadByBuild[buildId] ?? 0) + 1;
      }
    }

    listNotificationRules();
    notifyListeners();
  }

  // ====================================================================
  // INTERNAL
  // ====================================================================

  Map<String, dynamic> _normalizeMap(dynamic input) {
    if (input == null) return {};
    if (input is! Map) return {};
    return input.map((k, v) => MapEntry(k.toString(), v));
  }

  String? _invitePersonKey(Map<String, dynamic> invite, bool received) {
    final user = _normalizeMap(invite[received ? 'sender' : 'receiver']);
    final id = (user['id'] as num?)?.toInt();
    if (id != null) return 'user:$id';

    final email = invite[received ? 'sender_email' : 'receiver_email']
        ?.toString();
    if (email != null && email.isNotEmpty) return 'email:$email';
    return null;
  }

  Future<void> _cancelSubscriptions() async {
    await _buildCompleteSub?.cancel();
    await _buildLabeledSub?.cancel();
    await _buildArtworkSub?.cancel();
    await _buildQuestionSub?.cancel();
    await _buildUpdatingSub?.cancel();
    await _buildFailedSub?.cancel();
    await _evolutionCompleteSub?.cancel();
    await _evolutionFailedSub?.cancel();
    await _newInviteSub?.cancel();
    await _buildJoinedSub?.cancel();
    await _notificationDeliveredSub?.cancel();
    await _friendRequestReceivedSub?.cancel();
    await _friendRequestAcceptedSub?.cancel();
    await _friendRemovedSub?.cancel();
    await _activityEventSub?.cancel();
    await _activityReactionSub?.cancel();
    await _msgUnreadSub?.cancel();
    await _houseLookSub?.cancel();
    await _newDmSub?.cancel();
    await _dmDeletedSub?.cancel();
    await _dmEditedSub?.cancel();
    await _notificationEditedSub?.cancel();
  }

  @override
  Future<void> dispose() async {
    FunnelClient.instance.detach();
    if (identical(active, this)) active = null;
    _disposed = true;
    // Stall-escape timers for evolving markers — cancel so none fires (and
    // notifies) after dispose.
    for (final t in _evolveExpiry.values) {
      t.cancel();
    }
    _evolveExpiry.clear();
    _socketClient.removeListener(_onSocketChange);
    await _cancelSubscriptions();
    if (!_dmController.isClosed) await _dmController.close();
    if (!_dmDeletedController.isClosed) await _dmDeletedController.close();
    if (!_dmEditedController.isClosed) await _dmEditedController.close();
    if (_joined) {
      try {
        await _channel?.leave().future;
      } catch (_) {}
    }
    super.dispose();
  }
}
