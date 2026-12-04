// WHO ADDED A PICTURE (owner, Sep 19 2026): "should be like a little avatar of
// the person (what can tap into their profile)".
//
// One small face for every photo surface – the drop, the memory, the album,
// the viewer – so no two draw a person differently. The server decides who is
// shown at all (`Autogenesis.MediaPeople`: the event's own guest-list rule), and
// sends `by: {key, name, avatar}` only then; a row without it draws nothing.

import 'package:flutter/material.dart';

import '../services/user_channel_service.dart';
import 'person_sheet.dart';

/// The adder of [item] (its `by`), or null when the server sent none.
Map<String, dynamic>? adderOf(Map item) {
  final by = item['by'];
  if (by is! Map) return null;
  final key = '${by['key'] ?? ''}';
  if (key.isEmpty) return null;
  return Map<String, dynamic>.from(by);
}

class AdderAvatar extends StatelessWidget {
  const AdderAvatar({super.key, required this.person, this.onTap, this.size = 22});

  /// `{key, name, avatar}` from [adderOf].
  final Map<String, dynamic> person;

  /// Open their card. Null draws the face without a tap (a guest with no
  /// account has no profile to open).
  final VoidCallback? onTap;

  final double size;

  String get _name => '${person['name'] ?? 'Guest'}'.trim().isEmpty ? 'Guest' : '${person['name']}'.trim();

  String get _initials {
    final parts = _name.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    final first = parts.first.characters.first;
    final last = parts.length > 1 ? parts.last.characters.first : '';
    return (first + last).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final avatar = '${person['avatar'] ?? ''}';
    final face = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF6B5BD2),
        border: Border.all(color: Colors.white, width: 1.5),
        boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 3)],
        image: avatar.startsWith('http')
            ? DecorationImage(image: NetworkImage(avatar), fit: BoxFit.cover, onError: (_, __) {})
            : null,
      ),
      alignment: Alignment.center,
      child: avatar.startsWith('http')
          ? null
          : Text(
              _initials,
              // Fixed size on purpose: it lives inside a thumbnail, whose own
              // size does not grow with text. The name is in the label.
              textScaler: TextScaler.noScaling,
              style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w700, color: Colors.white),
            ),
    );

    return Semantics(
      button: onTap != null,
      label: onTap != null ? "$_name's profile" : 'Added by $_name',
      excludeSemantics: true,
      // The node carries the tap itself (WALK-LOG journey 7).
      onTap: onTap,
      child: onTap == null
          ? face
          // A 44pt target around a small face: a tap near it still lands.
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(padding: const EdgeInsets.all(4), child: face),
            ),
    );
  }
}

/// A member key that has a profile to open: an account id. A guest who came by
/// the link (a participant token) has no card.
bool adderHasProfile(Map<String, dynamic> person) => int.tryParse('${person['key'] ?? ''}') != null;

/// The avatar over a photo tile, opening the card through the signed-in account
/// – for the surfaces outside an event (the memory, the album), which have no
/// event channel to ask. Nothing when the row has no adder.
Widget adderOverlay(BuildContext context, Map item, Widget tile, {double size = 20}) {
  final person = adderOf(item);
  if (person == null) return tile;
  final account = UserChannelService.active;
  return Stack(
    fit: StackFit.expand,
    children: [
      tile,
      Positioned(
        left: 0,
        top: 0,
        child: AdderAvatar(
          person: person,
          size: size,
          onTap: account != null && adderHasProfile(person)
              ? () => showPersonSheet(context, account.personCard, '${person['key']}', account: account, door: 'account')
              : null,
        ),
      ),
    ],
  );
}
