part of '../miniapp_screen.dart';

// The member roster and the invite panel.
// Split out of miniapp_screen.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in miniapp_screen.dart.

// ============================================================================
// PEOPLE HUB PARTS — the two-button action row and the inline member roster.
// ============================================================================

/// How many roster rows show before the list collapses behind "Show all".
/// The point is Access: a big app must not push the visibility ladder off the
/// bottom of the hub.
const int _kRosterPreview = 5;

/// What a corrected address got, in the host's words. "none": EmailConsent
/// (owner, Sep 29 2026) – Mimi emails an address a host typed only at their
/// school or work, so the fix is saved and nothing went.
String fixedLine(String email, String sent) => sent == 'none'
    ? "Saved. Mimi only emails invitations at your school or work – share the event's link with them, or send it from your own email."
    : 'Sent to $email.';

/// The member roster: People's Guests half – the hosts and adding a
/// co-host, then the guest list with Invite and Check in on its title.
///
/// EVERYTHING ABOUT A PERSON IS ON THAT PERSON (owner, Sep 27 2026): a guest
/// who wrote to the hosts privately has their words on their row, and the
/// row answers them; "Add a co-host" is the last row of the hosts' card,
/// wherever that card is drawn; a guest's own line to the hosts is on the
/// host's row. A host's rows for guests carry no Message – a host never writes
/// first to a hand-picked guest (MESSAGES-PLAN); the person card still has it.
/// Past that, a row has its overflow for everything a manager can do.
/// Account-less participants (people who joined by link and named themselves)
/// have no user to message, so they get the overflow only.
class _MemberRoster extends StatefulWidget {
  final BuildChannelService svc;
  final UserChannelService userChannelSvc;

  /// Opens Invite – on the list's title, and the empty list's one next
  /// step. Null (a guest the host keeps from inviting) leaves it out.
  final VoidCallback? onInvite;

  /// Opens the check-in door, on the list's title; null when the event
  /// checks nobody in.
  final VoidCallback? onCheckIn;

  /// The list People has already read, so opening Guests does not read it
  /// twice; every fresh read goes back through [onDirectory].
  final Map<String, dynamic>? directory;
  final ValueChanged<Map<String, dynamic>>? onDirectory;

  const _MemberRoster({
    required this.svc,
    required this.userChannelSvc,
    this.onInvite,
    this.onCheckIn,
    this.directory,
    this.onDirectory,
  });

  @override
  State<_MemberRoster> createState() => _MemberRosterState();
}

class _MemberRosterState extends State<_MemberRoster> {
  List<Map<String, dynamic>> _members = const [];
  // "Not allowed back": people a host removed and did not let back in. The
  // server sends it to managers only.
  List<Map<String, dynamic>> _banned = const [];
  // UX-AUDIT-4 M2: every address that bounced, each with its own field. The
  // server sends it to hosts only.
  List<Map<String, dynamic>> _bounced = const [];
  final Set<String> _unbanning = {};
  bool _canManage = false;
  // HOST-PLAN §2: only the owner names co-hosts.
  bool _canSetCohost = false;
  // Guest privacy: this viewer sees the hosts and themselves only.
  bool _rosterLocked = false;
  // …until this moment, when the guest list has its own reveal pending.
  DateTime? _listRevealAt;
  bool _loading = true;

  /// Answer groups showing every row rather than the first few.
  final Set<String> _openGroups = {};

  /// The event's palette. The roster is drawn inside the People panel, and
  /// everything inside an event wears the event.
  DesignTokens get _t =>
      EventPanelScope.maybeOf(context)?.tokens ??
      DesignTokens.fallback(Theme.of(context).brightness);

  /// "Wrote to you": the guests' private lines, for a host's guest list.
  List<Map<String, dynamic>> _lines = const [];
  bool get _showsLines => widget.svc.isHost;

  /// Adding a co-host, open under the hosts' card.
  bool _adding = false;
  final TextEditingController _addCtrl = TextEditingController();
  String _addQ = '';
  bool _invitingCohost = false;
  final Set<String> _elevating = {};

  @override
  void initState() {
    super.initState();
    final d = widget.directory;
    if (d != null) {
      _take(d);
    } else {
      _load();
    }
    if (_showsLines) {
      widget.svc.hostThreadChanged.addListener(_loadLines);
      _loadLines();
    }
    // LIVE (walk, Oct 1 2026): a guest answering while the host sits on this
    // list left it saying "Nobody yet" until People was closed and opened
    // again. The channel's answer signal re-reads it, as the check-in door
    // already does.
    widget.svc.rsvpChanged.addListener(_load);
  }

  @override
  void dispose() {
    widget.svc.rsvpChanged.removeListener(_load);
    if (_showsLines) widget.svc.hostThreadChanged.removeListener(_loadLines);
    _addCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLines() async {
    final list = await widget.svc.hostThreads();
    if (!mounted || list == null) return;
    setState(() => _lines = list);
  }

  Future<void> _load() async {
    try {
      final d = await widget.svc.membersDirectory();
      if (!mounted) return;
      setState(() => _take(d));
      widget.onDirectory?.call(d);
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _take(Map<String, dynamic> d) {
    // Copies: rows are changed in place (a co-host made, a guest kept), and
    // the list People holds is not this card's to change.
    List<Map<String, dynamic>> rows(String k) =>
        [for (final m in (d[k] as List? ?? const [])) Map<String, dynamic>.from(m as Map)];
    _members = rows('members');
    _banned = rows('banned');
    _bounced = rows('bounced');
    _canManage = d['can_manage'] == true;
    _canSetCohost = d['can_set_cohost'] == true;
    _rosterLocked = d['roster_locked'] == true;
    _listRevealAt = DateTime.tryParse('${d['list_reveal_at'] ?? ''}')?.toLocal();
    _loading = false;
  }

  static bool _pageHasRsvp(dynamic node) {
    if (node is Map) {
      if (node['type'] == 'Rsvp') return true;
      return node.values.any(_pageHasRsvp);
    }
    if (node is List) return node.any(_pageHasRsvp);
    return false;
  }

  /// Account members carry a real user id (int); participants carry a token.
  /// Everything social — DMs, blocking — needs the former.
  int? _accountId(Map<String, dynamic> m) =>
      m['kind'] == 'participant' ? null : int.tryParse('${m['user_id']}');

  void _message(Map<String, dynamic> m) {
    final id = _accountId(m);
    if (id == null) return;
    showDmThreadSheet(
      context: context,
      userChannelSvc: widget.userChannelSvc,
      peerUserId: id,
      peerName: '${m['signature_name'] ?? 'Member'}',
      peerSignatureFont: m['signature_font']?.toString(),
    );
  }

  /// Came by the link → a member: kept on the event, and let in when it is
  /// invite-only. The server's `resolve_link_participants`, for one person.
  Future<void> _keep(Map<String, dynamic> m) async {
    final res = await widget.svc.resolveLinkParticipants(keep: ['${m['user_id']}'], door: 'people_row');
    if (!mounted) return;
    if (res != null) {
      setState(() => m.remove('via'));
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text("${m['signature_name'] ?? 'They'} stays on the event.")),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Couldn't do that – try again."), backgroundColor: Colors.red),
      );
    }
  }

  // HOST-PLAN §2: co-host elevation (accounts only; owner only).
  Future<void> _toggleCohost(Map<String, dynamic> m) async {
    final on = m['is_cohost'] != true;
    final err = await widget.svc.setCohost('${m['user_id']}', on);
    if (!mounted) return;
    if (err == null) {
      setState(() => m['is_cohost'] = on);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(on ? "${m['signature_name'] ?? 'They'} can now run the event with you." : 'Co-host removed.')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
  }

  /// TWO ACTS, ONE DIALOG. "Remove" tidies the list — they can be invited
  /// again. "Remove and don't let back in" also shuts every door to this
  /// event (their link, invites, asking to join) until a host lets them back
  /// in from "Not allowed back" below. Either way a page they have open
  /// closes, and they are only ever told "You're no longer on this event."
  ///
  /// Banning a co-host is the owner's call, so a co-host managing the list
  /// is offered plain Remove for another co-host (the server holds the same
  /// rule).
  Future<void> _remove(Map<String, dynamic> m) async {
    final name = '${m['signature_name'] ?? 'this member'}';
    final isGuest = m['kind'] == 'participant';
    final canBan = m['is_cohost'] != true || _canSetCohost;
    // UX-AUDIT-6 L1: somebody who said going or maybe is planning their
    // evening round it. The host's choice whether they hear (round five's
    // ruling for a turned-down request) – and the dialog says which.
    final tellable = m['rsvp'] == 'going' || m['rsvp'] == 'maybe';
    var tell = false;
    var ban = false;
    // The event's colours for the dialog's rows (it opens over People).
    final t = EventPanelScope.maybeOf(context)?.tokens;
    // ONE CONFIRMING BUTTON (UX-AUDIT-13 X5): "Remove" and "Remove and don't
    // let back in" were two red fills side by side. Keeping them out is a
    // yes/no about the removal, so it is a switch on its row under the words
    // (pattern 3), beside telling them – which was a leading checkbox.
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setDialog) => AlertDialog(
        title: Text('Remove $name?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              [
                "They'll come off this event. Their messages and photos stay, and you can invite them again later.",
                if (!tellable) "They won't be told.",
              ].join('\n\n'),
            ),
            if (canBan || tellable) ...[
              const SizedBox(height: 12),
              EventPanelCard(
                tokens: t,
                platform: t == null,
                indent: 0,
                children: [
                  if (canBan)
                    EventPanelSwitchRow(
                      key: const ValueKey('remove-ban'),
                      tokens: t,
                      platform: t == null,
                      title: "Don't let them back in",
                      subtitle: 'Their link, invites and requests to join stop working until you let them back in.'
                          '${isGuest ? " They joined by link, so this holds for their device and the email they gave." : ''}',
                      value: ban,
                      onChanged: (v) => setDialog(() => ban = v),
                    ),
                  if (tellable)
                    EventPanelSwitchRow(
                      key: const ValueKey('remove-tell'),
                      tokens: t,
                      platform: t == null,
                      title: "Tell them they're off the list",
                      subtitle: "They said ${m['rsvp'] == 'going' ? 'going' : 'maybe'}. Without this they're not told.",
                      value: tell,
                      onChanged: (v) => setDialog(() => tell = v),
                    ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('remove-confirm'),
            style: mimiDangerStyle(),
            onPressed: () => Navigator.pop(c, ban ? 'ban' : 'remove'),
            child: const Text('Remove'),
          ),
        ],
      ),
      ),
    );
    if (choice != 'remove' && choice != 'ban') return;
    final ok = await widget.svc.removeMember('${m['user_id']}', ban: ban, tell: tellable && tell);
    if (!mounted) return;
    if (ok) {
      setState(() => _members.remove(m));
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: Text(ban ? "$name removed – they can't come back in" : '$name removed'),
        ),
      );
      // The "Not allowed back" list is the server's; re-read it.
      if (ban) _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(
          content: Text("Couldn't remove that member"),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _block(int userId, String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Block $name?'),
        // Only what a block actually does (it used to promise "you won't see
        // each other across Mimi", which nothing enforced): the community
        // link goes, messages stop both ways, search stops finding you, and
        // event chats hide each other's messages. Pages and rosters of events
        // you share are not hidden.
        content: const Text(
          "They'll leave your community and can't message you or find you in "
          "search. In event chats you share, you won't see each other's "
          "messages. They aren't told.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: mimiDangerStyle(),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.userChannelSvc.blockUser(userId);
  }

  Future<void> _unban(Map<String, dynamic> b) async {
    final id = '${b['id'] ?? ''}';
    if (id.isEmpty || _unbanning.contains(id)) return;
    setState(() => _unbanning.add(id));
    final ok = await widget.svc.unbanMember(b['id']);
    if (!mounted) return;
    setState(() => _unbanning.remove(id));
    final name = '${b['name'] ?? 'They'}';
    if (ok) {
      setState(() => _banned = _banned.where((e) => '${e['id']}' != id).toList());
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text('$name can come back in – invite them when you like.')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Couldn't do that – try again."), backgroundColor: Colors.red),
      );
    }
  }

  /// "NOT ALLOWED BACK" — managers only (the server sends nobody else the
  /// list), and only when there is somebody on it.
  Widget? _bannedSection() {
    if (!_canManage || _banned.isEmpty) return null;
    final t = _t;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        EventPanelSection('Not allowed back · ${_banned.length}'),
        EventPanelCard(
          children: [
            for (final b in _banned)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(
                  children: [
                    _avatar(
                      {'kind': b['kind']},
                      '${b['name'] ?? ''}',
                      scheme,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${b['name'] ?? 'Someone'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: MimiType.lead, color: t.text),
                          ),
                          if (b['kind'] == 'participant')
                            Text(
                              'joined by link',
                              style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                            ),
                        ],
                      ),
                    ),
                    _unbanning.contains('${b['id']}')
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : TextButton(
                            onPressed: () => _unban(b),
                            style: eventPanelLinkStyle(t, compact: true, house: context.house),
                            child: const Text('Let back in'),
                          ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// UX-AUDIT-4 M2 — "DIDN'T ARRIVE". Every address that bounced, at the top
  /// of the list where the desk's "2 invitations bounced" lands, each in a
  /// field: correct it and what never arrived goes again. Hosts only (the
  /// server sends nobody else the list), and only when there is one. A group
  /// inside the list's card.
  List<Widget> _bouncedGroup() {
    if (!_canManage || _bounced.isEmpty) return const [];
    return [
      _groupLabel("Didn't arrive · ${_bounced.length}"),
      for (final b in _bounced)
        BouncedAddressRow(
          key: ValueKey('bounced-${b['id']}'),
          name: b['name']?.toString(),
          email: '${b['email'] ?? ''}',
          stage: '${b['stage'] ?? 'invited'}',
          onResend: (email) async {
            final id = b['id'] is int ? b['id'] as int : int.tryParse('${b['id']}');
            if (id == null) return "Couldn't do that – try again.";
            final r = await widget.svc.fixGuestEmail(id, email);
            if (r.error == null && mounted) {
              ScaffoldMessenger.of(context).showSnackBarCapped(
                SnackBar(content: Text(fixedLine(email, r.sent))),
              );
              _load();
            }
            return r.error;
          },
        ),
    ];
  }

  /// UX-AUDIT-4 M4 — the host's door for a phoned-in or walk-up "yes".
  Widget? _addByNameLink() {
    if (!_canManage) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: TextButton.icon(
        key: const ValueKey('roster-add-by-name'),
        onPressed: () async {
          final added = await showAddByName(context, widget.svc);
          if (added && mounted) _load();
        },
        style: eventPanelLinkStyle(_t, house: context.house),
        icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
        label: const Text('Add someone manually'),
      ),
    );
  }

  /// UX-AUDIT-4 M4: somebody added by name with no way to reach them yet –
  /// an email or a number, and their invitation goes out.
  Future<void> _addContact(Map<String, dynamic> m) async {
    final id = m['participant_id'] is int ? m['participant_id'] as int : int.tryParse('${m['participant_id']}');
    if (id == null) return;
    final saved = await showAddContactDialog(
      context,
      widget.svc,
      id: id,
      name: '${m['signature_name'] ?? 'them'}',
    );
    if (!saved || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text("Saved for ${m['signature_name'] ?? 'them'}.")),
    );
    _load();
  }

  /// A member's face: their profile icon when the account has one, otherwise
  /// the initial of their signature. Participants who joined by link have no
  /// account and always fall back to the initial.
  Widget _avatar(Map<String, dynamic> m, String name, ColorScheme scheme) {
    final url = m['icon_url']?.toString();
    final emoji = m['icon_emoji']?.toString();
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();

    Widget inner;
    if (url != null && url.isNotEmpty) {
      inner = ClipOval(
        child: Image.network(
          url,
          width: 36,
          height: 36,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Text(
            initial,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: MimiType.body,
              color: eventPanelInk(_t, house: context.house),
            ),
          ),
        ),
      );
    } else if (emoji != null && emoji.isNotEmpty) {
      inner = Text(emoji, style: const TextStyle(fontSize: MimiType.lead));
    } else {
      inner = Text(
        initial,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: MimiType.body,
          color: eventPanelInk(_t, house: context.house),
        ),
      );
    }

    // The house dot: a face or an initial in a circle on the quiet ground.
    return Container(
      width: 36,
      height: 36,
      margin: const EdgeInsets.only(right: 14),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: eventPanelGround(_t, house: context.house),
        shape: BoxShape.circle,
      ),
      child: inner,
    );
  }

  // UX-AUDIT-3 M7: "Paid" – one tap each way. The host's own record; Mimi
  // never touches the money.
  Widget _paidChip(String memberKey, bool paid) {
    final t = _t;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: FilterChip(
        label: Text(paid ? 'Paid' : 'Not paid'),
        selected: paid,
        showCheckmark: paid,
        visualDensity: VisualDensity.compact,
        shape: const StadiumBorder(),
        side: BorderSide.none,
        backgroundColor: eventPanelGround(t, house: context.house),
        selectedColor: t.accentSoft,
        checkmarkColor: eventPanelInk(t, house: context.house),
        labelStyle: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: paid ? eventPanelInk(t, house: context.house) : t.textMuted),
        onSelected: memberKey.isEmpty
            ? null
            : (v) async {
                final err = await widget.svc.rsvpPaid(memberKey, v);
                if (!mounted) return;
                if (err != null) {
                  ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err)));
                }
                setState(() {});
              },
      ),
    );
  }

  Widget _row(Map<String, dynamic> m, ColorScheme scheme) {
    final name = '${m['signature_name'] ?? 'Member'}';
    final isOwnerRow = m['is_owner'] == true;
    final accountId = _accountId(m);
    final me = widget.userChannelSvc.userId;
    final isMe = accountId != null && accountId == me;
    // Only where a message will go through: the server marks the people in
    // this viewer's community (`can_message`). An older server sends no flag,
    // and then the button stays as it was.
    final isCohost = m['is_cohost'] == true;
    final viewerIsHost = widget.svc.isHost;
    // Not on a host's rows for guests (owner, Sep 27 2026).
    final canMessage = accountId != null &&
        !isMe &&
        m['can_message'] != false &&
        !(viewerIsHost && !isOwnerRow && !isCohost);
    // A guest's own line to the hosts, on the host's row once they have
    // written (their RSVP card starts one).
    final ownLine = !viewerIsHost && isOwnerRow && widget.svc.ownHostLine?['started'] == true;
    final canRemove = _canManage && !isOwnerRow && !isMe;
    final canBlock = accountId != null && !isMe && !isOwnerRow;
    final canSetCohost = _canSetCohost && !isOwnerRow && !isMe && accountId != null;
    // Came by the link: a host can keep them (they become a member, and get
    // in on an invite-only event), or Remove / don't let back in below.
    final canKeep = widget.svc.isHost && m['via'] == 'link';
    // UX-AUDIT-4 M4: on the list by name (the server says so to hosts only),
    // with no email or number yet – one can be added, and the invitation
    // goes out then.
    final byName = m['added'] == true;
    final canAddContact = _canManage && byName && m['has_contact'] == false;

    final memberKey = '${m['user_id'] ?? ''}';
    // No "Message privately" here any more (MESSAGES-PLAN, Sep 25 2026): a
    // host reaches people by audience, and only a guest starts a private
    // line. Message (the community DM rule) is the row's one way to write.
    final t = _t;

    // A row inside its group's card: the card draws the hairlines.
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
      child: Row(
        children: [
          // THE FACE AND THE NAME OPEN THE PERSON. This is the hub's own
          // roster — the surface somebody is looking AT when they wonder who
          // anybody is — and it was the one people list left inert. The
          // sheet's gates are the server's; a row with no key has nothing to
          // open.
          Expanded(
            child: InkWell(
              onTap: memberKey.isEmpty
                  ? null
                  : () => showPersonSheet(
                        context,
                        widget.svc.personCard,
                        memberKey,
                        account: widget.userChannelSvc,
                      ),
              borderRadius: BorderRadius.circular(10),
              child: Row(
                children: [
          _avatar(m, name, scheme),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SignatureText(
                  name: name,
                  font: m['signature_font']?.toString(),
                  style: TextStyle(fontSize: MimiType.section, color: t.text),
                ),
                Text(
                  [
                    if (isMe) 'you',
                    if (isOwnerRow) 'host',
                    if (isCohost) 'co-host',
                    if (m['rsvp'] == 'going' && (m['plus_ones'] is int) && (m['plus_ones'] as int) > 0)
                      '+${m['plus_ones']}',
                    // "came by link" is the host's to see (the server sends
                    // `via` to hosts only): somebody who took part through
                    // the link, not somebody who was invited.
                    if (m['via'] == 'link') 'came by link'
                    else if (byName) 'added manually'
                    else if (m['kind'] == 'participant' && !widget.svc.isHost) 'joined by link',
                    if (byName && m['has_contact'] == false) 'gets nothing from Mimi',
                    // UX-AUDIT-5 M2: the day moved after they answered. Still
                    // counted – labelled, never dropped.
                    if (widget.svc.isHost && widget.svc.beforeMoveKeys.contains(memberKey))
                      m['rsvp'] == 'maybe' ? 'said maybe before the move' : 'said yes before the move',
                  ].join(' · '),
                  style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                ),
                // What they took on and their short answers ("Wed, Oct 7 at
                // 6 PM", "Wave B · M") – the server sends both to hosts only
                // (walk, Journeys 35–36).
                if ('${m['took'] ?? ''}'.isNotEmpty || '${m['answers_line'] ?? ''}'.isNotEmpty)
                  Text(
                    [
                      if ('${m['took'] ?? ''}'.isNotEmpty) '${m['took']}',
                      if ('${m['answers_line'] ?? ''}'.isNotEmpty) '${m['answers_line']}',
                    ].join(' · '),
                    style: TextStyle(fontSize: MimiType.rowLine, color: t.text),
                  ),
                // UX-AUDIT-4 M2: the address this guest gave bounced. The
                // field to fix it is in "Didn't arrive" at the top.
                if (m['email_bounced'] == true)
                  Text(
                    'Email bounced – check the address',
                    style: TextStyle(fontSize: MimiType.rowLine, color: context.house.danger, fontWeight: FontWeight.w600),
                  ),
                // The contact a guest left at RSVP — the server ships it on
                // the row for HOSTS only (list_members), so its presence is
                // the permission.
                if ((m['email'] ?? '').toString().isNotEmpty ||
                    (m['phone'] ?? '').toString().isNotEmpty)
                  SelectableText(
                    [
                      if ((m['email'] ?? '').toString().isNotEmpty) '${m['email']}',
                      if ((m['phone'] ?? '').toString().isNotEmpty) '${m['phone']}',
                    ].join(' · '),
                    style: TextStyle(fontSize: MimiType.rowLine, color: eventPanelInk(t, house: context.house)),
                  ),
              ],
            ),
          ),
                ],
              ),
            ),
          ),
          // UX-AUDIT-3 M7: on an event with a price, a host ticks who has
          // paid. Only for people going – nobody else owes anything – and
          // anyone still waiting (WALK-LOG Journey 32: a guest who paid when
          // the room was full sat here with no trace of the money).
          if (widget.svc.isHost && widget.svc.paidKeys != null && (m['rsvp'] == 'going' || m['rsvp'] == 'pending') && !isOwnerRow)
            _paidChip(memberKey, widget.svc.paidKeys!.contains(memberKey)),
          if (ownLine)
            EventPanelCircleButton(
              key: const ValueKey('roster-own-line'),
              tooltip: ((widget.svc.ownHostLine?['hosts'] as num?)?.toInt() ?? 1) > 1
                  ? 'Your messages with the hosts'
                  : 'Your messages with the host',
              icon: widget.svc.ownHostLine?['host_replied'] == true
                  ? Icons.mark_chat_unread_outlined
                  : Icons.chat_bubble_outline,
              onPressed: () => showHostThread(context, widget.svc),
            )
          else if (canMessage)
            EventPanelCircleButton(
              tooltip: 'Message',
              icon: Icons.chat_bubble_outline,
              onPressed: () => _message(m),
            ),
          // Everything past Message lives in the overflow, so every row reads
          // the same whether or not you can manage this person.
          if (canRemove || canBlock || canSetCohost || canKeep || canAddContact)
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: Icon(Icons.more_vert, size: 18, color: t.textMuted),
              onSelected: (v) {
                switch (v) {
                  case 'contact':
                    _addContact(m);
                    break;
                  case 'keep':
                    _keep(m);
                    break;
                  case 'cohost':
                    _toggleCohost(m);
                    break;
                  case 'remove':
                    _remove(m);
                    break;
                  case 'block':
                    _block(accountId!, name);
                    break;
                }
              },
              itemBuilder: (_) => [
                if (canAddContact)
                  const PopupMenuItem(
                    value: 'contact',
                    child: _MemberMenuRow(
                      icon: Icons.alternate_email,
                      label: 'Add email or number',
                    ),
                  ),
                if (canKeep)
                  const PopupMenuItem(
                    value: 'keep',
                    child: _MemberMenuRow(
                      icon: Icons.how_to_reg_outlined,
                      label: 'Keep them',
                    ),
                  ),
                if (canSetCohost)
                  PopupMenuItem(
                    value: 'cohost',
                    child: _MemberMenuRow(
                      icon: isCohost ? Icons.star : Icons.star_outline,
                      label: isCohost ? 'Remove as co-host' : 'Make co-host',
                    ),
                  ),
                if ((canSetCohost || canKeep || canAddContact) && (canRemove || canBlock))
                  const PopupMenuDivider(),
                if (canRemove)
                  const PopupMenuItem(
                    value: 'remove',
                    child: _MemberMenuRow(
                      icon: Icons.person_remove_outlined,
                      label: 'Remove from event',
                      danger: true,
                    ),
                  ),
                if (canBlock)
                  const PopupMenuItem(
                    value: 'block',
                    child: _MemberMenuRow(
                      icon: Icons.block,
                      label: 'Block',
                      danger: true,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = _t;

    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    bool isHostRow(Map<String, dynamic> m) => m['is_owner'] == true || m['is_cohost'] == true;
    final hosts = _members.where(isHostRow).toList();
    final rest = _members.where((m) => !isHostRow(m)).toList();
    final viewerIsHost = widget.svc.isHost;

    final lockedNote = _rosterLocked
        ? Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 2),
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 14, color: t.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _listRevealAt != null && _listRevealAt!.isAfter(DateTime.now())
                        ? "Who's coming shows ${_listRevealAt!.month}/${_listRevealAt!.day} at ${TimeOfDay.fromDateTime(_listRevealAt!).format(context)}."
                        : "Who else is coming shows once you've RSVPed and the host has you in.",
                    style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                  ),
                ),
              ],
            ),
          )
        : null;

    // GROUPED BY ANSWER — the first thing a host wants from a people list.
    // A page with no RSVP on it has no answers to group by, and calling
    // everyone "No answer" there would be a lie; it keeps the plain list.
    final grouped = _members.any((m) => m['rsvp'] != null) ||
        _pageHasRsvp(widget.svc.ast?['screens']);

    List<Map<String, dynamic>> answered(String? status) =>
        rest.where((m) => m['rsvp'] == status).toList();

    final going = answered('going');
    final extra = going.fold<int>(0, (n, m) => n + ((m['plus_ones'] is int) ? m['plus_ones'] as int : 0));
    // WALKS-37-40-PLAN §3: took something on and never answered – the marshal
    // who isn't running is HELPING, not "No answer", and nobody nudges them.
    // What they took on is on their row for a host (`took`).
    final helping = rest.where((m) => m['rsvp'] == null && m['helping'] == true).toList();
    // In line for a spot (Journey 72): asked to come and was refused a full
    // event – an answer, never "No answer", and nobody nudges them.
    final waiting = rest.where((m) => m['rsvp'] == null && m['helping'] != true && m['waiting'] == true).toList();
    final noAnswer = rest.where((m) => m['rsvp'] == null && m['helping'] != true && m['waiting'] != true).toList();

    final groups = <(String, String, List<Map<String, dynamic>>, Widget?)>[
      if (!grouped)
        ('all', "Who's in", rest, null)
      else ...[
        if (viewerIsHost)
          (
            'pending',
            'Waiting for you',
            answered('pending'),
            TextButton(
              onPressed: () => showApprovalsSheet(context, widget.svc).then((_) => _load()),
              style: eventPanelLinkStyle(t, compact: true, house: context.house),
              child: const Text('Review'),
            ),
          ),
        ('going', extra > 0 ? 'Going · ${going.length} (+$extra)' : 'Going', going, null),
        ('maybe', 'Maybe', answered('maybe'), null),
        ('helping', 'Helping', helping, null),
        ('waiting', 'Waiting for a spot', waiting, null),
        (
          'none',
          'No answer',
          noAnswer,
          viewerIsHost
              ? TextButton(
                  // The one composer, on the people who haven't answered.
                  onPressed: () => showAlertsComposeDialog(
                    context,
                    widget.svc,
                    initialAudience: 'not_responded',
                    title: 'Nudge the ${noAnswer.length}',
                    suggested: true,
                    door: 'people',
                  ),
                  style: eventPanelLinkStyle(t, compact: true, house: context.house),
                  child: const Text('Nudge them'),
                )
              : null,
        ),
        ('no', "Can't make it", answered('no'), null),
      ],
    ];

    // THE GUEST LIST IS ONE CARD (owner, Sep 28 2026: the list is what the
    // half is for). Its groups – who wrote, what didn't arrive, each answer –
    // are named inside it in small caps, the way Coming up names its days,
    // so the hosts, the list and "Not allowed back" stay the only sections.
    final cardRows = <Widget>[
      // Guests waiting on an answer first: what the host has to do.
      ..._linesGroup(scheme),
      ..._bouncedGroup(),
      for (final (key, label, rows, action) in groups)
        if (rows.isNotEmpty)
          ..._group(
            key,
            // "Going · 12 (+3)" already carries its count.
            key == 'going' && extra > 0 ? label : '$label · ${rows.length}',
            [for (final m in rows) _row(m, scheme)],
            action: action,
            preview: key == 'all' ? _kRosterPreview : 6,
          ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // THE HOSTS FIRST – who runs it, and adding a co-host.
        ..._hostsGroup(hosts, scheme),
        _listTitle(t, empty: rest.isEmpty),
        if (cardRows.isNotEmpty)
          EventPanelCard(indent: 0, children: cardRows)
        else if (viewerIsHost)
          _nobodyYet(t, "Nobody yet. Invite people and they'll show up here.")
        else if (!_rosterLocked)
          _nobodyYet(t, 'Nobody else yet.'),
        ?lockedNote,
        // UX-AUDIT-4 M4: a phoned-in or walk-up "yes", onto the list.
        ?_addByNameLink(),
        // UX-AUDIT M6: the list, out – for the caterer, the venue, the door.
        if (viewerIsHost && rest.any((m) => m['rsvp'] != null))
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: _downloading ? null : _downloadList,
                style: eventPanelLinkStyle(t, house: context.house),
                icon: _downloading
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_outlined, size: 16),
                label: const Text('Download the list'),
              ),
            ),
          ),
        ?_bannedSection(),
      ],
    );
  }

  /// THE LIST'S TITLE carries what acts on the list (owner, Sep 28 2026):
  /// Check in, when the event checks people in, and Invite. An empty list
  /// has its own large Invite under the title, so the title leaves it out.
  /// Where the row would crowd – a narrow device, a large text size – the
  /// buttons drop their words and keep their icons.
  Widget _listTitle(DesignTokens t, {required bool empty}) {
    final invite = empty && widget.svc.isHost ? null : widget.onInvite;
    final checkIn = widget.onCheckIn;
    final tight = MediaQuery.sizeOf(context).width < 400 || MediaQuery.textScalerOf(context).scale(1) > 1.3;
    Widget button(Key key, IconData icon, String label, VoidCallback onTap) => tight
        ? EventPanelCircleButton(key: key, tokens: t, tooltip: label, icon: icon, onPressed: onTap)
        : FilledButton.icon(
            key: key,
            onPressed: onTap,
            style: eventPanelPillStyle(t, compact: true, house: context.house),
            icon: Icon(icon, size: 16),
            label: Text(label),
          );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: EventPanelSection(
        'Guest list',
        trailing: (invite == null && checkIn == null)
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (checkIn != null) button(const ValueKey('guest-list-check-in'), Icons.qr_code_scanner, 'Check in', checkIn),
                  if (checkIn != null && invite != null) const SizedBox(width: 8),
                  if (invite != null) button(const ValueKey('guest-list-invite'), Icons.person_add_alt, 'Invite', invite),
                ],
              ),
      ),
    );
  }

  /// A group inside the list's card: its name in small caps (with the
  /// group's own action beside it), the first [preview] rows, and "Show all"
  /// when there are more.
  List<Widget> _group(String key, String label, List<Widget> rows, {Widget? action, int preview = 6}) {
    final open = _openGroups.contains(key);
    return [
      _groupLabel(label, action: action),
      ...(open ? rows : rows.take(preview)),
      if (rows.length > preview)
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: TextButton(
              style: eventPanelLinkStyle(_t, compact: true, house: context.house),
              onPressed: () => setState(() {
                if (!_openGroups.remove(key)) _openGroups.add(key);
              }),
              child: Text(open ? 'Show fewer' : 'Show all ${rows.length}'),
            ),
          ),
        ),
    ];
  }

  /// A group's name inside a card – one of the two places small caps belong
  /// (DESIGN-SYSTEM rule 5).
  Widget _groupLabel(String label, {Widget? action}) => Padding(
        padding: EdgeInsets.fromLTRB(14, action == null ? 12 : 4, action == null ? 14 : 6, action == null ? 6 : 0),
        child: Row(
          children: [
            Expanded(child: RoleLabel(label, tokens: _t)),
            ?action,
          ],
        ),
      );

  /// THE HOSTS' CARD – the team, and "Add a co-host" as its last row, which
  /// opens right under it (DESIGN-SYSTEM pattern 4). First in Guests, above
  /// the list (owner, Sep 28 2026): who runs it is not something to scroll
  /// past a hundred guests to find.
  List<Widget> _hostsGroup(List<Map<String, dynamic>> hosts, ColorScheme scheme) {
    if (hosts.isEmpty && !_canSetCohost) return const [];
    return [
      EventPanelSection('Hosts · ${hosts.length}'),
      EventPanelCard(
        children: [
          for (final m in hosts) _row(m, scheme),
          // HOST-PLAN §2: only the owner names co-hosts.
          if (_canSetCohost && !_adding)
            EventPanelRow.add(
              key: const ValueKey('cohost-add'),
              title: 'Add a co-host',
              subtitle: 'Someone on the event, or an email',
              icon: Icons.person_add_alt,
              onTap: _openAdder,
            ),
        ],
      ),
      if (_adding) _adder(scheme),
    ];
  }

  void _openAdder() {
    FunnelClient.instance.track('cohost_adder_opened', buildId: widget.svc.buildId, props: {
      'door': 'people',
    });
    setState(() => _adding = true);
  }

  void _closeAdder() => setState(() {
        _adding = false;
        _addQ = '';
        _addCtrl.clear();
      });

  /// ADDING A CO-HOST, where the co-hosts are: one field. A name finds the
  /// people on the event with an account (a co-host signs in to run it); an
  /// email invites that address as a co-host, who is one once they sign in.
  Widget _adder(ColorScheme scheme) {
    final t = _t;
    final q = _addQ.trim();
    final lower = q.toLowerCase();
    final email = _InvitePanelState._emailRe.hasMatch(q);
    final me = widget.userChannelSvc.userId;
    final candidates = _members
        .where((m) {
          final id = _accountId(m);
          return id != null && id != me && m['is_owner'] != true && m['is_cohost'] != true;
        })
        .where((m) => lower.isEmpty || '${m['signature_name'] ?? ''}'.toLowerCase().contains(lower))
        .take(8)
        .toList();

    return Column(
      key: const ValueKey('cohost-adder'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('cohost-add-field'),
          controller: _addCtrl,
          autofocus: true,
          onChanged: (v) => setState(() => _addQ = v),
          style: roleStyle(TextRole.body, tokens: t, house: context.house),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'A name, or an email address',
            hintStyle: roleStyle(TextRole.body, tokens: t, color: t.textFaint, house: context.house),
            prefixIcon: Icon(Icons.search, size: 18, color: t.textMuted),
            filled: true,
            fillColor: eventPanelGround(t, house: context.house),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(kMimiFieldRadius),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (candidates.isNotEmpty || email)
          EventPanelCard(
            children: [
              for (final m in candidates) _candidateRow(m, scheme),
              if (email) _emailCohostRow(q),
            ],
          )
        else
          Text(
            lower.isEmpty
                ? 'Co-hosts sign in to run the event, and nobody on it has an account yet. Type an email to invite someone as a co-host.'
                : 'Nobody on the event by that name. Type their email to invite them as a co-host.',
            style: roleStyle(TextRole.caption, tokens: t, color: t.textMuted, house: context.house),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('cohost-add-done'),
            onPressed: _closeAdder,
            style: eventPanelLinkStyle(t, house: context.house),
            child: const Text('Done'),
          ),
        ),
      ],
    );
  }

  static String _answerWord(dynamic rsvp) => switch (rsvp) {
        'going' => 'Going',
        'maybe' => 'Maybe',
        'no' => "Can't make it",
        'pending' => 'Waiting for you',
        _ => 'No answer',
      };

  /// A row with its pill on the right – or, at a large text size, under the
  /// words, where the pill no longer squeezes a name to a letter a line.
  Widget _pillRow({required Key key, required Widget lead, required Widget words, required Widget pill}) {
    final big = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    return Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      child: big
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [lead, Expanded(child: words)]),
                const SizedBox(height: 6),
                pill,
              ],
            )
          : Row(children: [lead, Expanded(child: words), const SizedBox(width: 8), pill]),
    );
  }

  Widget _candidateRow(Map<String, dynamic> m, ColorScheme scheme) {
    final t = _t;
    final name = '${m['signature_name'] ?? 'Member'}';
    final key = '${m['user_id']}';
    final busy = _elevating.contains(key);
    return _pillRow(
      key: ValueKey('cohost-candidate-$key'),
      lead: _avatar(m, name, scheme),
      words: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house)),
          Text(_answerWord(m['rsvp']), style: roleStyle(TextRole.rowLine, tokens: t, house: context.house)),
        ],
      ),
      pill: FilledButton(
        onPressed: busy ? null : () => _makeCohost(m),
        style: eventPanelPillStyle(t, compact: true, house: context.house),
        child: const Text('Make co-host'),
      ),
    );
  }

  Widget _emailCohostRow(String email) {
    final t = _t;
    return _pillRow(
      key: const ValueKey('cohost-invite-email'),
      lead: Padding(padding: const EdgeInsets.only(right: 14), child: eventPanelIconDot(t, Icons.mail_outline, house: context.house)),
      words: Text(
        'Invite $email as a co-host',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house),
      ),
      pill: FilledButton(
        onPressed: _invitingCohost ? null : () => _inviteCohost(email),
        style: eventPanelPillStyle(t, compact: true, house: context.house),
        child: const Text('Invite'),
      ),
    );
  }

  Future<void> _makeCohost(Map<String, dynamic> m) async {
    final key = '${m['user_id']}';
    setState(() => _elevating.add(key));
    await _toggleCohost(m);
    if (!mounted) return;
    setState(() => _elevating.remove(key));
    if (m['is_cohost'] == true) {
      FunnelClient.instance.track('cohost_added', buildId: widget.svc.buildId, props: {
        'via': 'guest',
        'door': 'people',
      });
      _closeAdder();
    }
  }

  Future<void> _inviteCohost(String email) async {
    setState(() => _invitingCohost = true);
    try {
      final pending = await widget.svc.invite(email, cohost: true);
      if (!mounted) return;
      FunnelClient.instance.track('cohost_added', buildId: widget.svc.buildId, props: {
        'via': 'email',
        'door': 'people',
      });
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: Text(pending
              ? "Invite sent to $email – they're a co-host once they sign in with that address."
              : 'Co-host invite sent to $email'),
        ),
      );
      _closeAdder();
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _invitingCohost = false);
    }
  }

  /// Nobody on the list yet: say so – and, for a host, the one next step,
  /// large (the day-one screen: getting people in comes before anything).
  Widget _nobodyYet(DesignTokens t, String words) => Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(words, style: roleStyle(TextRole.body, tokens: t, color: t.textMuted, house: context.house)),
            if (widget.onInvite != null && widget.svc.isHost) ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                key: const ValueKey('roster-invite'),
                onPressed: widget.onInvite,
                style: eventPanelPrimaryStyle(t, house: context.house),
                icon: const Icon(Icons.person_add_alt, size: 18),
                label: const Text('Invite people'),
              ),
            ],
          ],
        ),
      );

  /// "WROTE TO YOU" – for a host: every guest who wrote to the hosts
  /// privately, newest first, a dot on those still waiting for an answer.
  /// The row is the person and their words, and it answers them. (It was
  /// Messages' Guests tab; the conversation belongs with the guest.) The
  /// first group inside the list's card.
  List<Widget> _linesGroup(ColorScheme scheme) {
    if (!_showsLines || _lines.isEmpty) return const [];
    return _group('wrote', 'Wrote to you · ${_lines.length}', [for (final r in _lines) _lineRow(r, scheme)], preview: 4);
  }

  Widget _lineRow(Map<String, dynamic> r, ColorScheme scheme) {
    final t = _t;
    final key = '${r['member_key']}';
    final m = _members.firstWhere((x) => '${x['user_id']}' == key, orElse: () => const <String, dynamic>{});
    final name = '${r['name'] ?? m['signature_name'] ?? 'A guest'}';
    final waiting = r['waiting'] == true;
    final at = DateTime.tryParse('${r['at'] ?? ''}')?.toLocal();
    final last = '${r['last'] ?? ''}';
    return InkWell(
      key: ValueKey('guest-line:$key'),
      onTap: () => _openLine(r, name),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _avatar(m.isEmpty ? const {'kind': 'participant'} : m, name, scheme),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house).copyWith(
                            fontWeight: waiting ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                      if (at != null) Text(messagesAgo(at), style: roleStyle(TextRole.caption, tokens: t, color: t.textFaint, house: context.house)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    r['from'] == 'host' ? 'You: $last' : last,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: roleStyle(TextRole.rowLine, tokens: t, house: context.house),
                  ),
                ],
              ),
            ),
            if (waiting)
              Container(
                width: 9,
                height: 9,
                margin: const EdgeInsets.only(left: 8, top: 6),
                decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openLine(Map<String, dynamic> r, String name) async {
    FunnelClient.instance.track('guest_line_opened', buildId: widget.svc.buildId, props: {
      'waiting': r['waiting'] == true,
      'door': 'guest_list',
    });
    await showHostThread(context, widget.svc, memberKey: '${r['member_key']}', name: name, entry: 'guest_list');
    if (mounted) _loadLines();
  }

  bool _downloading = false;

  /// UX-AUDIT M6: the guest list as a spreadsheet — names, answers, party
  /// size, needs, rides and the event's own questions — built by the server
  /// from its own records. A browser downloads it; a device hands it to the
  /// share sheet.
  Future<void> _downloadList() async {
    setState(() => _downloading = true);
    final r = await widget.svc.exportGuestList();
    if (!mounted) return;
    setState(() => _downloading = false);
    if (r == null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(widget.svc.lastGuestListError ?? "Couldn't get the list – try again.")),
      );
      return;
    }
    downloadTextFile(
      r['filename']?.toString() ?? 'guest-list.csv',
      r['mime']?.toString() ?? 'text/csv',
      r['content']?.toString() ?? '',
    );
  }
}

class _MemberMenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool danger;

  const _MemberMenuRow({
    required this.icon,
    required this.label,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = danger ? Theme.of(context).colorScheme.error : null;
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}

class _InvitePanel extends StatefulWidget {
  final BuildChannelService svc;
  final UserChannelService userChannelSvc;
  /// Picks a CSV/TSV and returns its uploaded URL. Null hides the import row,
  /// so a caller with no picker simply does not offer it.
  final Future<String?> Function()? onPickList;
  /// Copies the event's link (the screen's own `_copyEventLink`). The empty
  /// community's one real next step – most guests arrive by the link in a
  /// group chat. Null leaves the button out.
  final VoidCallback? onCopyLink;
  final VoidCallback? onOpenShareables;

  /// A line over the lookup ("Everyone adds the photos they took." on a past
  /// event).
  final String? lead;
  const _InvitePanel({required this.svc, required this.userChannelSvc, this.onPickList, this.onCopyLink, this.onOpenShareables, this.lead});

  @override
  State<_InvitePanel> createState() => _InvitePanelState();
}

class _InvitePanelState extends State<_InvitePanel> {
  final Set<int> _sending = {};
  final Set<String> _resendingEmails = {};
  // HOST-PLAN §2: the owner can invite an email AS a co-host (elevated when
  // they accept). Server ignores the flag from anyone else.
  bool _asCohost = false;

  // ONE LOOKUP for both paths. It filters your community as you type, and
  // when what you typed is an email address it offers to invite that address
  // directly — which is the only way to reach someone who isn't in your
  // community, because `invite_friend` verifies friendship server-side to
  // block account enumeration.
  final _filterCtrl = TextEditingController();
  String _q = '';
  bool _sendingEmail = false;

  /// THE DOOR THAT CAN'T EMAIL SAYS SO WHERE IT IS (owner, Oct 2 2026; walk
  /// Journey 15). An address Mimi may not email (EmailConsent) was refused by
  /// the server in a snackbar the panel hid: no row, the address still in
  /// the field, twice. The refusal now stands under the address with the
  /// host's own mailbox one tap away.
  String? _handoff;
  String? _handoffWhy;
  // INVITE-IMPORT §3: a guest list imported from a file.
  bool _importing = false;

  static final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void initState() {
    super.initState();
    // Fresh invite statuses (accepted / pending / declined) for this build —
    // the action chip per friend is derived from them.
    widget.svc.listInvites().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  /// Every invitation that went out from here, and whose hands it left –
  /// a host's, or a guest's (owner, Sep 28 2026: guests invite too, unless
  /// the host keeps it to the hosts).
  void _trackSent(String how, {Object? count}) => FunnelClient.instance.track(
        'people_invite_sent',
        buildId: widget.svc.buildId,
        props: {
          'how': how,
          'who': widget.svc.isHost ? 'host' : 'guest',
          'count': ?count,
        },
      );

  Future<void> _inviteFriend(Friend friend) async {
    setState(() => _sending.add(friend.userId));

    try {
      await widget.svc.inviteFriend(friend.userId);
      _trackSent('friend');
      // Refresh so the row flips to its real server-side state.
      await widget.svc.listInvites();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _sending.remove(friend.userId));
    }
  }

  Future<void> _sendEmailInvite(String email) async {
    setState(() => _sendingEmail = true);
    try {
      final cohostPending = await widget.svc.invite(email, cohost: _asCohost);
      _trackSent(_asCohost ? 'email_cohost' : 'email');
      await widget.svc.listInvites();
      if (!mounted) return;
      _filterCtrl.clear();
      setState(() => _q = '');
      // UX-AUDIT-3 M3: somebody without an account becomes a co-host when
      // they sign in with that address – never before, so never say so.
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: Text(cohostPending
              ? "Invite sent to $email – they're a co-host once they sign in with that address."
              : _asCohost
                  ? 'Co-host invite sent to $email'
                  : 'Invite sent to $email'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final why = e.toString().replaceAll('Exception: ', '');
      if (why.startsWith('Mimi only emails')) {
        setState(() {
          _handoff = email;
          _handoffWhy = why;
        });
        FunnelClient.instance.track('invite_refused_shown', buildId: widget.svc.buildId, props: {'door': 'invite'});
      } else {
        ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(why)));
      }
    } finally {
      if (mounted) setState(() => _sendingEmail = false);
    }
  }

  /// The invitation, from the host's own email: the server makes them a
  /// guest with their own link (`invite_by_mail`), and the mail app opens.
  Future<void> _mailItYourself(String email) async {
    final mails = await widget.svc.inviteByMail([
      {'email': email},
    ]);
    if (!mounted) return;
    FunnelClient.instance.track('invite_handoff_opened', buildId: widget.svc.buildId, props: {'count': mails.length});
    if (mails.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBarCapped(const SnackBar(content: Text("Couldn't make the invitation – try again.")));
      return;
    }
    setState(() {
      _handoff = null;
      _filterCtrl.clear();
      _q = '';
    });
    await showMailInvites(context, mails);
    await widget.svc.listInvites();
  }

  // INVITE-IMPORT §3. The server does the reading: it finds the address
  // column (or no column at all — a bare list of addresses is the common
  // shape), invites up to its own cap and hands back a tally. Everything
  // shown here is that tally, because a client that counted for itself would
  // eventually disagree with what actually went out.
  Future<void> _importList() async {
    final pick = widget.onPickList;
    if (pick == null || _importing) return;
    setState(() => _importing = true);
    try {
      final url = await pick();
      if (url == null || url.isEmpty) return;
      final r = await widget.svc.inviteCsv(url);
      _trackSent('list', count: r['sent']);
      await widget.svc.listInvites();
      if (!mounted) return;
      setState(() {});
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Invitations on their way'),
          content: Text(_importSummary(r)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// THE SAME IMPORT, FROM THE DEVICE'S OWN CONTACTS.
  ///
  /// Everything shown afterwards is the SERVER's tally, exactly as the file
  /// import's is: a client that counted for itself would eventually disagree
  /// with what actually went out.
  Future<void> _importContacts() async {
    if (_importing) return;

    final picked = await pickContactsToInvite(context, cap: kInviteImportCap);
    // Backing out of a picker is not a failure and gets no snackbar — the
    // same rule the cover upload's three outcomes are built on.
    if (picked == null || picked.isEmpty || !mounted) return;

    // SEND-PLAN §1: THE HOST PICKS THE DESTINATION, and the platform picks the
    // transport underneath it. This used to be decided here, silently – an
    // address meant email, a bare number meant a text, and a contact with both
    // could never be texted however much the host wanted it.
    final rows = [
      for (final c in picked)
        {
          'name': c.name,
          if (c.email != null) 'email': c.email,
          if (c.phone != null) 'phone': c.phone,
        }
    ];

    final current = await widget.svc.sendChannels();
    if (!mounted) return;

    final choice = await pickSendChannels(
      context,
      contacts: rows,
      initial: (current['invite'] as List?)?.map((e) => '$e').toList() ?? const ['email', 'phone'],
    );
    // Backing out of the channel sheet is backing out of the send, and gets no
    // snackbar – the same rule the contacts picker above is built on.
    if (choice == null || !mounted) return;

    setState(() => _importing = true);
    try {
      final err = await widget.svc.setSendChannels(choice.channels, remember: choice.remember);
      if (!mounted) return;
      if (err != null) {
        ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err)));
        return;
      }

      // LINK ONLY is an answer: the host said don't send anything, so nothing
      // is sent and nothing is reported as if it had been.
      if (choice.channels.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          const SnackBar(content: Text('Nothing sent – share the link however you like.')),
        );
        return;
      }

      final r = await widget.svc.inviteSend(rows);
      _trackSent('contacts', count: r['sent']);
      await widget.svc.listInvites();
      if (!mounted) return;
      setState(() {});

      // Whoever the host is sending themselves comes first: it is the half
      // that needs them to do something, and it is waiting on them.
      final texts = (r['texts'] as List?)?.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() ?? const [];
      if (texts.isNotEmpty) {
        await showTextInvites(context, texts);
        if (!mounted) return;
      }

      if ((r['sent'] as num?) == null && texts.isNotEmpty) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Invitations on their way'),
          content: Text(_importSummary(r)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// UX-AUDIT-6 H1: pick from the owner's other events (and their
  /// followers); the tally is the server's, shown like a file import's.
  Future<void> _invitePastGuests() async {
    final r = await showPastGuestsSheet(context, widget.svc);
    if (r == null || !mounted) return;
    _trackSent('past_guests', count: r['sent']);
    await widget.svc.listInvites();
    if (!mounted) return;
    setState(() {});
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Invitations on their way'),
        content: Text(_importSummary(r)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
        ],
      ),
    );
  }

  String _importSummary(Map<String, dynamic> r) {
    int n(String k) => r[k] is int ? r[k] as int : int.tryParse('${r[k]}') ?? 0;
    final lines = <String>[
      '${n('sent')} ${n('sent') == 1 ? 'invitation' : 'invitations'} went out.',
    ];
    // UX-AUDIT M7: the rest of a long list goes out in the background, at a
    // steady rate that keeps invitations out of spam folders – and the host
    // watches it go on this list rather than uploading the file again.
    if (n('queued') > 0) {
      lines.add(
        'The other ${n('queued')} are on their way, ${n('rate')} a minute – '
        'you can close this and watch them go out here.',
      );
    }
    final already = n('already') + n('skipped');
    if (already > 0) {
      lines.add('$already ${already == 1 ? 'was' : 'were'} already invited or already in.');
    }
    if (n('invalid') > 0) {
      lines.add("${n('invalid')} ${n('invalid') == 1 ? 'row had' : 'rows had'} no email address.");
    }
    // EmailConsent (owner, Sep 29 2026): Mimi emails an invitation only to
    // somebody already on Mimi, a past guest who gave you their address, or an
    // address at your school or work.
    if (n('not_ours') > 0) {
      lines.add(
        "${n('not_ours')} weren't sent – Mimi only emails invitations to people already on Mimi, "
        "or at your school or work. Share the event's link with them, or send it from your own email.",
      );
    }
    if (r['daily_limit'] == true) {
      lines.add("That's as many invitations as one account can send in a day – the rest can go tomorrow.");
    }
    if (n('over_cap') > 0) {
      lines.add(
        "Your file had ${n('found')}. One file carries up to ${n('cap')} – "
        'send the rest as a second file.',
      );
    }
    return lines.join('\n\n');
  }

  /// UX-AUDIT M7: a long list going out, as the server reports it.
  Widget _importProgress() {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final p = widget.svc.inviteImport;
        if (p == null) return const SizedBox.shrink();
        int n(String k) => p[k] is int ? p[k] as int : int.tryParse('${p[k]}') ?? 0;
        final left = n('left');
        if (left <= 0 && p['daily_limit'] != true) return const SizedBox.shrink();
        final total = n('total');
        final done = n('sent') + n('skipped');
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p['daily_limit'] == true
                    ? '$done of $total sent – the rest can go tomorrow.'
                    : '$done of $total sent…',
                style: const TextStyle(fontSize: MimiType.rowLine),
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: total > 0 ? done / total : null, minHeight: 3),
            ],
          ),
        );
      },
    );
  }

  Future<void> _reinviteEmail(String email) async {
    setState(() => _resendingEmails.add(email));
    try {
      await widget.svc.invite(email);
      await widget.svc.listInvites();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBarCapped(SnackBar(content: Text('Invite re-sent to $email')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _resendingEmails.remove(email));
    }
  }

  bool _invitingAll = false;

  /// OCCASION-PLAN §3's quick-add: everyone in the community at once.
  /// Harmless twice – the server skips anyone already invited or already in.
  Future<void> _inviteAll() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _invitingAll = true);
    final res = await widget.svc.inviteFriends();
    if (res != null) _trackSent('all_friends', count: res['sent']);
    if (mounted) setState(() => _invitingAll = false);
    await widget.svc.listInvites();
    if (mounted) setState(() {});
    final sent = res?['sent'];
    final skipped = res?['skipped'];
    final extra = (skipped is int && skipped > 0) ? ' $skipped were already in.' : '';
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text(
          res == null
              ? "Couldn't send those invites."
              : (sent == 0 && (skipped is! int || skipped == 0))
                  ? 'No friends to invite yet.'
                  : sent == 1
                      ? '1 invite sent.$extra'
                      : '$sent invites sent.$extra',
        ),
      ),
    );
  }

  /// UX-AUDIT-4 M4: "Add someone by name", from the lookup – with what was
  /// typed when it matched nobody.
  Future<void> _addByName(String typed) async {
    final added = await showAddByName(context, widget.svc, initialName: typed);
    if (!added || !mounted) return;
    _filterCtrl.clear();
    setState(() => _q = '');
  }

  /// UX-AUDIT-4 M2: an invitation that bounced, fixed where it is listed.
  Widget _bouncedInvite(Map<String, dynamic> inv) {
    final id = inv['participant_id'] is int ? inv['participant_id'] as int : int.tryParse('${inv['participant_id']}');
    return BouncedAddressRow(
      key: ValueKey('invite-bounced-${inv['participant_id']}'),
      email: inv['receiver_email']?.toString() ?? '',
      onResend: (email) async {
        if (id == null) return "Couldn't do that – try again.";
        final r = await widget.svc.fixGuestEmail(id, email);
        if (r.error == null) {
          await widget.svc.listInvites();
          if (!mounted) return null;
          ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(fixedLine(email, r.sent))));
          setState(() {});
        }
        return r.error;
      },
    );
  }

  // A small status chip. Declined isn't shown as a chip — it renders as a
  // fresh Invite/Re-invite button instead (a declined invite is re-sendable).
  Widget _statusChip(String status) {
    final label = status == 'accepted' ? 'Member' : 'Invited';
    return Chip(
      label: Text(label, style: const TextStyle(fontSize: MimiType.micro)),
      visualDensity: VisualDensity.compact,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final all = widget.userChannelSvc.friends;
        final q = _q.trim().toLowerCase().replaceFirst('@', '');
        final friends = q.isEmpty
            ? all
            : all.where((f) {
                final hay = [
                  f.displayHandle,
                  f.username ?? '',
                  f.signatureName ?? '',
                ].join(' ').toLowerCase();
                return hay.contains(q);
              }).toList();
        final invites = widget.svc.invites;

        // Match invites to friends by ACCOUNT ID (the receiver public-user
        // payload), not email — friends can hide their email, which used to
        // leave already-invited people showing a dead Invite button.
        final statusByUserId = <int, String>{};
        // The WHOLE community, not the filtered view: `otherInvites` below is
        // "invites to people who aren't in your community", and deriving it
        // from the search results made a friend's pending invite reappear as a
        // blank email row the moment you typed anything.
        final friendIds = all.map((f) => f.userId).toSet();
        for (final inv in invites) {
          final rid = (inv['receiver'] is Map)
              ? (inv['receiver']['id'] as num?)?.toInt()
              : null;
          final status = inv['status']?.toString() ?? 'pending';
          if (rid != null) statusByUserId[rid] = status;
        }

        // Invites to people OUTSIDE the friends list (email invites) — shown
        // in their own section below, with declined ones re-sendable.
        final otherInvites = invites.where((inv) {
          final rid = (inv['receiver'] is Map)
              ? (inv['receiver']['id'] as num?)?.toInt()
              : null;
          return rid == null || !friendIds.contains(rid);
        }).toList();

        final raw = _filterCtrl.text.trim();
        final isEmail = _emailRe.hasMatch(raw);
        final alreadyInvited = otherInvites.any(
          (inv) =>
              (inv['receiver_email']?.toString().toLowerCase() ?? '') ==
              raw.toLowerCase(),
        );

        // ONE HOME: the event panel (People → Invite, and the invite after the
        // first Save), in the event's colours and the house shapes. A null
        // palette draws the house colours.
        final t = EventPanelScope.maybeOf(context)?.tokens;
        final muted = t?.textMuted ?? context.house.muted;
        Widget group(List<Widget> rows) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: EventPanelCard(tokens: t, platform: t == null, children: rows),
            );
        Widget label(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: EventPanelSection(title),
            );
        Widget busyDot() => const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2));

        // THE OTHER WAYS IN (pattern 6, UX-AUDIT-13 X6): rows in one card,
        // each answering a bigger number of people than the one above – they
        // were five full-width buttons stacked under the lookup.
        // A GUEST'S INVITE IS THE SMALLER ONE (owner, Sep 28 2026): the
        // lookup – their own community, or an address – and nothing that
        // sends to a crowd. The server answers the crowd doors for hosts
        // only anyway.
        final host = widget.svc.isHost;
        final ways = <Widget>[
          if (host)
          EventPanelRow(
            key: const ValueKey('invite-all-friends'),
            tokens: t,
            platform: t == null,
            icon: Icons.group_add_outlined,
            title: 'Invite all my friends',
            subtitle: 'Everyone in your community who isn’t in yet',
            onTap: _invitingAll ? null : _inviteAll,
            trailing: _invitingAll ? busyDot() : null,
          ),
          // UX-AUDIT-4 M4: the yes that came by phone or in person – no
          // address needed. Hosts only (the server holds the same rule).
          if (widget.svc.isHost)
            EventPanelRow(
              key: const ValueKey('invite-add-by-name'),
              tokens: t,
              platform: t == null,
              icon: Icons.person_add_alt_1_outlined,
              title: 'Add someone manually',
              subtitle: 'A yes by phone or at the door – no email needed',
              onTap: () => _addByName(''),
            ),
          // UX-AUDIT-6 H1: the people from the owner's OTHER events, and the
          // people who follow them – the next event's crowd is usually the
          // last one's. The owner's alone (the server holds the rule).
          if (widget.svc.isOwner)
            EventPanelRow(
              key: const ValueKey('invite-past-guests'),
              tokens: t,
              platform: t == null,
              icon: Icons.history,
              title: 'People from your events',
              subtitle: 'Who came before, and who follows you',
              onTap: _importing ? null : _invitePastGuests,
            ),
          // AND THE LIST EVERYBODY ELSE HAS. Android and iOS only – the web
          // and desktop have no address book to ask for, so the row is simply
          // not there rather than being a door that cannot answer.
          if (host && contactsAvailable)
            EventPanelRow(
              key: const ValueKey('invite-contacts'),
              tokens: t,
              platform: t == null,
              icon: Icons.contacts_outlined,
              title: 'Invite from contacts',
              subtitle: 'Pick people from your device',
              onTap: _importing ? null : _importContacts,
            ),
          // INVITE-IMPORT §3: the list a real planner already has – the answer
          // to forty.
          if (host && widget.onPickList != null)
            EventPanelRow(
              key: const ValueKey('invite-import'),
              tokens: t,
              platform: t == null,
              icon: Icons.upload_file,
              title: _importing ? 'Sending…' : 'Import a guest list',
              subtitle: 'A spreadsheet of names and emails',
              onTap: _importing ? null : _importList,
              trailing: _importing ? busyDot() : null,
            ),
        ];

        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            if (widget.lead != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(widget.lead!, style: roleStyle(TextRole.body, tokens: t, color: muted, house: context.house)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _filterCtrl,
                autofocus: true,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: 'Name, @username or email',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => setState(() => _q = v),
                onSubmitted: (v) {
                  if (_emailRe.hasMatch(v.trim()) && !_sendingEmail) {
                    _sendEmailInvite(v.trim());
                  }
                },
              ),
            ),

            // QUICK ADD – the lookup recognised an address, so the person you
            // want isn't in your community. Same field, no mode switch. The
            // co-host question sits right under the address it is about
            // (pattern 5), as a switch on its row (pattern 3) – it was a
            // leading checkbox above it.
            if (_handoff != null && _handoff == raw)
              group([
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _handoffWhy ?? '',
                        key: const ValueKey('invite-refused-line'),
                        style: roleStyle(TextRole.body, tokens: t, color: muted, house: context.house),
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        key: const ValueKey('invite-send-yourself'),
                        onPressed: () => _mailItYourself(raw),
                        style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
                        icon: const Icon(Icons.mail_outline, size: 18),
                        label: const Text('Send it from my email'),
                      ),
                    ],
                  ),
                ),
              ])
            else if (isEmail && !alreadyInvited) ...[
              group([
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                  child: Row(
                    children: [
                      eventPanelIconDot(t, Icons.mail_outline, house: context.house),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          raw,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // The page's one main action once an address is typed.
                      FilledButton(
                        onPressed: _sendingEmail ? null : () => _sendEmailInvite(raw),
                        style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
                        child: _sendingEmail
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2, color: t?.onAccent ?? kMimiOnSky),
                              )
                            : const Text('Invite'),
                      ),
                    ],
                  ),
                ),
                // HOST-PLAN §2: co-host elevation on an email invite (owner
                // only). UX-AUDIT-3 M3: what co-hosts can do since Sep 16 2026.
                if (widget.svc.isOwner)
                  EventPanelSwitchRow(
                    key: const ValueKey('invite-as-cohost'),
                    tokens: t,
                    platform: t == null,
                    title: 'Invite as co-host',
                    subtitle:
                        'They run it with you – blasts, the guest list, the event itself, calling it off. Only you choose co-hosts, run it again or delete it.',
                    value: _asCohost,
                    onChanged: (v) => setState(() => _asCohost = v),
                  ),
              ]),
              // SAID BEFORE THE TAP (WALK-LOG Journey 39, Found broken 11): the
              // button said Send, and only afterwards did the sheet explain that
              // a typed Gmail gets nothing from Mimi. The rule in one line, while
              // there is still a choice to make (EmailConsent).
              if (!_asCohost)
                Padding(
                  key: const ValueKey('invite-email-rule'),
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: Text(
                    "Mimi emails an address only when it's at your school or workplace – for anyone else you'll get the invitation to send from your own email.",
                    style: roleStyle(TextRole.caption, tokens: t, color: muted, house: context.house),
                  ),
                ),
              const SizedBox(height: 8),
            ],
            if (isEmail && alreadyInvited)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Already invited – see below.',
                  style: TextStyle(color: muted, fontSize: MimiType.caption),
                ),
              ),

            if (widget.onOpenShareables != null) ...[
              group([
                EventPanelRow(
                  key: const ValueKey('invite-posters-flyers'),
                  tokens: t,
                  platform: t == null,
                  icon: Icons.photo_library_outlined,
                  title: 'Posters & flyers',
                  subtitle: 'Share the event poster or print a flyer with a QR code',
                  onTap: widget.onOpenShareables,
                ),
              ]),
              const SizedBox(height: 8),
            ],
            if (ways.isNotEmpty) ...[
              label('More ways to invite'),
              group(ways),
              const SizedBox(height: 8),
            ],
            _importProgress(),

            // One level, one style (pattern 1): "YOUR COMMUNITY" was small
            // caps and "Invited by email" grey sentence case, side by side.
            if (friends.isNotEmpty || all.isEmpty) label('Your community'),
            // NOBODY YET (the walk, Sep 23 2026): this used to point at "the
            // Community screen", which is no door anyone can see from here.
            // A first event's guests come by the link in the group chat, so
            // the link is the step – and an email above still works.
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nobody in your community yet. Copy the link for the group '
                      'chat, or type an email above.',
                      style: TextStyle(color: muted, fontSize: MimiType.caption),
                    ),
                    if (widget.onCopyLink != null) ...[
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        style: eventPanelPillStyle(t, house: context.house),
                        onPressed: widget.onCopyLink,

                        icon: const Icon(Icons.link, size: 18),
                        label: const Text('Copy the event link'),
                      ),
                    ],
                  ],
                ),
              )
            else if (q.isNotEmpty && friends.isEmpty && !isEmail)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  "Nobody in your community matches that. Type their email "
                  'address to invite someone new.',
                  style: TextStyle(color: muted, fontSize: MimiType.caption),
                ),
              ),
            // UX-AUDIT-4 M4: a name that matches nobody is often a booking –
            // put it on the list as it is, no address needed.
            if (widget.svc.isHost && raw.isNotEmpty && friends.isEmpty && !isEmail)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('invite-add-typed-name'),
                    onPressed: () => _addByName(raw),
                    style: t == null ? null : eventPanelLinkStyle(t, house: context.house),
                    icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
                    label: Text('Add “$raw” manually'),
                  ),
                ),
              ),
            if (friends.isNotEmpty)
            group([
            for (final friend in friends)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: t == null ? 16 : 14,
                  vertical: t == null ? 4 : 8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SignatureText(
                        name: identityName(
                          signatureName: friend.signatureName,
                          username: friend.username,
                          fallback: friend.displayHandle,
                        ),
                        font: friend.signatureFont,
                        style: TextStyle(fontSize: MimiType.heading, color: t?.text),
                      ),
                    ),
                    if (_sending.contains(friend.userId))
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else if (statusByUserId[friend.userId] == 'accepted' ||
                        statusByUserId[friend.userId] == 'pending')
                      _statusChip(statusByUserId[friend.userId]!)
                    else
                      FilledButton.tonal(
                        onPressed: () => _inviteFriend(friend),
                        style: t == null
                            ? FilledButton.styleFrom(
                                minimumSize: const Size(0, 32),
                              )
                            : eventPanelPillStyle(t, house: context.house).copyWith(
                                minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
                              ),
                        child: Text(
                          statusByUserId[friend.userId] == 'declined'
                              ? 'Re-invite'
                              : 'Invite',
                          style: const TextStyle(fontSize: MimiType.caption),
                        ),
                      ),
                  ],
                ),
              ),
            ]),
            if (otherInvites.isNotEmpty) ...[
              label('Invited by email'),

              group([
              for (final inv in otherInvites)
                if (inv['bounced'] == true && inv['participant_id'] != null)
                  _bouncedInvite(inv)
                else
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: t == null ? 16 : 14,
                    vertical: t == null ? 4 : 8,
                  ),
                  child: Row(
                    children: [
                      t == null
                          ? const Icon(
                              Icons.mail_outline,
                              size: 15,
                              color: Colors.grey,
                            )
                          : eventPanelIconDot(t, Icons.mail_outline, house: context.house),
                      SizedBox(width: t == null ? 6 : 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              inv['receiver_email']?.toString() ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: MimiType.body, color: t?.text),
                            ),
                            // UX-AUDIT-3 M3: asked to co-host, no account yet.
                            if (inv['cohost_pending'] == true)
                              Text(
                                'Co-host once they sign in',
                                style: TextStyle(fontSize: MimiType.caption, color: t?.textMuted ?? Colors.grey),
                              ),
                          ],
                        ),
                      ),
                      if (inv['status'] == 'declined')
                        _resendingEmails.contains(
                          inv['receiver_email']?.toString() ?? '',
                        )
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : TextButton(
                                onPressed: () => _reinviteEmail(
                                  inv['receiver_email']?.toString() ?? '',
                                ),
                                style: t == null ? null : eventPanelLinkStyle(t, house: context.house),
                                child: const Text(
                                  'Re-invite',
                                  style: TextStyle(fontSize: MimiType.caption),
                                ),
                              )
                      else
                        _statusChip(inv['status']?.toString() ?? 'pending'),
                    ],
                  ),
                ),
              ]),
            ],
          ],
        );
      },
    );
  }
}
