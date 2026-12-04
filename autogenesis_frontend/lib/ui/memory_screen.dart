import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import '../services/user_channel_service.dart';
import '../models/build.dart';
import '../widgets/adder_avatar.dart';
import '../widgets/media_actions.dart';
import '../widgets/person_sheet.dart';
import '../widgets/event_artwork.dart';
import '../widgets/media_page.dart';
import '../widgets/mimi_wordmark.dart';
import '../widgets/photo_pager.dart';
import '../widgets/mimi_ui.dart';

/// ONE MEMORY — the platform's own view of an event that has happened,
/// reached from the archive wall WITHOUT opening the event.
///
/// That is the whole reason it exists. Browsing what you have been to is a
/// different activity from revisiting one event: you swipe through the
/// pictures. The event's own after page is still the total thing and is one
/// tap away — this is the surface in front of it.
///
/// UNIFORM ON PURPOSE, which is the opposite of how a page is judged. A page
/// should look like its own occasion; a gallery you are swiping through should
/// not change shape under your thumb. The event's identity rides the artwork,
/// its name and its colours rather than the layout.
class MemoryScreen extends StatefulWidget {
  const MemoryScreen({
    super.key,
    required this.memory,
    required this.onOpenEvent,
    this.onLike,
    this.onPin,
    this.downloadUrl,
    this.zipUrl,
    this.onAskToJoin,
    this.onSignIn,
  });

  /// The `archive_memory` payload: title, icon, when, art, media, came.
  final Map<String, dynamic> memory;

  /// Into the event itself — the after page, which holds everything this
  /// summarises plus everything the page itself does.
  final VoidCallback onOpenEvent;

  /// MEMORIES-PLAN §2 — like or unlike one photograph. Answers with the
  /// server's own `likes` / `liked` for that picture, or null when the call
  /// failed, which is this screen's cue to put the heart back where it was.
  /// Absent means no hearts at all, which is what an older host gives it.
  final Future<Map<String, dynamic>?> Function(String mediaRef, bool liked)?
      onLike;

  /// MEMORIES-PLAN §4 — pin this picture as the event's face on the wall, or
  /// unpin with an empty ref. Drawn only when the payload says `can_pin`, and
  /// checked again by the server.
  final Future<String?> Function(String mediaRef)? onPin;

  /// Saving (Sep 16 2026): what to fetch to keep one picture or clip, and a
  /// browser's zip of the whole event. See `MediaHooks`.
  final Future<Map<String, dynamic>?> Function(String url)? downloadUrl;
  final Future<String?> Function()? zipUrl;

  /// PUBLIC-MEMORIES-PLAN — under a PUBLIC memory reached by the event's own
  /// link: somebody who went but never RSVP'd asks the host to let them in
  /// (`request_join`); a yes makes them a member and the event opens. Absent,
  /// no ask is offered.
  final Future<void> Function()? onAskToJoin;

  /// The same door for somebody signed out: asking needs a name, so it is
  /// "sign in to ask the host" (WALK-LOG journey 6 – the private door offered
  /// it and the public memory did not, so a guest who went and lost the link
  /// on their device had no way back from the prettier of the two).
  final VoidCallback? onSignIn;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  final PageController _pages = PageController();
  int _index = 0;

  /// HELD RATHER THAN DERIVED, because a like changes it. The payload itself
  /// stays as it arrived; this is the copy the screen edits, so an optimistic
  /// heart has somewhere to live and a failed call has something to undo.
  late final List<Map<String, dynamic>> _media = _readMedia();

  /// The pinned picture's ref, or empty for none. Local because pinning one
  /// unpins whatever was pinned before and the wall behind us has already
  /// been told to forget its cached tile.
  late String _pin = widget.memory['pin']?.toString() ?? '';

  /// Whether a request is in flight for this ref, so a fast double tap does
  /// not send two.
  final Set<String> _busy = <String>{};
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    // DAYS-AND-SLOTS-PLAN §E: a memory read as its days.
    if (_days.isNotEmpty) {
      FunnelClient.instance.track('memory_days_shown', buildId: (widget.memory['id'] as num?)?.toInt(), props: {'days': _days.length - 1});
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  /// DAYS-AND-SLOTS-PLAN §A3 – an event that ran several days, as its days:
  /// `[{day: 1, label: "Day 1 · Fri 3"}, …, {day: "after", label:
  /// "Afterwards"}]`. Empty on one day.
  List<Map<String, dynamic>> get _days {
    final raw = widget.memory['days'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((d) => Map<String, dynamic>.from(d)).toList();
  }

  /// The day a picture belongs to, as the line says it, or null.
  String? _dayOf(Map<String, dynamic>? photo) {
    final day = photo?['day'];
    if (day == null) return null;
    for (final d in _days) {
      if ('${d['day']}' == '$day') return d['label']?.toString();
    }
    return null;
  }

  List<Map<String, dynamic>> _readMedia() {
    final raw = widget.memory['media'];
    if (raw is! List) return <Map<String, dynamic>>[];
    return raw
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((m) => (m['url']?.toString() ?? '').isNotEmpty)
        .toList();
  }

  /// Hosts only, and only for a picture the platform can identify: a like and
  /// a pin both key on the page's own row id, and a row without one gets no
  /// control rather than one that will not stick.
  bool get _canPin => widget.memory['can_pin'] == true && widget.onPin != null;

  static String _refOf(Map<String, dynamic> item) =>
      item['id']?.toString() ?? '';

  // A LIKE IS OPTIMISTIC AND THEN CORRECTED. The heart moves under the thumb,
  // and the server's own count replaces the guess when it answers — somebody
  // else may have liked the same picture while this screen sat open. A failed
  // call puts it back rather than leaving a heart that means nothing.
  Future<void> _toggleLike(Map<String, dynamic> item) async {
    final ref = _refOf(item);
    final like = widget.onLike;
    if (ref.isEmpty || like == null || _busy.contains(ref)) return;

    final wasLiked = item['liked'] == true;
    final wasCount = (item['likes'] as num?)?.toInt() ?? 0;

    setState(() {
      _busy.add(ref);
      item['liked'] = !wasLiked;
      item['likes'] = wasCount + (wasLiked ? -1 : 1);
    });

    final result = await like(ref, !wasLiked);
    if (!mounted) return;

    setState(() {
      _busy.remove(ref);
      if (result == null) {
        item['liked'] = wasLiked;
        item['likes'] = wasCount;
      } else {
        item['liked'] = result['liked'] == true;
        item['likes'] =
            (result['likes'] as num?)?.toInt() ?? item['likes'] as int? ?? 0;
      }
    });
  }

  // THE COVER IS SHARED, so this is a host changing what everybody sees, and
  // tapping the pinned picture again takes the pin off — back to the automatic
  // precedence, which is the state a host who never opens this gets anyway.
  Future<void> _togglePin(Map<String, dynamic> item) async {
    final ref = _refOf(item);
    final pin = widget.onPin;
    if (ref.isEmpty || pin == null || _busy.contains(ref)) return;

    final wanted = _pin == ref ? '' : ref;
    setState(() => _busy.add(ref));
    final result = await pin(wanted);
    if (!mounted) return;

    setState(() {
      _busy.remove(ref);
      if (result != null) _pin = result;
    });

    if (!mounted) return;
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("That didn't stick. Try again in a moment.")),
      );
    }
  }

  /// Whether the event itself is still open to this viewer. Absent on an
  /// older payload, which only ever reached members, so it reads as true.
  bool get _canOpen => widget.memory['can_open'] as bool? ?? true;

  /// PUBLIC-MEMORIES-PLAN — a PUBLIC memory, for somebody who was not there:
  /// what its people shared and nothing else. Read-only: no hearts (a like is
  /// for the people who were there), no cover, no saving, no door in.
  bool get _public => widget.memory['public'] == true;

  /// MEMORIES-PLAN §5 — a recurring event is ONE memory with rounds inside it.
  /// Each archived round: `round`, `date`, `count`. Empty for the ordinary
  /// event, which is most of them.
  List<Map<String, dynamic>> get _rounds {
    final raw = widget.memory['rounds'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// The page's own word for a round - "week", "session", "match". "Round" is
  /// the platform's fallback, used only when the page never said better.
  String get _roundNoun {
    final l = widget.memory['round_label']?.toString().trim() ?? '';
    return l.isEmpty ? 'Round' : l;
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  Map<String, dynamic> get _came {
    final raw = widget.memory['came'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  Color get _accent {
    final art = widget.memory['art'];
    final hex = art is Map ? art['accent']?.toString() : null;
    return _parseHex(hex) ?? MimiBrand.skyBlue;
  }

  static Color? _parseHex(String? hex) {
    if (hex == null) return null;
    final v = hex.replaceFirst('#', '').trim();
    if (v.length != 6) return null;
    final n = int.tryParse(v, radix: 16);
    return n == null ? null : Color(0xFF000000 | n);
  }

  /// The host's own cover, used ONLY when the pointer holds no pictures. It is
  /// never a duplicate: the tile prefers a memory photo, so a cover reaches
  /// here exactly when there were no memory photos to prefer.
  List<Map<String, dynamic>> get _cover {
    final art = widget.memory['art'];
    final url = art is Map ? art['photo']?.toString() : null;
    if (url == null || url.isEmpty) return const [];
    return [
      {'url': url}
    ];
  }

  @override
  Widget build(BuildContext context) {
    final media = _media.isEmpty ? _cover : _media;
    final title = widget.memory['title']?.toString() ?? 'An event';
    final icon = widget.memory['icon']?.toString() ?? '';

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          icon.isEmpty ? title : '$icon  $title',
          style: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w600),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_media.isNotEmpty && !_public)
            MediaSaveMenu(
              onSaveOne: () => saveMedia(context, _media[_index.clamp(0, _media.length - 1)], _hooks(title),
                  number: _index + 1),
              onSaveAll: () => saveAllMedia(context, _media, _hooks(title)),
              allCount: _media.length,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: media.isEmpty ? _noPictures() : _swiper(media)),
            _footer(media),
          ],
        ),
      ),
    );
  }

  // THE PICTURES ARE THE SURFACE. One per page, swiped, on black — the frame
  // a photograph is looked at in.
  Widget _swiper(List<Map<String, dynamic>> media) {
    return Stack(
      children: [
        PhotoPager(
          controller: _pages,
          itemCount: media.length,
          onPageChanged: (i) => setState(() => _index = i),
          // A picture, or a clip that plays (widgets/media_page.dart).
          itemBuilder: (context, i) => MediaPage(
            item: media[i],
            accent: _accent,
            // M6: with no photos the one picture is the event's own cover,
            // so it is spoken as the event, not as "Photo".
            semanticLabel: _media.isEmpty ? widget.memory['title']?.toString() : null,
          ),
        ),
        if (media.length > 1)
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < media.length && i < 12; i++)
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i == _index ? Colors.white : Colors.white24,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  MediaHooks _hooks(String title) => MediaHooks(
        downloadUrl: widget.downloadUrl,
        zipUrl: widget.zipUrl,
        album: title,
        buildId: (widget.memory['id'] as num?)?.toInt(),
      );

  // An event nobody photographed is still a memory — who came and when is
  // most of it. The empty state says so rather than reading as a failure.
  //
  // ON ITS OWN FACE (WALK-LOG journey 6, note 12). A public memory with no
  // photos was a black screen with a grey line in it — the one view a
  // stranger gets of the night, and it looked broken. The memory already
  // knows its face: `art` is the picture its Memories tile draws (the event's
  // artwork, or its emoji on its own colours — a cover photo never reaches
  // here, `_cover` has already made it the one picture). So the empty state
  // is that tile, full-screen, with the line over it.
  Widget _noPictures() {
    final art = widget.memory['art'];
    final event = Build(
      id: (widget.memory['id'] as num?)?.toInt() ?? 0,
      title: widget.memory['title']?.toString(),
      icon: widget.memory['icon']?.toString(),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        EventArtwork(
          event: event,
          art: art is Map ? Map<String, dynamic>.from(art) : null,
          borderRadius: BorderRadius.zero,
          glyphSize: 96,
          // The title is in the bar above; the line below is what is said.
          labelled: false,
        ),
        // A soft fade to the footer's black, so the line reads over any
        // artwork and the page does not end in a hard edge.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.black54, Colors.black],
              stops: [0.45, 0.8, 1],
            ),
          ),
        ),
        Positioned(
          left: 32,
          right: 32,
          bottom: 28,
          child: Text(
            'No pictures from this one.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.9),
              fontSize: MimiType.lead,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _footer(List<Map<String, dynamic>> media) {
    final names = _came['names'];

    // WHICH ROUND THIS PHOTOGRAPH IS FROM, when the event has rounds. It
    // changes the whole line rather than adding to it: a rollover CLEARS the
    // RSVPs, so the event-level headcount is the LIVE round's number and would
    // be a lie printed under a picture from the spring. The round carries its
    // own count and its own day.
    final photo = media.isEmpty || _index >= media.length ? null : media[_index];
    final caption = photo?['caption']?.toString();
    final roundNo = photo?['round'];
    final round = roundNo is int
        ? _rounds.firstWhere(
            (r) => r['round'] == roundNo,
            orElse: () => const <String, dynamic>{},
          )
        : const <String, dynamic>{};

    final count = round.isNotEmpty ? round['count'] : _came['count'];
    final when = _friendlyDate(
        (round['date'] ?? photo?['round_date'] ?? widget.memory['when'])
            ?.toString());

    // §A3: the day it belongs to leads the line on a several-day event
    // ("Day 2 · Sat 4", "Afterwards"), in place of the event's first day.
    final day = _dayOf(photo);

    final line = [
      if (roundNo is int) '${_capitalize(_roundNoun)} $roundNo',
      if (day != null) day else if (when != null) when,
      if (count is int && count > 0) count == 1 ? '1 person' : '$count people',
    ].join(' · ');

    return Container(
      color: Colors.black,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // WHO ADDED THIS ONE (owner, Sep 19 2026): their face and name, a
          // tap into their card. Only when the server sent them – the event's
          // own guest-list rule decides.
          if (photo != null && adderOf(photo) != null) ...[
            _adderLine(adderOf(photo)!),
            const SizedBox(height: 10),
          ],
          if (caption != null && caption.isNotEmpty) ...[
            Text(caption, style: const TextStyle(color: Colors.white, fontSize: MimiType.lead)),
            const SizedBox(height: 10),
          ],
          if (line.isNotEmpty)
            Text(
              line,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: MimiType.body),
            ),
          // Why this is fewer pictures than the people who went can see.
          if (_public) ...[
            const SizedBox(height: 6),
            Text(
              'Shared by the people who went',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: MimiType.caption),
            ),
          ],
          // THE HEART, and — for a host — the cover. Both key on the page's own
          // row id, so a picture the platform cannot identify gets neither
          // rather than a control that would not stick. The host's cover
          // fallback has no id either, which is correct: there is nothing there
          // to like but the event's own poster.
          if (photo != null && _refOf(photo).isNotEmpty && !_public) ...[
            const SizedBox(height: 12),
            _photoActions(photo),
          ],
          // WHO CAME is what somebody opens an archive for. Absent entirely
          // when the event's guest-list gate does not admit this viewer —
          // the count stays, the names do not.
          // On an event with rounds the chips stand down. `came.names` is the
          // roster of the LIVE round - a rollover clears the RSVPs - so under a
          // photograph from the spring it would name the wrong people. Who came
          // to a given round is on the event's own "Past rounds" sheet, behind
          // the same gate.
          if (names is List && names.isNotEmpty && roundNo is! int) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final n in names.take(24))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$n',
                      style: const TextStyle(color: Colors.white, fontSize: MimiType.rowLine),
                    ),
                  ),
              ],
            ),
          ],
          // THE DOOR, WHEN THERE IS ONE. A memory outlives membership, so a
          // person removed from an event they went to still has the pictures
          // and no longer has the page. Offering the way through and then
          // being refused is worse than not offering it; the server says
          // which it is.
          if (_public && widget.onAskToJoin != null) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _asked
                    ? null
                    : () async {
                        setState(() => _asked = true);
                        try {
                          await widget.onAskToJoin!();
                        } catch (_) {
                          // Best-effort, like the ask-to-join landing: the
                          // host gets it or does not, and the button settles.
                        }
                      },
                style: TextButton.styleFrom(foregroundColor: _accent, padding: EdgeInsets.zero),
                child: Text(_asked ? 'Asked – the host will see your name' : 'I went – ask the host to let me in'),
              ),
            ),
          ] else if (_public && widget.onSignIn != null) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: widget.onSignIn,
                style: TextButton.styleFrom(foregroundColor: _accent, padding: EdgeInsets.zero),
                child: const Text('I went – sign in to ask the host'),
              ),
            ),
          ],
          if (_canOpen) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: widget.onOpenEvent,
                style: TextButton.styleFrom(
                    foregroundColor: _accent, padding: EdgeInsets.zero),
                child: const Text('Open the event'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ONE ROW: the heart with its count, and the host's cover pin.
  //
  // The count is shown only once somebody has liked something. A zero beside
  // every photograph on a wall of six people's night reads as a scoreboard
  // nobody is winning, which is the same argument §4 used to cut the count from
  // the top of the grid.
  Widget _adderLine(Map<String, dynamic> person) {
    final account = UserChannelService.active;
    final open = account != null && adderHasProfile(person)
        ? () => showPersonSheet(context, account.personCard, '${person['key']}', account: account, door: 'account')
        : null;
    return InkWell(
      onTap: open,
      borderRadius: BorderRadius.circular(20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The line itself is the button; the face is drawing beside it.
          ExcludeSemantics(child: AdderAvatar(person: person, size: 24)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              'Added by ${person['name'] ?? 'Guest'}',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: MimiType.body),
            ),
          ),
        ],
      ),
    );
  }

  Widget _photoActions(Map<String, dynamic> photo) {
    final ref = _refOf(photo);
    final liked = photo['liked'] == true;
    final count = (photo['likes'] as num?)?.toInt() ?? 0;
    final pinned = _pin == ref;

    return Row(
      children: [
        if (widget.onLike != null)
          // M6: a heart and a number, said as what they are.
          Semantics(
            button: true,
            label: [
              liked ? 'Unlike' : 'Like',
              if (count > 0) count == 1 ? '1 like' : '$count likes',
            ].join(', '),
            // The drawn number is in the label, so what is under it is left
            // out — which takes the InkWell's tap with it, so the node
            // carries the same tap itself.
            excludeSemantics: true,
            onTap: () => _toggleLike(photo),
            child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => _toggleLike(photo),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    liked ? Icons.favorite : Icons.favorite_border,
                    size: 20,
                    color: liked ? _accent : Colors.white.withValues(alpha: 0.7),
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '$count',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.75),
                        fontSize: MimiType.body,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          ),
        const Spacer(),
        if (_canPin)
          TextButton.icon(
            onPressed: () => _togglePin(photo),
            style: TextButton.styleFrom(
              foregroundColor:
                  pinned ? _accent : Colors.white.withValues(alpha: 0.7),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            icon: Icon(
              pinned ? Icons.push_pin : Icons.push_pin_outlined,
              size: 16,
            ),
            label: Text(
              pinned ? 'Cover' : 'Make cover',
              style: const TextStyle(fontSize: MimiType.rowLine),
            ),
          ),
      ],
    );
  }

  // "4 October 2026" reads as a date on a keepsake; the ISO string does not.
  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  String? _friendlyDate(String? iso) {
    if (iso == null || iso.isEmpty) return null;
    final d = DateTime.tryParse(iso);
    if (d == null) return null;
    return '${d.day} ${_months[d.month - 1]} ${d.year}';
  }
}
