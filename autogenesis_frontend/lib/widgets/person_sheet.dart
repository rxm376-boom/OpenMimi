// WHO IS THIS? — the person sheet.
//
// Tapping a name did nothing, anywhere in the product. The RSVP list's row was
// a bare Text, and the only person-actions that existed sat behind an overflow
// menu in the roster and needed an ACCOUNT plus an accepted friendship before
// they offered anything but a DM. Meanwhile the
// four social handles a person chose to publish were stored, were readable by
// the capability policy, and reached no pixels.
//
// A SHEET. Who they are, the links they chose to show, and
// their public upcoming events. No wall, no follower count, nothing to
// maintain — the events platform stays an events platform.
//
// Everything here is decided SERVER-side (`Autogenesis.PersonCard`, reached
// through whichever channel the caller is on): on an event the caller has to
// be admitted to the guest list and the subject has to be on that event; off
// one, they have to be a friend or somebody you have been at an event with.
// Each facet then goes through MemberProfile, which is the single
// authorization path for another person's details. This file renders what
// comes back and asks no questions of its own.
//
// IT TAKES THE READ, NOT THE SERVICE, for exactly that reason: the sheet is
// the same object on both channels, and typing it to one of them is what kept
// it locked inside an event page.
//
// A LINK GUEST resolves to a name and nothing else — a token owns no account,
// so there are no handles and no events to show. That is the sign-in
// incentive, not a hole, and the sheet says so in one line rather than looking
// broken.
//
// ── CARD 2 (Sep 17 2026) ────────────────────────────────────────────────────
//
// The owner: "message button prob shouldnt exist unless mutual community
// members. mutual event history could also be interesting. in general, tho,
// those profile cards need to be much more visually impressive." And: "can I
// quick-request-add someone from their profile card?"
//
// So the card is now a HERO (a tint of their own, their picture large on it,
// the name set big), then WHO THEY ARE TO YOU and the one thing to do about
// it, then the events you were both at as a strip of their artwork. Every one
// of those is the server's answer: `relationship` and `request_id` (the
// community rows), `can_message` (the rule a direct message is sent by, so
// Message never appears where the send would refuse), and `mutual_events`
// (only events this viewer was at, and only where the guest list let them
// see this person). The actions go through the ACCOUNT's own channel —
// whichever door opened the card — and the card is read again afterwards, so
// the button always says what the server now says.
//
// THE HOUSE CHROME (DESIGN-SYSTEM.md). Opened from inside an event it is an
// event panel page – a panel from the right on a wide screen, a tall sheet on a
// device, pushed onto People when it is opened from there – and it wears the
// event's colours. From People on home it is the platform adaptive sheet in the
// house colours. The card reads which one it is in from `EventPanelScope`.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../adaptive_modal.dart';
import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import '../services/open_external_url.dart';
import '../services/user_channel_service.dart';
import '../ui/dm_thread_screen.dart';
// EVENT-PAGE-PLAN §1b: the signed-in event screen arrives on first use (web).
// This sheet is reachable from a guest's page (a photo's adder), and a guest
// must not download the whole host app to see a face.
import '../ui/miniapp_screen.dart' deferred as event_screen;
import 'deferred_screen.dart';
import '../ui/require_username_dialog.dart';
import 'event_panel.dart';
import 'memory_door.dart';
import 'mimi_ui.dart';
import 'word_fit.dart';
import 'house_palette.dart';

/// How the sheet asks for a card. Both channels answer `person_card` with the
/// same shape, because both compose it in the same place.
typedef PersonCardRead = Future<Map<String, dynamic>?> Function(String memberKey);

/// Open the sheet for one person, from whichever surface you tapped them on.
///
/// [account] is the signed-in account's service, which is what the card's
/// actions go through whichever door opened it. Omitted, the sheet uses the
/// account whose channel is joined ([UserChannelService.active]); with no
/// account at all (a link guest) the card has no actions, which is also what
/// the server says about them. [door] is for telemetry: `event` (an event
/// page) or `account` (People).
///
/// (No "Message privately" on the card – MESSAGES-PLAN, Sep 25 2026: only a
/// guest starts a private line with an event's hosts. Message, which keeps
/// the community DM rule, is the card's way to write to a person.)
Future<void> showPersonSheet(
  BuildContext context,
  PersonCardRead read,
  String memberKey, {
  UserChannelService? account,
  String door = 'event',
  @visibleForTesting PersonSheetDoors? doors,
}) {
  final svc = account ?? UserChannelService.active;
  Widget body() => PersonSheetBody(
        read: read,
        memberKey: memberKey,
        doors: doors ?? (svc == null ? null : PersonSheetDoors.forAccount(svc)),
        door: door,
      );

  if (door == 'event') {
    return showEventPanel<void>(
      context: context,
      barrierLabel: 'Profile',
      // The colour band runs to the panel's top edge, close sitting on it.
      builder: (_) => EventPanelPage(title: '', scroll: false, headerOverContent: true, child: body()),
    );
  }

  return showAdaptiveSheet<void>(
    context: context,
    maxWidth: 440,
    maxHeight: 720,
    backgroundColor: context.house.card,
    sheetShape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => body(),
  );
}

/// The card's colours: the event's inside an event panel, the house's outside.
class _Ink {
  _Ink(this.tokens, this.look)
      : text = tokens?.textStrong ?? look.text,
        muted = tokens?.textMuted ?? look.muted,
        ink = eventPanelInk(tokens, house: look),
        hairline = eventPanelHairline(tokens, house: look),
        ground = eventPanelGround(tokens, house: look),
        card = eventPanelCardColor(tokens, house: look),
        sheet = tokens?.surface ?? look.card;

  /// The house look outside an event (`context.house`).
  final HousePalette look;

  final DesignTokens? tokens;
  final Color text;
  final Color muted;
  final Color ink;
  final Color hairline;
  final Color ground;
  final Color card;
  final Color sheet;

  bool get house => tokens == null;

  Widget primary({required IconData icon, required String label, VoidCallback? onPressed}) => house
      ? MimiPrimaryButton(large: true, icon: icon, label: label, onPressed: onPressed)
      : FilledButton.icon(
          style: eventPanelPrimaryStyle(tokens, house: look),
          onPressed: onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
        );

  Widget pill({required IconData icon, required String label, VoidCallback? onPressed}) => house
      ? MimiPill(icon: icon, label: label, onPressed: onPressed)
      : FilledButton.icon(
          style: eventPanelPillStyle(tokens, house: look),
          onPressed: onPressed,
          icon: Icon(icon, size: 17),
          label: Text(label),
        );

  Widget link({required String label, VoidCallback? onPressed}) => house
      ? MimiLink(label: label, onPressed: onPressed)
      : TextButton(style: eventPanelLinkStyle(tokens, house: look), onPressed: onPressed, child: Text(label));

  Widget heading(String label) => house ? MimiHeading(label) : EventPanelSection(label);

  Widget rows({required double indent, required List<Widget> rows}) => house
      ? MimiCard.rows(indent: indent, rows: rows)
      : EventPanelCard(tokens: tokens, indent: indent, children: rows);
}

/// WHAT THE CARD CAN DO, as functions, so the sheet is drawn the same with a
/// real account behind it and with a test's stand-ins. Each act answers null
/// when it landed, or the words to show when it did not ('' for "nothing to
/// say", e.g. the person closed the username prompt).
class PersonSheetDoors {
  const PersonSheetDoors({
    required this.add,
    required this.accept,
    required this.decline,
    required this.cancel,
    required this.message,
    required this.openEvent,
    this.openMemory,
    this.mute,
    this.setOnProfile,
  });

  final Future<String?> Function(BuildContext context, int userId) add;
  final Future<String?> Function(BuildContext context, int requestId) accept;
  final Future<String?> Function(BuildContext context, int requestId) decline;
  final Future<String?> Function(BuildContext context, int requestId) cancel;
  final void Function(BuildContext context, int userId, String name) message;
  final void Function(BuildContext context, int buildId, String title, String icon) openEvent;

  /// PUBLIC-MEMORIES-PLAN — one of their public memories, for a viewer who
  /// was not there. Absent, the memory tiles do nothing.
  final void Function(BuildContext context, int buildId)? openMemory;

  /// PERSON-MUTE — mute or unmute this person. Null on success, the server's
  /// words otherwise. Absent, the card offers no mute.
  final Future<String?> Function(BuildContext context, int userId, bool muted)? mute;

  /// YOUR OWN CARD (owner, Sep 27 2026) – take one memory off your profile,
  /// or put it back (Undo). Null on success, the server's words otherwise.
  /// Absent, your own memory tiles carry no ✕.
  final Future<String?> Function(BuildContext context, int buildId, bool shown)? setOnProfile;

  /// The account's own channel handlers — the same ones People uses.
  factory PersonSheetDoors.forAccount(UserChannelService svc) {
    Future<String?> guarded(Future<void> Function() act) async {
      try {
        await act();
        return null;
      } catch (e) {
        return e.toString().replaceAll('Exception: ', '');
      }
    }

    return PersonSheetDoors(
      add: (context, userId) async {
        Future<void> send() => svc.sendFriendRequestToUser(userId);
        try {
          await send();
          return null;
        } on NeedsUsernameException catch (_) {
          // Requests need a username (the server's rule); ask for one and
          // send once it is set, exactly as People does.
          if (!context.mounted) return '';
          final ok = await showRequireUsernameDialog(
            context: context,
            userChannelSvc: svc,
            purpose: 'send community requests',
            onUsernameSet: send,
          );
          return ok ? null : '';
        } catch (e) {
          return e.toString().replaceAll('Exception: ', '');
        }
      },
      accept: (_, id) => guarded(() => svc.respondToFriendRequest(id, 'accept')),
      decline: (_, id) => guarded(() => svc.respondToFriendRequest(id, 'decline')),
      cancel: (_, id) => guarded(() => svc.cancelFriendRequest(id)),
      message: (context, userId, name) {
        // The DM opens OVER the card rather than replacing it, so closing the
        // thread lands back on the person.
        showDmThreadSheet(
          context: context,
          userChannelSvc: svc,
          peerUserId: userId,
          peerName: name,
        );
      },
      openEvent: (context, buildId, title, icon) {
        final nav = Navigator.of(context, rootNavigator: true);
        EventPanel.close(context);
        nav.push(
          MaterialPageRoute(
            builder: (_) => DeferredScreen(
              name: 'event_screen',
              load: event_screen.loadLibrary,
              builder: (_) => event_screen.MiniappScreen(
                socketClient: svc.socketClient,
                userChannelSvc: svc,
                buildId: buildId,
                titleHint: title,
                isOwner: false,
                appIcon: icon.isEmpty ? null : icon,
              ),
            ),
          ),
        );
      },
      mute: (_, userId, muted) => svc.setPersonMuted(userId, muted),
      setOnProfile: (_, buildId, shown) =>
          guarded(() => svc.setProfileMemory(buildId, shown: shown, door: 'profile')),
      openMemory: (context, buildId) {
        final nav = Navigator.of(context, rootNavigator: true);
        EventPanel.close(context);
        openPublicMemory(nav.context, svc, buildId, door: 'profile');
      },
    );
  }
}

const _socialLabels = <String, String>{
  'instagram': 'Instagram',
  'twitter': 'X',
  'tiktok': 'TikTok',
  'linkedin': 'LinkedIn',
};

const _socialIcons = <String, IconData>{
  'instagram': Icons.photo_camera_outlined,
  'twitter': Icons.alternate_email,
  'tiktok': Icons.music_note_outlined,
  'linkedin': Icons.work_outline,
};

String? _socialUrl(String field, String handle) {
  final h = Uri.encodeComponent(handle.replaceFirst(RegExp(r'^@'), ''));
  switch (field) {
    case 'instagram':
      return 'https://instagram.com/$h';
    case 'twitter':
      return 'https://x.com/$h';
    case 'tiktok':
      return 'https://www.tiktok.com/@$h';
    case 'linkedin':
      return 'https://www.linkedin.com/in/$h';
  }
  return null;
}

/// A soft colour of their own, from their name: the same person always wears
/// the same tint, and two people side by side rarely match. Pastel on
/// purpose — it sits behind a white ring and dark text.
Color _tintFor(String seed) {
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.62, 0.80).toColor();
}

String _dayLabel(String? iso, String pattern) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  if (d == null) return '';
  try {
    return DateFormat(pattern).format(d);
  } catch (_) {
    return '';
  }
}

/// A glyph an event can show as text: an emoji, never a `hero-…` icon name.
String _glyph(String icon) => icon.isEmpty || icon.startsWith('hero-') ? '' : icon;

/// The sheet's content. Public so a device test can draw it with stand-in
/// doors; the product opens it through [showPersonSheet].
class PersonSheetBody extends StatefulWidget {
  const PersonSheetBody({
    super.key,
    required this.read,
    required this.memberKey,
    this.doors,
    this.door = 'event',
  });

  final PersonCardRead read;
  final String memberKey;
  final PersonSheetDoors? doors;
  final String door;

  @override
  State<PersonSheetBody> createState() => _PersonSheetBodyState();
}

class _PersonSheetBodyState extends State<PersonSheetBody> {
  Map<String, dynamic>? _card;
  bool _loading = true;
  bool _busy = false;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final card = await widget.read(widget.memberKey);
    if (!mounted) return;
    setState(() {
      // A failed RE-read keeps the card on screen rather than blanking it.
      _card = card ?? _card;
      _loading = false;
    });
  }

  int? get _subjectId => int.tryParse(widget.memberKey);
  int get _mutualCount => (_card?['mutual_count'] as num?)?.toInt() ?? 0;

  /// One act, then the card again: the button says what the server says now.
  Future<void> _act(
    Future<String?> Function() act, {
    String? event,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
    });
    final err = await act();
    if (!mounted) return;
    if (err == null && event != null) {
      FunnelClient.instance.track(event, props: {'door': widget.door, 'mutual': _mutualCount});
    }
    await _load();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _actionError = (err == null || err.isEmpty) ? null : err;
    });
  }

  /// YOUR OWN CARD: the ✕ on a memory takes it off your profile at once –
  /// the card is read again, so what is left is what everybody now sees –
  /// with Undo, because it is one tap and easy to hit.
  Future<void> _dismissMemory(Map<String, dynamic> event) async {
    final set = widget.doors?.setOnProfile;
    final id = (event['id'] as num?)?.toInt();
    if (set == null || id == null || _busy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    final err = await set(context, id, false);
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    setState(() => _busy = false);
    messenger?.showSnackBar(SnackBar(
      content: Text(err ?? 'Off your profile.'),
      action: err != null
          ? null
          : SnackBarAction(
              label: 'Undo',
              onPressed: () async {
                await set(context, id, true);
                if (mounted) await _load();
              },
            ),
    ));
  }

  Future<void> _confirmCancel(int requestId) async {
    final doors = widget.doors;
    if (doors == null) return;
    final ink = _Ink(EventPanelScope.maybeOf(context)?.tokens, context.house);
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Take back your request?'),
        content: const Text("They won't see it any more. You can ask again later."),
        actions: [
          ink.link(label: 'Keep it', onPressed: () => Navigator.of(ctx).pop(false)),
          ink.pill(icon: Icons.undo, label: 'Take it back', onPressed: () => Navigator.of(ctx).pop(true)),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _act(() => doors.cancel(context, requestId));
  }

  @override
  Widget build(BuildContext context) {
    final panelTokens = EventPanelScope.maybeOf(context)?.tokens;
    final baseInk = _Ink(panelTokens, context.house);
    final inPanel = EventPanel.isIn(context);

    if (_loading) {
      return SizedBox(
        height: 240,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: baseInk.ink)),
      );
    }

    final card = _card;
    if (card == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
        child: Text(
          "Couldn't open that just now.",
          style: TextStyle(fontSize: MimiType.body, color: baseInk.muted),
        ),
      );
    }

    // PUBLIC-PAGE-PLAN part 2: off an event, a host's card wears the look they
    // gave their public page. On an event it wears the event's, like every
    // other panel there.
    final look = card['look'];
    final lookTokens = (panelTokens == null && look is Map && look.isNotEmpty)
        ? DesignTokens.fromThemeBlock(
            Map<String, dynamic>.from(look),
            look['mode'] == 'dark' ? Brightness.dark : Brightness.light,
          )
        : null;
    final ink = lookTokens == null ? baseInk : _Ink(lookTokens, context.house);

    final name = '${card['name'] ?? ''}'.trim();
    final avatar = '${card['avatar'] ?? ''}'.trim();
    final pronouns = '${card['pronouns'] ?? ''}'.trim();
    final handle = '${card['handle'] ?? ''}'.trim();
    // PUBLIC-PAGE-PLAN: their public page, when they host one.
    final pageUrl = '${card['page_url'] ?? ''}'.trim();
    final socials = card['socials'] is Map
        ? Map<String, dynamic>.from(card['socials'] as Map)
        : const <String, dynamic>{};
    List<Map<String, dynamic>> maps(Object? raw) => raw is List
        ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    final hosting = maps(card['events']);
    final mutual = maps(card['mutual_events']);
    // PUBLIC-MEMORIES-PLAN: the past events they keep on their profile. The
    // server leaves out the ones this viewer was at – "events together"
    // already has those – except on your own card.
    final memories = maps(card['memories']);
    final relationship = '${card['relationship'] ?? ''}';
    final linkedSocials = socials.entries
        .where((e) => _socialUrl(e.key, '${e.value}') != null)
        .toList();

    // The hero's picture: their own photo, else the artwork of the most recent
    // event you were both at. Blurred, so it is a mood rather than a second
    // image competing with the face.
    final backdrop = avatar.startsWith('http')
        ? avatar
        : mutual
            .map((e) => '${e['cover'] ?? ''}')
            .firstWhere((c) => c.startsWith('http'), orElse: () => '');

    final display = name.isEmpty ? 'Guest' : name;
    final isToken = _subjectId == null;
    final nothingElse = linkedSocials.isEmpty && hosting.isEmpty && mutual.isEmpty && memories.isEmpty;

    const nameBase = TextStyle(fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.4, height: 1.15);
    final nameStyle = ink.house
        ? mimiHeaderStyle(nameBase.copyWith(color: ink.text))
        : ink.tokens!.headingStyle('h2').merge(nameBase).copyWith(color: ink.text);

    final body = SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Hero(
              seed: name.isEmpty ? widget.memberKey : name,
              avatar: avatar,
              initial: display.substring(0, 1).toUpperCase(),
              backdrop: backdrop,
              ink: ink,
              // Inside a panel the house top row floats over the band and
              // closes it, and the band meets the panel's own edge, unrounded.
              framed: !inPanel,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 12),
                  WordFit(
                    text: display,
                    style: nameStyle,
                    child: Text(display, textAlign: TextAlign.center, style: nameStyle),
                  ),
                  // The handle, and their pronouns as a small grey tag beside it.
                  // A Wrap rather than one "·"-joined line: at a large text
                  // size the separator was left hanging at a line's end.
                  if (handle.isNotEmpty || pronouns.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (handle.isNotEmpty)
                          Text(
                            '@$handle',
                            style: TextStyle(fontSize: MimiType.body, color: ink.muted, fontWeight: FontWeight.w500),
                          ),
                        if (pronouns.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: ink.ground,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              pronouns,
                              style: TextStyle(fontSize: MimiType.caption, color: ink.muted, fontWeight: FontWeight.w600),
                            ),
                          ),
                      ],
                    ),
                  ],
                  // PUBLIC-PAGE-PLAN: the page link, under the name. Your own
                  // card copies it (the bio moment); anyone else's opens it.
                  if (pageUrl.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Center(
                      child: TextButton.icon(
                        onPressed: () async {
                          if (relationship != 'self') {
                            openExternalUrl(pageUrl);
                            return;
                          }
                          final messenger = ScaffoldMessenger.of(context);
                          await Clipboard.setData(ClipboardData(text: pageUrl));
                          FunnelClient.instance.track('public_page_shared', props: {'how': 'copy'});
                          messenger.showSnackBar(
                            const SnackBar(content: Text('Your page link is copied.')),
                          );
                        },
                        style: TextButton.styleFrom(foregroundColor: ink.ink, visualDensity: VisualDensity.compact),
                        icon: Icon(relationship == 'self' ? Icons.copy_rounded : Icons.public, size: 15),
                        label: Text(
                          pageUrl.replaceFirst(RegExp(r'^https?://'), ''),
                          style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                  if (_chipFor(relationship, ink) case final chip?) ...[
                    const SizedBox(height: 12),
                    Center(child: chip),
                  ],
                  ..._actions(card, relationship, display, ink),
                  if (_actionError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _actionError!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: MimiType.body, color: context.house.danger),
                    ),
                  ],
                  if (_honestLine(relationship, isToken) case final line?) ...[
                    const SizedBox(height: 14),
                    Text(
                      line,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: MimiType.body, height: 1.4, color: ink.muted),
                    ),
                  ],
                  // PERSON-MUTE: quiet, and last of the actions – being
                  // unbothered by somebody is not the card's main thing.
                  ..._muteRow(card, relationship, display, ink),
                  if (linkedSocials.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final entry in linkedSocials)
                          Tooltip(
                            message: '${entry.value}',
                            child: ink.pill(
                              icon: _socialIcons[entry.key] ?? Icons.link,
                              label: _socialLabels[entry.key] ?? entry.key,
                              onPressed: () => openExternalUrl(_socialUrl(entry.key, '${entry.value}')!),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            // THE ORDER (owner, Sep 18 2026): what they have coming, what they
            // keep from before, then what the two of you share.
            if (hosting.isNotEmpty) ...[
              const SizedBox(height: 26),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ink.heading("What they're hosting"),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ink.rows(
                  indent: 66,
                  rows: [for (final e in hosting) _HostingRow(event: e, ink: ink)],
                ),
              ),
            ],
            if (memories.isNotEmpty) ...[
              const SizedBox(height: 26),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ink.heading('Memories'),
              ),
              // Your own card is also where you tidy it (owner, Sep 27 2026):
              // the ✕ is only here, and adding one back is the gallery's.
              if (relationship == 'self' && widget.doors?.setOnProfile != null) ...[
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    'Tap ✕ to take one off your profile. Add one from your memories – hold it there.',
                    style: TextStyle(fontSize: MimiType.caption, color: ink.muted),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              _MutualStrip(
                events: memories,
                ink: ink,
                onDismiss: relationship == 'self' && widget.doors?.setOnProfile != null && !_busy
                    ? (_, e) => _dismissMemory(e)
                    : null,
                onTap: widget.doors == null
                    ? null
                    : (i, e) {
                        final id = (e['id'] as num?)?.toInt();
                        if (id == null) return;
                        FunnelClient.instance.track('person_card_memory_tapped', buildId: id, props: {
                          'door': widget.door,
                          'position': i,
                          'mine': e['mine'] == true,
                        });
                        // Your own (or one you were at): the event itself.
                        // Anybody else's: the public memory.
                        if (e['mine'] == true) {
                          widget.doors!.openEvent(context, id, '${e['title'] ?? ''}', '${e['icon'] ?? ''}');
                        } else {
                          widget.doors!.openMemory?.call(context, id);
                        }
                      },
              ),
            ],
            if (mutual.isNotEmpty) ...[
              const SizedBox(height: 26),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ink.heading(
                  _mutualCount == 1
                      ? "You've been to 1 event together"
                      : "You've been to $_mutualCount events together",
                ),
              ),
              const SizedBox(height: 10),
              _MutualStrip(
                events: mutual,
                ink: ink,
                onTap: widget.doors == null
                    ? null
                    : (i, e) {
                        final id = (e['id'] as num?)?.toInt();
                        if (id == null) return;
                        FunnelClient.instance.track('person_card_event_tapped', buildId: id, props: {
                          'door': widget.door,
                          'position': i,
                          'has_cover': '${e['cover'] ?? ''}'.startsWith('http'),
                        });
                        widget.doors!.openEvent(context, id, '${e['title'] ?? ''}', '${e['icon'] ?? ''}');
                      },
              ),
            ],
            if (nothingElse && relationship != 'unavailable') ...[
              const SizedBox(height: 18),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Text(
                  "Nothing else to show yet – no links added, no memories on their profile, and nothing of theirs coming up.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.rowLine, height: 1.4, color: ink.muted),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return lookTokens == null ? body : ColoredBox(color: ink.sheet, child: body);
  }

  /// PERSON-MUTE: "Mute Sam", or – once muted – what that means and the way
  /// back. Only between two accounts, never on your own card.
  List<Widget> _muteRow(Map<String, dynamic> card, String relationship, String display, _Ink ink) {
    final doors = widget.doors;
    final subject = _subjectId;
    if (doors?.mute == null || subject == null) return const [];
    if (relationship == 'self' || relationship == 'unavailable' || !card.containsKey('muted')) return const [];
    final muted = card['muted'] == true;
    final first = display.split(' ').first;

    return [
      const SizedBox(height: 10),
      if (muted)
        Text(
          "Muted – what $first sends reaches you silently. They aren't told.",
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: ink.muted),
        ),
      Center(
        child: TextButton.icon(
          onPressed: _busy ? null : () => _act(() => doors!.mute!(context, subject, !muted)),
          style: TextButton.styleFrom(foregroundColor: ink.muted),
          icon: Icon(muted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined, size: 16),
          label: Text(muted ? 'Unmute $first' : 'Mute $first', style: const TextStyle(fontSize: MimiType.body)),
        ),
      ),
    ];
  }

  /// Who they are to you, as a small label under the name. Nothing for
  /// strangers ("not connected" is not a thing worth a badge), and nothing
  /// for a request you sent, whose own button already says Requested.
  Widget? _chipFor(String relationship, _Ink ink) {
    final (IconData icon, String label)? spec = switch (relationship) {
      'community' => (Icons.people_alt_outlined, 'In your community'),
      'awaiting_you' => (Icons.waving_hand_outlined, 'Wants to connect'),
      'self' => (Icons.person_outline, 'This is you'),
      'blocked' => (Icons.block, 'Blocked'),
      _ => null,
    };
    if (spec == null) return null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: ink.house ? MimiBrand.skyBlue.withValues(alpha: 0.18) : ink.tokens!.accentSoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(spec.$1, size: 15, color: ink.ink),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              spec.$2,
              style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: ink.ink),
            ),
          ),
        ],
      ),
    );
  }

  /// The one thing to do, in the state's own words, plus Message where the
  /// server says a message will go through.
  List<Widget> _actions(Map<String, dynamic> card, String relationship, String display, _Ink ink) {
    final doors = widget.doors;
    final subject = _subjectId;
    if (doors == null || subject == null) return const [];

    final requestId = (card['request_id'] as num?)?.toInt();
    final canMessage = card['can_message'] == true;
    final busy = _busy;

    void message() {
      FunnelClient.instance.track('person_card_message_tapped', props: {'door': widget.door});
      doors.message(context, subject, display);
    }

    final buttons = <Widget>[
      switch (relationship) {
        'none' => ink.primary(
            icon: Icons.person_add_alt_1,
            label: 'Add to community',
            onPressed: busy
                ? null
                : () => _act(() => doors.add(context, subject), event: 'person_card_request_sent'),
          ),
        'awaiting_you' when requestId != null => ink.primary(
            icon: Icons.check,
            label: 'Accept request',
            onPressed: busy
                ? null
                : () => _act(() => doors.accept(context, requestId), event: 'person_card_request_accepted'),
          ),
        'requested' when requestId != null => ink.pill(
            icon: Icons.schedule,
            label: 'Requested',
            onPressed: busy ? null : () => _confirmCancel(requestId),
          ),
        _ => const SizedBox.shrink(),
      },
      if (canMessage)
        relationship == 'community'
            ? ink.primary(
                icon: Icons.chat_bubble_outline,
                label: 'Message',
                onPressed: message,
              )
            : ink.pill(icon: Icons.chat_bubble_outline, label: 'Message', onPressed: message),
      if (relationship == 'awaiting_you' && requestId != null)
        ink.link(
          label: 'Not now',
          onPressed: busy ? null : () => _act(() => doors.decline(context, requestId)),
        ),
    ].where((w) => w is! SizedBox).toList();

    if (buttons.isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        runSpacing: 10,
        children: buttons,
      ),
    ];
  }

  /// When the card can say little, it says why in one line.
  String? _honestLine(String relationship, bool isToken) {
    if (relationship != 'unavailable') return null;
    if (isToken) {
      return "They joined by link, so there's no profile here – just the name they gave.";
    }
    if (widget.doors == null) {
      return 'Sign in to Mimi to see more of who they are and add them to your community.';
    }
    return null;
  }
}

// ── THE HERO ───────────────────────────────────────────────────────────────

class _Hero extends StatelessWidget {
  const _Hero({
    required this.seed,
    required this.avatar,
    required this.initial,
    required this.backdrop,
    required this.ink,
    this.framed = true,
  });

  final String seed;
  final String avatar;
  final String initial;
  final String backdrop;
  final _Ink ink;

  /// Its own sheet: rounded top and its own close. False inside a panel page.
  final bool framed;

  static const double _band = 140;
  static const double _face = 104;

  @override
  Widget build(BuildContext context) {
    final tint = _tintFor(seed);
    final deep = HSLColor.fromColor(tint).withLightness(0.62).withSaturation(0.58).toColor();
    // A second hue a third of the way round the wheel, so the band is a
    // gradient between two colours rather than one colour getting lighter.
    final other = HSLColor.fromColor(tint)
        .withHue((HSLColor.fromColor(tint).hue + 120) % 360)
        .withLightness(0.82)
        .toColor();
    final photo = avatar.startsWith('http');

    return SizedBox(
      height: _band + _face / 2 + 4,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // The band: their tint washing into the sky, then the picture as a
          // mood on top of it, fading to the white of the sheet.
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: _band,
            child: ClipRRect(
              borderRadius: framed ? const BorderRadius.vertical(top: Radius.circular(20)) : BorderRadius.zero,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [deep, tint, other],
                        stops: const [0, 0.5, 1],
                      ),
                    ),
                  ),
                  if (backdrop.isNotEmpty)
                    Opacity(
                      opacity: 0.55,
                      child: ImageFiltered(
                        imageFilter: ImageFilter.blur(sigmaX: 22, sigmaY: 22, tileMode: TileMode.clamp),
                        child: Image.network(
                          backdrop,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  // Soft light circles: depth without a second picture.
                  Positioned(
                    right: -30,
                    top: -40,
                    child: _Orb(size: 150, color: Colors.white.withValues(alpha: 0.22)),
                  ),
                  Positioned(
                    left: -24,
                    bottom: -56,
                    child: _Orb(size: 120, color: Colors.white.withValues(alpha: 0.16)),
                  ),
                  // Fading into the ground it sits on – white, or the event's surface.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          ink.sheet.withValues(alpha: 0),
                          ink.sheet.withValues(alpha: 0),
                          ink.sheet.withValues(alpha: 0.7),
                        ],
                        stops: const [0, 0.65, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (framed)
          Positioned(
            top: 10,
            right: 10,
            child: IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.close, size: 19),
              style: IconButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.85),
                foregroundColor: context.house.pillInk,
                fixedSize: const Size.square(kChromeButtonSize),
                minimumSize: const Size.square(kChromeButtonSize),
                padding: EdgeInsets.zero,
              ),
            ),
          ),
          // The face, large, in a white ring across the band's edge.
          Positioned(
            top: _band - _face / 2 - 4,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                width: _face + 8,
                height: _face + 8,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: ink.sheet,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: context.house.text.withValues(alpha: 0.10),
                      blurRadius: 16,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: ClipOval(
                  child: photo
                      ? Image.network(
                          avatar,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _Monogram(text: initial, tint: tint),
                        )
                      : _Monogram(text: avatar.isNotEmpty ? avatar : initial, tint: tint),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );
}

/// Their initial (or the emoji they chose) on their own tint. Never scaled
/// with the text size: it is a picture of a letter inside a fixed circle.
class _Monogram extends StatelessWidget {
  const _Monogram({required this.text, required this.tint});
  final String text;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.alphaBlend(Colors.white.withValues(alpha: 0.35), tint), tint],
        ),
      ),
      child: Center(
        child: MediaQuery.withNoTextScaling(
          child: Text(
            text,
            style: mimiHeaderStyle(
              TextStyle(fontSize: 42, fontWeight: FontWeight.w800, color: context.house.text),
            ),
          ),
        ),
      ),
    );
  }
}

// ── EVENTS TOGETHER ────────────────────────────────────────────────────────

class _MutualStrip extends StatelessWidget {
  const _MutualStrip({required this.events, required this.onTap, required this.ink, this.onDismiss});

  final List<Map<String, dynamic>> events;
  final _Ink ink;
  final void Function(int index, Map<String, dynamic> event)? onTap;

  /// Your own card's memories only: the ✕ that takes one off your profile.
  final void Function(int index, Map<String, dynamic> event)? onDismiss;

  @override
  Widget build(BuildContext context) {
    // Wider tiles at a large text size, so a title still gets whole words a
    // line; the strip scrolls sideways either way.
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    final width = 156 * (1 + (scale - 1) * 0.6);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < events.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              SizedBox(
                width: width,
                child: _EventTile(
                  event: events[i],
                  ink: ink,
                  onTap: onTap == null ? null : () => onTap!(i, events[i]),
                  onDismiss: onDismiss == null ? null : () => onDismiss!(i, events[i]),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({required this.event, required this.onTap, required this.ink, this.onDismiss});

  final Map<String, dynamic> event;
  final _Ink ink;
  final VoidCallback? onTap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final title = '${event['title'] ?? ''}';
    final cover = '${event['cover'] ?? ''}';
    final glyph = _glyph('${event['icon'] ?? ''}');
    final when = _dayLabel(event['date']?.toString(), 'MMM y');
    final tint = _tintFor(title);

    Widget art = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tint, Color.alphaBlend(MimiBrand.skyBlue.withValues(alpha: 0.45), tint)],
        ),
      ),
      child: Center(
        child: MediaQuery.withNoTextScaling(
          child: glyph.isEmpty
              ? const Icon(Icons.celebration_outlined, size: 34, color: Colors.white)
              : Text(glyph, style: const TextStyle(fontSize: 36)),
        ),
      ),
    );
    if (cover.startsWith('http')) {
      art = Stack(
        fit: StackFit.expand,
        children: [
          art,
          Image.network(cover, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
        ],
      );
    }

    final tile = Material(
      color: ink.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: ink.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: 92, child: art),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: ink.text, height: 1.25),
                  ),
                  if (when.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(when, style: TextStyle(fontSize: MimiType.caption, color: ink.muted)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (onDismiss == null) return tile;
    final id = event['id'];
    // The tile sizes the stack (the strip measures intrinsic heights).
    return Stack(
      fit: StackFit.passthrough,
      children: [
        tile,
        Positioned(
          top: 6,
          right: 6,
          child: Material(
            color: context.house.card,
            shape: const CircleBorder(),
            elevation: 1,
            child: IconButton(
              key: ValueKey('profile-memory-dismiss-$id'),
              tooltip: 'Take off my profile',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              color: context.house.circleInk,
              icon: const Icon(Icons.close_rounded),
              onPressed: onDismiss,
            ),
          ),
        ),
      ],
    );
  }
}

// ── WHAT THEY'RE HOSTING ───────────────────────────────────────────────────

class _HostingRow extends StatelessWidget {
  const _HostingRow({required this.event, required this.ink});
  final Map<String, dynamic> event;
  final _Ink ink;

  @override
  Widget build(BuildContext context) {
    final url = '${event['url'] ?? ''}';
    final glyph = _glyph('${event['icon'] ?? ''}');
    final cadence = '${event['label'] ?? ''}';
    final day = _dayLabel(event['date']?.toString(), 'EEE d MMM');
    final sub = cadence.isNotEmpty ? cadence : day;

    return InkWell(
      onTap: url.isEmpty ? null : () => openExternalUrl(url),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: ink.ground, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: MediaQuery.withNoTextScaling(
                child: glyph.isEmpty
                    ? Icon(Icons.event_outlined, size: 19, color: ink.ink)
                    : Text(glyph, style: const TextStyle(fontSize: MimiType.section)),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${event['title'] ?? ''}',
                    style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: ink.text),
                  ),
                  if (sub.isNotEmpty)
                    Text(sub, style: TextStyle(fontSize: MimiType.caption, color: ink.muted)),
                ],
              ),
            ),
            if (url.isNotEmpty) ...[
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, size: 18, color: ink.muted),
            ],
          ],
        ),
      ),
    );
  }
}
