import 'package:flutter/foundation.dart';

import 'user_channel_service.dart';

/// THE HOST A SET OF SETTINGS BELONGS TO (TEAMS-PLAN §2, Sep 29 2026).
///
/// A person keeps a logo and colours, saved looks, places and a public page
/// on their account; a TEAM keeps the same four on its own. Profile settings
/// draws them with the same cards either way, and every card speaks to this:
/// the person's [UserChannelService] is one, and a [TeamScope] is the other,
/// sending the very same messages with the team's id – so a team's look,
/// places and page run through the one write path a person's do.
abstract class HostScope implements Listenable {
  /// Null for a person's own settings; the team's id for a team's.
  int? get teamId;

  // ── the brand ──
  Map<String, dynamic> get brand;
  List<String> get brandColors;

  /// Replace the whole brand map.
  Future<void> saveBrand(Map<String, dynamic> next);

  /// Read the brand again (after something else changed it).
  Future<void> refreshBrand();

  /// An upload link for a picture this person puts up (a logo).
  Future<Map<String, String>> requestPromptUploadUrl(String filename, String contentType, String kind, {required int size});

  // ── saved looks ──
  List<Map<String, dynamic>> get looks;
  bool get looksLoaded;
  Future<List<Map<String, dynamic>>> listLooks();
  Future<String?> saveLook(Map<String, dynamic> theme, {String? name, String? door});
  Future<String?> renameLook(int id, String name);
  Future<String?> deleteLook(int id);
  Future<String?> setDefaultLook(int? id);

  // ── places ──
  List<Map<String, dynamic>> get places;
  List<Map<String, dynamic>> get recentPlaces;
  bool get placesLoaded;
  Future<List<Map<String, dynamic>>> listPlaces();
  Future<String?> savePlace(Map<String, dynamic> place);
  Future<String?> updatePlace(int id, Map<String, dynamic> place);
  Future<String?> deletePlace(int id);
  Future<String?> setPlaceStartsEvents(int? id);
  Future<List<Map<String, dynamic>>?> searchPlaces(String query);

  // ── the public page ──
  Future<Map<String, dynamic>?> publicPage();
  Future<Map<String, dynamic>> setPublicPage(Map<String, dynamic> params);
}

/// A team's settings, spoken through the person's channel with `team_id` on
/// every message (the server runs them as the team, for an organizer).
class TeamScope extends ChangeNotifier implements HostScope {
  TeamScope(this.svc, this.teamId, {Map<String, dynamic>? brand}) : _brand = {...?brand};

  final UserChannelService svc;

  @override
  final int teamId;

  Map<String, dynamic> _brand;
  List<Map<String, dynamic>> _looks = const [];
  bool _looksLoaded = false;
  List<Map<String, dynamic>> _places = const [];
  List<Map<String, dynamic>> _recent = const [];
  bool _placesLoaded = false;

  List<Map<String, dynamic>> _list(dynamic raw) =>
      raw is List ? [for (final l in raw) if (l is Map) Map<String, dynamic>.from(l)] : const [];

  String _words(Object e) => e.toString().replaceFirst('Exception: ', '');

  Future<Map<String, dynamic>> _push(String event, Map<String, dynamic> payload) =>
      svc.hostPush(event, {...payload, 'team_id': teamId});

  // ── the brand ──

  @override
  Map<String, dynamic> get brand => _brand;

  @override
  List<String> get brandColors => _brand['colors'] is List
      ? [for (final c in _brand['colors'] as List) if (c is String && c.isNotEmpty) c]
      : const [];

  /// The whole team, as the server has it now (its card, people, brand).
  Map<String, dynamic>? detail;

  /// Read the team again: its card, its people, its brand.
  Future<Map<String, dynamic>?> load() async {
    final body = await svc.hostPush('team', {'team_id': teamId});
    final t = body['team'];
    if (t is Map) {
      detail = Map<String, dynamic>.from(t);
      if (detail!['brand'] is Map) _brand = Map<String, dynamic>.from(detail!['brand'] as Map);
      notifyListeners();
    }
    return detail;
  }

  @override
  Future<void> saveBrand(Map<String, dynamic> next) async {
    final body = await svc.hostPush('set_team_brand', {'team_id': teamId, 'brand': next});
    if (body['brand'] is Map) _brand = Map<String, dynamic>.from(body['brand'] as Map);
    notifyListeners();
  }

  @override
  Future<void> refreshBrand() async => load();

  @override
  Future<Map<String, String>> requestPromptUploadUrl(String filename, String contentType, String kind, {required int size}) =>
      svc.requestPromptUploadUrl(filename, contentType, kind, size: size);

  // ── saved looks ──

  @override
  List<Map<String, dynamic>> get looks => _looks;

  @override
  bool get looksLoaded => _looksLoaded;

  @override
  Future<List<Map<String, dynamic>>> listLooks() async {
    try {
      _looks = _list((await _push('list_looks', {}))['looks']);
      _looksLoaded = true;
      notifyListeners();
    } catch (_) {}
    return _looks;
  }

  @override
  Future<String?> saveLook(Map<String, dynamic> theme, {String? name, String? door}) async {
    try {
      final body = await _push('save_look', {'theme': theme, 'name': ?name, 'door': ?door});
      final look = body['look'];
      if (look is Map) {
        final l = Map<String, dynamic>.from(look);
        _looks = [l, ..._looks.where((x) => '${x['id']}' != '${l['id']}')];
        _looksLoaded = true;
        notifyListeners();
      }
      return null;
    } catch (e) {
      return _words(e);
    }
  }

  @override
  Future<String?> renameLook(int id, String name) async {
    try {
      final body = await _push('rename_look', {'id': id, 'name': name});
      final look = body['look'];
      if (look is Map) {
        final l = Map<String, dynamic>.from(look);
        _looks = [for (final x in _looks) '${x['id']}' == '$id' ? l : x];
        notifyListeners();
      }
      return null;
    } catch (e) {
      return _words(e);
    }
  }

  @override
  Future<String?> deleteLook(int id) async {
    try {
      await _push('delete_look', {'id': id});
      _looks = [for (final x in _looks) if ('${x['id']}' != '$id') x];
      notifyListeners();
      return null;
    } catch (e) {
      return _words(e);
    }
  }

  @override
  Future<String?> setDefaultLook(int? id) async {
    try {
      final body = await _push('set_default_look', {'id': id});
      if (body['looks'] is List) {
        _looks = _list(body['looks']);
        _looksLoaded = true;
        notifyListeners();
      }
      return null;
    } catch (e) {
      return _words(e);
    }
  }

  // ── places ──

  @override
  List<Map<String, dynamic>> get places => _places;

  @override
  List<Map<String, dynamic>> get recentPlaces => _recent;

  @override
  bool get placesLoaded => _placesLoaded;

  void _absorb(Map<String, dynamic> body) {
    if (body['places'] is List) _places = _list(body['places']);
    if (body['recent'] is List) _recent = _list(body['recent']);
    _placesLoaded = true;
    notifyListeners();
  }

  Future<String?> _placeWrite(String event, Map<String, dynamic> payload) async {
    try {
      _absorb(await _push(event, payload));
      return null;
    } catch (e) {
      return _words(e);
    }
  }

  @override
  Future<List<Map<String, dynamic>>> listPlaces() async {
    try {
      _absorb(await _push('list_places', {}));
    } catch (_) {}
    return _places;
  }

  @override
  Future<String?> savePlace(Map<String, dynamic> place) => _placeWrite('save_place', {'place': place});

  @override
  Future<String?> updatePlace(int id, Map<String, dynamic> place) => _placeWrite('update_place', {'id': id, 'place': place});

  @override
  Future<String?> deletePlace(int id) => _placeWrite('delete_place', {'id': id});

  @override
  Future<String?> setPlaceStartsEvents(int? id) => _placeWrite('set_place_starts_events', {'id': id});

  /// The address search is nobody's in particular: the person's own.
  @override
  Future<List<Map<String, dynamic>>?> searchPlaces(String query) => svc.searchPlaces(query);

  // ── the public page ──

  @override
  Future<Map<String, dynamic>?> publicPage() async {
    try {
      return await _push('public_page', {});
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>> setPublicPage(Map<String, dynamic> params) => _push('set_public_page', params);
}
