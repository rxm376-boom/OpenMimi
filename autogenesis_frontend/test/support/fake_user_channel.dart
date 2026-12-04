// A USERCHANNELSERVICE FOR DEVICE TESTS (RENDER-PLAN part 2).
//
// The real service's constructor connects nothing: it only listens to a guest
// socket that never notifies, and every read it would push returns early
// while it is not joined. So a subclass is safe to construct. What it cannot
// do is hold DATA — every list and count sits on a private field — so each
// getter a screen reads is overridden here with a public field a test sets.
//
// Add a getter here when a new screen reads one; do not reach for the private
// fields.

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/models/friend.dart';
import 'package:autogenesis_frontend/models/notification_item.dart';
import 'package:autogenesis_frontend/models/template.dart';
import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/services/user_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';

class FakeUserChannel extends UserChannelService {
  FakeUserChannel({int userId = 1})
      : super(socketClient: SocketClient.guest('surfaces'), userId: userId);

  UserProfile? profile;
  List<Build> buildList = [];
  List<AppTemplate> templateList = [];
  List<NotificationItem> deliveries = [];
  List<Map<String, dynamic>> rules = [];
  List<FriendRequest> requests = [];
  List<Friend> friendList = [];
  List<Map<String, dynamic>> invites = [];
  List<Map<String, dynamic>> activity = [];
  @override
  Map<int, int> unreadByBuild = {};
  Map<int, int> messagesUnreadByBuild = {};
  int unread = 0;

  @override
  UserProfile? get myProfile => profile;

  /// The fake's lists are what the server answered: read, from the start.
  @override
  bool get openDecisionsRead => true;

  /// TEAMS-PLAN §2: what a team's page reads (`team`), and its empty looks
  /// and places – the calls a TeamScope makes through [hostPush].
  Map<String, dynamic>? teamDetail;

  @override
  Future<Map<String, dynamic>> hostPush(String event, Map<String, dynamic> payload) async => switch (event) {
        'team' => {'team': teamDetail ?? <String, dynamic>{}},
        'list_looks' => {'looks': <dynamic>[]},
        'list_places' => {'places': <dynamic>[], 'recent': <dynamic>[]},
        _ => <String, dynamic>{},
      };

  /// An event's artwork as `list_archive_art` answers it, by id; `artAsks`
  /// records every id list asked for.
  Map<int, Map<String, dynamic>> art = {};
  List<List<int>> artAsks = [];

  @override
  Map<String, dynamic>? archiveArtFor(int buildId) => art[buildId];

  @override
  Future<void> listArchiveArt(List<int> ids) async => artAsks.add(ids);

  /// A test's stand-in for the answer arriving.
  void artArrived(int buildId, Map<String, dynamic> entry) {
    art[buildId] = entry;
    notifyListeners();
  }

  @override
  List<Build> get builds => buildList;

  @override
  List<AppTemplate> get templates => templateList;

  @override
  List<NotificationItem> get alertDeliveries => deliveries;

  @override
  List<Map<String, dynamic>> get notifications => rules;

  /// AUTOMATIONS: what `list_automations` answers – `{scheduled, reminders,
  /// conditions, once}`, as `Autogenesis.Automations.list/1` shapes it.
  Map<String, dynamic> automations = {};

  @override
  Future<Map<String, dynamic>> listAutomations(int buildId) async => automations;

  @override
  List<FriendRequest> get incomingRequests => requests;

  @override
  int get unseenFriendRequests => requests.length;

  @override
  List<Friend> get friends => friendList;

  @override
  List<Map<String, dynamic>> get receivedInvites => invites;

  @override
  List<Map<String, dynamic>> get activityFeed => activity;

  @override
  int get unreadCount => unread;

  @override
  int get dmUnreadTotal => 0;

  @override
  int unreadForBuild(int buildId) => unreadByBuild[buildId] ?? 0;

  @override
  int unreadMessagesForBuild(int buildId) => messagesUnreadByBuild[buildId] ?? 0;

  // ── SAVED LOOKS ──
  //
  // As strict as the server's contract: a save returns the new look FIRST,
  // only one look is ever the default, and every write is recorded in
  // [lookCalls] so a test asserts on what went over the wire.
  List<Map<String, dynamic>> lookList = [];
  final lookCalls = <String>[];
  Map<String, dynamic>? lastSavedTheme;
  int _nextLookId = 900;

  @override
  List<Map<String, dynamic>> get looks => lookList;

  @override
  bool get looksLoaded => true;

  @override
  Future<List<Map<String, dynamic>>> listLooks() async {
    lookCalls.add('list_looks');
    return lookList;
  }

  @override
  Future<String?> saveLook(Map<String, dynamic> theme, {String? name, String? door}) async {
    lookCalls.add('save_look:$name:$door');
    lastSavedTheme = Map<String, dynamic>.from(theme);
    lookList = [
      {'id': _nextLookId++, 'name': name ?? 'My look', 'theme': theme, 'default': false},
      ...lookList,
    ];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> renameLook(int id, String name) async {
    lookCalls.add('rename_look:$id:$name');
    lookList = [for (final l in lookList) l['id'] == id ? {...l, 'name': name} : l];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> deleteLook(int id) async {
    lookCalls.add('delete_look:$id');
    lookList = [for (final l in lookList) if (l['id'] != id) l];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> setDefaultLook(int? id) async {
    lookCalls.add('set_default_look:$id');
    lookList = [for (final l in lookList) {...l, 'default': id != null && l['id'] == id}];
    notifyListeners();
    return null;
  }

  // ── SAVED PLACES (owner, Sep 26 2026) ──
  //
  // As strict as `SavedPlaces`: one place at most starts events, a name is
  // required, and every write is recorded in [placeCalls].
  List<Map<String, dynamic>> placeList = [];
  List<Map<String, dynamic>> recentList = [];
  final placeCalls = <String>[];
  int _nextPlaceId = 700;

  /// What the address search answers; null = the lookup failed.
  List<Map<String, dynamic>>? searchAnswer = const [];

  @override
  List<Map<String, dynamic>> get places => placeList;

  @override
  List<Map<String, dynamic>> get recentPlaces => recentList;

  @override
  bool get placesLoaded => true;

  @override
  Future<List<Map<String, dynamic>>> listPlaces() async {
    placeCalls.add('list_places');
    return placeList;
  }

  @override
  Future<String?> savePlace(Map<String, dynamic> place) async {
    if ('${place['name'] ?? ''}'.trim().isEmpty) return 'Give the place a name.';
    placeCalls.add('save_place:${place['name']}');
    placeList = [...placeList, {...place, 'id': _nextPlaceId++, 'starts_events': false}];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> updatePlace(int id, Map<String, dynamic> place) async {
    placeCalls.add('update_place:$id:${place['name']}');
    placeList = [for (final p in placeList) p['id'] == id ? {...p, ...place} : p];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> deletePlace(int id) async {
    placeCalls.add('delete_place:$id');
    placeList = [for (final p in placeList) if (p['id'] != id) p];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> setPlaceStartsEvents(int? id) async {
    placeCalls.add('set_place_starts_events:$id');
    placeList = [for (final p in placeList) {...p, 'starts_events': id != null && p['id'] == id}];
    notifyListeners();
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>?> searchPlaces(String query) async {
    placeCalls.add('place_search:$query');
    return searchAnswer;
  }

  // ── MEMORIES ON YOUR PROFILE (PUBLIC-MEMORIES-PLAN) ──
  //
  // As strict as `PublicMemories`: a private memory cannot be shown (the
  // server's own words), a host has no photos switch, and every write is in
  // [memoryCalls].
  List<Map<String, dynamic>> profileMemoryRows = [];

  // PUBLIC-PAGE-PLAN: what `public_page` answers; null = the call failed.
  Map<String, dynamic>? publicPageReply;

  @override
  Future<Map<String, dynamic>?> publicPage() async => publicPageReply;

  /// Every `set_public_page` sent, in order; answers [publicPageReply].
  final publicPageCalls = <Map<String, dynamic>>[];

  /// The address the page has while it is on – the server sends none while
  /// it is off (`PublicPage.for_owner/1`).
  String pageUrlWhenOn = 'https://mimi.example/joesdiner';
  String _embedWhenOn = '';

  @override
  Future<Map<String, dynamic>> setPublicPage(Map<String, dynamic> params) async {
    publicPageCalls.add(params);
    // THE SWITCH, as strict as the server: on gives the page its address and
    // embed; off takes both away and keeps everything else.
    final on = params['enabled'];
    if (on is bool) {
      final code = '${publicPageReply?['embed_code'] ?? ''}';
      if (code.isNotEmpty) _embedWhenOn = code;
      publicPageReply = {
        ...?publicPageReply,
        'has_page': on,
        'url': on ? pageUrlWhenOn : '',
        'embed_code': on ? _embedWhenOn : '',
      };
    }
    return publicPageReply ?? const {};
  }
  final memoryCalls = <String>[];

  @override
  Future<List<Map<String, dynamic>>?> profileMemories() async => profileMemoryRows;

  @override
  Future<List<Map<String, dynamic>>> setProfileMemory(int buildId, {bool? shown, String? door}) async {
    memoryCalls.add('set_profile_memory:$buildId:shown=$shown:door=$door');
    final row = profileMemoryRows.firstWhere((m) => m['id'] == buildId);
    if (shown == true && row['public'] != true) throw Exception('The host keeps this one private.');
    profileMemoryRows = [
      for (final m in profileMemoryRows)
        m['id'] == buildId ? {...m, 'shown': shown ?? m['shown']} : m,
    ];
    return profileMemoryRows;
  }
}
