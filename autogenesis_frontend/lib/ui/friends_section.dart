// lib/ui/friends_section.dart
//
// THE MANAGEMENT SURFACE — everything about the people in your community.
// Pending requests, the roster, search, per-person apps/invites/activity,
// remove and block. Hosted by FriendsScreen.

import 'dart:async';
import 'package:flutter/material.dart';

import '../models/friend.dart';
import '../services/user_channel_service.dart';
import '../widgets/person_sheet.dart';
import '../snackbar_ext.dart';
import '../widgets/centered_content.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/signature_text.dart';
import '../widgets/word_fit.dart';
import 'dm_thread_screen.dart';
import 'miniapp_screen.dart';
import 'require_username_dialog.dart';
import '../widgets/house_palette.dart';

/// Open the find-people search popup.
Future<void> showFindPeopleDialog({
  required BuildContext context,
  required UserChannelService userChannelSvc,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _FindPeopleDialog(svc: userChannelSvc),
  );
}

/// Send a community request by handle, with the full username-required
/// recovery flow and user-visible result. Returns true if a request went out.
///
/// SHARED because there are two entry points — the Find people dialog and the
/// "People you've met" row's inline Add button — and the recovery path (a user
/// with no username set can't send requests, and must be walked through
/// setting one) is far too easy to forget on the second one. One
/// implementation means the inline button can never be the shallower of the
/// two.
Future<bool> sendCommunityRequest({
  required BuildContext context,
  required UserChannelService userChannelSvc,
  String? identifier,
  // The co-attendance suggestions carry an account id, not a handle.
  int? userId,
}) async {
  assert(identifier != null || userId != null);
  final messenger = ScaffoldMessenger.of(context);
  Future<void> send() => userId != null
      ? userChannelSvc.sendFriendRequestToUser(userId)
      : userChannelSvc.sendFriendRequest(identifier!);
  try {
    await send();
    messenger.showSnackBarCapped(
      const SnackBar(content: Text('Community request sent')),
    );
    return true;
  } on NeedsUsernameException catch (_) {
    if (!context.mounted) return false;
    final ok = await showRequireUsernameDialog(
      context: context,
      userChannelSvc: userChannelSvc,
      purpose: 'send community requests',
      onUsernameSet: send,
    );
    if (ok) {
      messenger.showSnackBarCapped(
        const SnackBar(content: Text('Community request sent')),
      );
    }
    return ok;
  } catch (e) {
    messenger.showSnackBarCapped(
      SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
    );
    return false;
  }
}

class FriendsSection extends StatefulWidget {
  final UserChannelService userChannelSvc;

  /// Scroll-padding overrides for hosts whose chrome floats over the content.
  /// Null = the section's default 16.
  final double? topPadding;
  final double? bottomPadding;

  /// Standing as a COLUMN (You, wide – owner, Sep 27 2026): the house column
  /// title, with Find people on its line, and the list on the column's own
  /// edges. Null = no title (the device's full screen names it on top).
  final String? title;

  /// Draw Find people at all. False where the screen's top row carries it
  /// (You on a device, walk Sep 28 2026 – it stood alone on a row of its own).
  final bool findPeople;

  const FriendsSection({
    super.key,
    required this.userChannelSvc,
    this.topPadding,
    this.bottomPadding,
    this.title,
    this.findPeople = true,
  });

  @override
  State<FriendsSection> createState() => _FriendsSectionState();
}

class _FriendsSectionState extends State<FriendsSection> {
  // Search filters the community list; shown only once the list is long enough
  // to warrant it (see build).
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.userChannelSvc.markFriendRequestsSeen();
    widget.userChannelSvc.listInvites();
    widget.userChannelSvc.listActivityFeed();
    // Friends' public apps power the per-person apps dropdown.
    widget.userChannelSvc.listFriendsApps();
    // People you've met at events (co-attendance suggestions).
    widget.userChannelSvc.listSuggestedPeople();
  }

  void _openFindPeople(UserChannelService svc) {
    showFindPeopleDialog(context: context, userChannelSvc: svc);
  }

  void _openActivityApp(Map<String, dynamic> item) {
    final svc = widget.userChannelSvc;
    // build_id can arrive as int or string; coerce before matching.
    final raw = item['build_id'];
    final bid = raw is int ? raw : int.tryParse('${raw ?? ''}');

    final matches = bid == null
        ? <dynamic>[]
        : svc.builds.where((b) => b.id == bid).toList();
    if (matches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("That event isn't available to you.")),
      );
      return;
    }
    final build = matches.first;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MiniappScreen(
          socketClient: svc.socketClient,
          userChannelSvc: svc,
          buildId: build.id,
          titleHint: build.title,
          isOwner: build.role != 'collaborator',
          appIcon: build.icon,
          eventCard: build,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final svc = widget.userChannelSvc;
        final people = _communityPeople(svc);
        final hasRequests =
            svc.incomingRequests.isNotEmpty || svc.outgoingRequests.isNotEmpty;

        final incoming = svc.incomingRequests;
        final outgoing = svc.outgoingRequests;
        final q = _query.trim().toLowerCase();
        final shown = q.isEmpty
            ? people
            : people
                  .where(
                    (p) =>
                        p.label.toLowerCase().contains(q) ||
                        (p.username ?? '').toLowerCase().contains(q) ||
                        p.displayHandle.toLowerCase().contains(q),
                  )
                  .toList();
        final showSearch = people.length > 6;
        final findPeople = MimiPill(
          onPressed: () => _openFindPeople(svc),
          icon: Icons.person_add_alt_1,
          label: 'Find people',
        );

        return CenteredContent(
          maxWidth: 680,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              widget.title != null ? 0 : 16,
              widget.topPadding ?? 16,
              widget.title != null ? 0 : 16,
              widget.bottomPadding ?? 16,
            ),
            // AlwaysScrollable so a host's RefreshIndicator works even when
            // the list is shorter than the viewport.
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              if (widget.title != null) ...[
                MimiColumnTitle(widget.title!, actions: [if (widget.findPeople) findPeople]),
                const SizedBox(height: 6),
              ],
              // ORDER: requests first — they're the only thing in here that
              // expects an answer, and they're what the badge on the "Your
              // people" button was pointing at. Then management (search +
              // roster).
              //
              // ONE CARD PER GROUP (DESIGN-SYSTEM.md): the requests, the
              // people you've met and your community are each one white card
              // with hairline-split rows. Every row used to be its own
              // Material card, which is the stack-of-boxes look the house
              // replaced.
              if (hasRequests) ...[
                _SectionLabel('Requests · ${incoming.length + outgoing.length}'),
                MimiCard.rows(
                  rows: [
                    ...incoming.map(
                      (r) => _IncomingRequestRow(
                        request: r,
                        onAccept: () =>
                            svc.respondToFriendRequest(r.friendId, 'accept'),
                        onDecline: () =>
                            svc.respondToFriendRequest(r.friendId, 'decline'),
                      ),
                    ),
                    ...outgoing.map(
                      (r) => _OutgoingRequestRow(
                        request: r,
                        onCancel: () => svc.cancelFriendRequest(r.friendId),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              // Management header: search (only once the list is long) +
              // Find people – which is on the title line when there is one.
              if ((widget.title == null && widget.findPeople) || showSearch) ...[
                Row(
                  children: [
                    if (showSearch)
                      Expanded(
                        child: TextField(
                          onChanged: (v) => setState(() => _query = v),
                          decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(Icons.search, size: 18),
                            hintText: 'Search your community',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (widget.title == null && widget.findPeople) ...[
                      const SizedBox(width: 10),
                      findPeople,
                    ],
                  ],
                ),
                const SizedBox(height: 12),
              ],
              // PEOPLE YOU'VE MET: the co-attendance graph as suggestions —
              // additive to requests (someone you shared an event with,
              // not yet in your community). Never auto-connects.
              if (svc.suggestedPeople.isNotEmpty && q.isEmpty) ...[
                _SectionLabel("People you've met at events"),
                MimiCard.rows(
                  indent: 60,
                  rows: [
                    ...svc.suggestedPeople.map((p) => _SuggestedPersonRow(
                          person: p,
                          onAdd: () => sendCommunityRequest(
                            context: context,
                            userChannelSvc: svc,
                            userId: p['id'] is int ? p['id'] as int : int.tryParse('${p['id']}'),
                          ),
                        )),
                  ],
                ),
                const SizedBox(height: 18),
              ],
              if (people.isEmpty && !hasRequests)
                const Padding(
                  padding: EdgeInsets.only(top: 48),
                  child: MimiEmptyState(
                    icon: Icons.group_outlined,
                    title: 'No community yet',
                    line: 'Use Find people to add someone, or invite them to an event.',
                  ),
                )
              else ...[
                if (people.isNotEmpty) ...[
                  _SectionLabel('Your community · ${people.length}'),
                  if (shown.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: _MutedLine(text: 'No one matches your search.'),
                    )
                  else
                    MimiCard.rows(
                      rows: [
                        ...shown.map(
                          (person) => _CommunityPersonCard(
                            person: person,
                            svc: svc,
                            onOpenActivity: _openActivityApp,
                            onReact: (item, emoji) {
                              final bid = item['build_id'];
                              if (bid is int) {
                                svc.reactToActivity(bid, item['id'], emoji);
                              }
                            },
                            onUnfriend: person.friend == null
                                ? null
                                : () => _confirmUnfriend(person.friend!, svc),
                            onBlock: person.friend == null
                                ? null
                                : () => _confirmBlock(person.friend!, svc),
                          ),
                        ),
                      ],
                    ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  List<_CommunityPerson> _communityPeople(UserChannelService svc) {
    final byKey = <String, _CommunityPerson>{};

    _CommunityPerson ensure({
      required String key,
      int? userId,
      String? username,
      String? email,
      String? displayHandle,
      String? signatureName,
      String? signatureFont,
      Friend? friend,
    }) {
      final existing = byKey[key];
      if (existing != null) {
        existing.userId ??= userId;
        existing.username ??= username;
        existing.email ??= email;
        if (existing.displayHandle.isEmpty && displayHandle != null) {
          existing.displayHandle = displayHandle;
        }
        existing.signatureName ??= signatureName;
        existing.signatureFont ??= signatureFont;
        existing.friend ??= friend;
        return existing;
      }

      final person = _CommunityPerson(
        key: key,
        userId: userId,
        username: username,
        email: email,
        displayHandle: displayHandle ?? username ?? email ?? 'Someone',
        signatureName: signatureName,
        signatureFont: signatureFont,
        friend: friend,
      );
      byKey[key] = person;
      return person;
    }

    for (final f in svc.friends) {
      ensure(
        key: 'user:${f.userId}',
        userId: f.userId,
        username: f.username,
        email: f.email,
        displayHandle: f.displayHandle,
        signatureName: f.signatureName,
        signatureFont: f.signatureFont,
        friend: f,
      );
    }

    // Pending only: the person-card invite section is a respond surface, not
    // history (the timeline owns resolved-invite history).
    for (final invite in svc.pendingReceivedInvites) {
      final person = _personFromInvite(invite, true, ensure);
      person?.receivedInvites.add(invite);
    }

    for (final invite in svc.sentInvites) {
      final person = _personFromInvite(invite, false, ensure);
      person?.sentInvites.add(invite);
    }

    for (final raw in svc.activityFeed) {
      final item = Map<String, dynamic>.from(raw);
      final userId = (item['user_id'] as num?)?.toInt();
      if (userId == null) continue;
      ensure(
        key: 'user:$userId',
        userId: userId,
        displayHandle: item['handle']?.toString(),
        signatureName: item['signature_name']?.toString(),
        signatureFont: item['signature_font']?.toString(),
      ).activity.add(item);
    }

    final people = byKey.values.toList();
    people.sort(
      (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
    );
    return people;
  }

  _CommunityPerson? _personFromInvite(
    Map<String, dynamic> invite,
    bool received,
    _CommunityPerson Function({
      required String key,
      int? userId,
      String? username,
      String? email,
      String? displayHandle,
      String? signatureName,
      String? signatureFont,
      Friend? friend,
    })
    ensure,
  ) {
    final user = Map<String, dynamic>.from(
      (invite[received ? 'sender' : 'receiver'] as Map?) ?? {},
    );
    final id = (user['id'] as num?)?.toInt();
    final email = invite[received ? 'sender_email' : 'receiver_email']
        ?.toString();
    final key = id != null
        ? 'user:$id'
        : (email != null && email.isNotEmpty ? 'email:$email' : null);
    if (key == null) return null;

    return ensure(
      key: key,
      userId: id,
      username: user['username']?.toString(),
      email: user['email']?.toString() ?? email,
      displayHandle: user['display_handle']?.toString() ?? email,
      signatureName: user['signature_name']?.toString(),
      signatureFont: user['signature_font']?.toString(),
    );
  }

  Future<void> _confirmUnfriend(Friend friend, UserChannelService svc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${friend.displayHandle}?'),
        content: const Text(
          'They will be removed from your community. You can add them again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            style: mimiDangerStyle(),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await svc.unfriend(friend.userId);
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _confirmBlock(Friend friend, UserChannelService svc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Block ${friend.displayHandle}?'),
        content: const Text(
          'They will be removed from your community and will not be able to find you or send requests.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            style: mimiDangerStyle(),
            child: const Text('Block'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await svc.blockUser(friend.userId);
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(e.toString())));
      }
    }
  }
}

// Find people lives in its own popup: a search field over a scrollable list of
// results, so the list can grow long without pushing the community view around.
class _FindPeopleDialog extends StatefulWidget {
  final UserChannelService svc;
  const _FindPeopleDialog({required this.svc});

  @override
  State<_FindPeopleDialog> createState() => _FindPeopleDialogState();
}

class _FindPeopleDialogState extends State<_FindPeopleDialog> {
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  List<UserSearchResult> _searchResults = [];
  bool _searching = false;
  // The server's own words when it refused a search (rate limited).
  String? _searchRefused;

  UserChannelService get svc => widget.svc;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();

    if (value.trim().length < 2) {
      setState(() {
        _searchResults = [];
        _searching = false;
      });
      return;
    }

    setState(() {
      _searching = true;
      _searchRefused = null;
    });
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      List<UserSearchResult> results = [];
      String? refused;
      try {
        results = await svc.searchUsers(value.trim());
      } on PeopleSearchRefused catch (e) {
        refused = e.message;
      }
      if (!mounted) return;
      setState(() {
        _searchResults = results;
        _searchRefused = refused;
        _searching = false;
      });
    });
  }

  // Delegates to the shared helper so this dialog and the "People you've
  // met" row's inline Add can never diverge on the username-required recovery path.
  // Re-running the search is this caller's own concern: it repaints the row
  // as "Awaiting you"/pending.
  //
  // BY ACCOUNT ID, not by a typed identifier: a result carries no email, and
  // a person with no username used to be sent as their display name, which
  // resolved to nobody.
  Future<void> _sendRequest(UserSearchResult result) async {
    final sent = await sendCommunityRequest(
      context: context,
      userChannelSvc: svc,
      userId: result.userId,
    );
    if (sent && mounted) _onSearchChanged(_searchCtrl.text);
  }

  // What the empty list says. An address only finds somebody whole, so a
  // half-typed one is told that rather than "No people found".
  String _emptyNote() {
    final q = _searchCtrl.text.trim();
    if (_searchRefused != null) return _searchRefused!;
    if (q.length < 2) return 'Search by name, username or full email to add people.';
    if (_searching) return '';
    if (q.contains('@') && !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(q)) {
      return 'Type the full email address – part of one finds no one.';
    }
    return 'No people found.';
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const MimiPanelTitle(
        title: 'Find people',
        icon: Icons.person_add_alt_1,
      ),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      content: SizedBox(
        width: 400,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _searchCtrl,
              onChanged: _onSearchChanged,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'Name, username or full email',
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _searchResults.isEmpty
                  ? Center(
                      child: Text(
                        _emptyNote(),
                        style: TextStyle(
                          fontSize: MimiType.rowLine,
                          color: context.house.muted,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      children: _searchResults
                          .map(
                            (r) => _SearchResultRow(
                              result: r,
                              onSend: () => _sendRequest(r),
                              onCancel: () async {
                                if (r.relationship.friendId == null) return;
                                await svc.cancelFriendRequest(
                                  r.relationship.friendId!,
                                );
                                _onSearchChanged(_searchCtrl.text);
                              },
                            ),
                          )
                          .toList(),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        MimiLink(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Done',
        ),
      ],
    );
  }
}

class _CommunityPerson {
  final String key;
  int? userId;
  String? username;
  String? email;
  String displayHandle;
  String? signatureName;
  String? signatureFont;
  Friend? friend;
  final List<Map<String, dynamic>> receivedInvites = [];
  final List<Map<String, dynamic>> sentInvites = [];
  final List<Map<String, dynamic>> activity = [];

  _CommunityPerson({
    required this.key,
    required this.displayHandle,
    this.userId,
    this.username,
    this.email,
    this.signatureName,
    this.signatureFont,
    this.friend,
  });

  String get label => identityName(
    signatureName: signatureName,
    username: username,
    email: email,
    fallback: displayHandle,
  );
}

class _CommunityPersonCard extends StatefulWidget {
  final _CommunityPerson person;
  final UserChannelService svc;
  final void Function(Map<String, dynamic> item) onOpenActivity;
  final void Function(Map<String, dynamic> item, String emoji) onReact;
  final VoidCallback? onUnfriend;
  final VoidCallback? onBlock;

  const _CommunityPersonCard({
    required this.person,
    required this.svc,
    required this.onOpenActivity,
    required this.onReact,
    this.onUnfriend,
    this.onBlock,
  });

  @override
  State<_CommunityPersonCard> createState() => _CommunityPersonCardState();
}

class _CommunityPersonCardState extends State<_CommunityPersonCard> {
  bool _invitesOpen = false;
  bool _appsOpen = false;

  _CommunityPerson get person => widget.person;
  UserChannelService get svc => widget.svc;

  /// The same sheet an event page opens on a name, off an event. The gate is
  /// the server's: a friend, or somebody you have been at an event with.
  void _openProfile() {
    final uid = person.userId;
    if (uid == null) return;
    showPersonSheet(context, svc.personCard, '$uid', account: svc, door: 'account');
  }

  // This person's PUBLIC apps, from the friends-apps feed (each entry is a
  // build summary decorated with its "owner").
  List<Map<String, dynamic>> get _publicApps {
    final uid = person.userId;
    if (uid == null) return const [];
    return svc.friendsApps
        .map((a) => Map<String, dynamic>.from(a))
        .where((a) {
          final owner = a['owner'];
          return owner is Map && (owner['id'] as num?)?.toInt() == uid;
        })
        .toList();
  }

  void _openPublicApp(Map<String, dynamic> app) {
    final id = (app['id'] as num?)?.toInt();
    if (id == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MiniappScreen(
          socketClient: svc.socketClient,
          userChannelSvc: svc,
          buildId: id,
          titleHint: app['title']?.toString(),
          isOwner: false,
          appIcon: app['icon']?.toString(),
        ),
      ),
    );
  }

  void _openThread() {
    final id = person.userId;
    if (id == null) return;
    // A DM opens as a reduced sheet (tall bottom sheet on a phone, dialog on
    // desktop) rather than a full-screen route.
    showDmThreadSheet(
      context: context,
      userChannelSvc: svc,
      peerUserId: id,
      peerName: person.label,
      peerSignatureFont: person.signatureFont,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final activityUnread =
        person.userId == null ? 0 : svc.activityHintCount(person.userId!);
    final dmUnread =
        person.userId == null ? 0 : svc.dmUnreadFrom(person.userId!);
    final canMessage = person.userId != null;
    final compactActions = MediaQuery.sizeOf(context).width < 560;

    final handle = (person.username != null && person.username!.isNotEmpty)
        ? '@${person.username}'
        : person.displayHandle;
    final meta = dmUnread > 0
        ? 'New message'
        : activityUnread > 0
            ? 'New activity'
            : '';

    final hasApps = _publicApps.isNotEmpty;
    final hasInvites =
        person.receivedInvites.isNotEmpty || person.sentInvites.isNotEmpty;
    // A dot on the overflow button when something inside it needs attention.
    final menuDot = person.receivedInvites.isNotEmpty;

    // A ROW on the community card (MimiCard.rows draws the hairline between
    // people), not a card of its own. What it opens underneath — apps,
    // invites, activity — stays inside the row, split off by its own hairline.
    return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                // THE FACE AND THE NAME OPEN THE PROFILE. Tapping somebody is
                // what everybody tries first, and until now it did nothing
                // here — their handles, which they published deliberately,
                // reached no pixels outside an event page. Wrapped as one
                // target so the two halves of "who is this" behave alike.
                // A person with no account has nothing to open.
                Expanded(
                  child: InkWell(
                    onTap: person.userId == null ? null : _openProfile,
                    borderRadius: BorderRadius.circular(10),
                    child: Row(
                      children: [
                    _avatar(scheme),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SignatureText(
                            name: person.label,
                            font: person.signatureFont,
                            style: const TextStyle(fontSize: MimiType.heading),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              meta.isNotEmpty ? meta : handle,
                              style: TextStyle(
                                fontSize: MimiType.caption,
                                color: meta.isNotEmpty
                                    ? context.house.text
                                    : context.house.muted,
                                fontWeight: meta.isNotEmpty
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                      ],
                    ),
                  ),
                ),
                // ONE visible action per row: Message. Everything else lives
                // in the overflow menu below.
                if (canMessage) ...[
                  const SizedBox(width: 8),
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      if (compactActions)
                        MimiCircleButton(
                          onPressed: _openThread,
                          icon: Icons.chat_bubble_outline,
                          tooltip: 'Message',
                          onCard: true,
                        )
                      else
                        MimiPill(
                          onPressed: _openThread,
                          icon: Icons.chat_bubble_outline,
                          label: 'Message',
                        ),
                      if (dmUnread > 0)
                        const Positioned(top: -4, right: -4, child: _Dot()),
                    ],
                  ),
                ],
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    PopupMenuButton<String>(
                      icon: Icon(Icons.more_vert, color: context.house.ink),
                      tooltip: 'More',
                      onSelected: (value) {
                        switch (value) {
                          case 'apps':
                            setState(() => _appsOpen = !_appsOpen);
                            break;
                          case 'invites':
                            setState(() => _invitesOpen = !_invitesOpen);
                            break;
                          case 'remove':
                            widget.onUnfriend?.call();
                            break;
                          case 'block':
                            widget.onBlock?.call();
                            break;
                        }
                      },
                      itemBuilder: (_) => [
                        if (hasApps)
                          PopupMenuItem(
                            value: 'apps',
                            child: _MenuRow(
                              icon: Icons.apps_outlined,
                              label:
                                  _appsOpen ? 'Hide their apps' : 'Their apps',
                            ),
                          ),
                        if (hasInvites)
                          PopupMenuItem(
                            value: 'invites',
                            child: _MenuRow(
                              icon: Icons.mail_outline,
                              label: _invitesOpen
                                  ? 'Hide invites'
                                  : (person.receivedInvites.isNotEmpty
                                      ? 'Invites • new'
                                      : 'Invites'),
                            ),
                          ),
                        if (widget.onUnfriend != null || widget.onBlock != null)
                          const PopupMenuDivider(),
                        if (widget.onUnfriend != null)
                          const PopupMenuItem(
                            value: 'remove',
                            child: _MenuRow(
                                icon: Icons.person_remove_outlined,
                                label: 'Remove'),
                          ),
                        if (widget.onBlock != null)
                          const PopupMenuItem(
                            value: 'block',
                            child:
                                _MenuRow(icon: Icons.block, label: 'Block'),
                          ),
                      ],
                    ),
                    if (menuDot)
                      const Positioned(top: 6, right: 6, child: _Dot()),
                  ],
                ),
              ],
            ),
          ),
          if (_appsOpen && _publicApps.isNotEmpty) _appsSection(),
          if (_invitesOpen &&
              (person.receivedInvites.isNotEmpty ||
                  person.sentInvites.isNotEmpty))
            _invitesSection(),
        ],
    );
  }

  Widget _avatar(ColorScheme scheme) {
    final url = person.friend?.profileIconUrl;
    final emoji = person.friend?.profileIconEmoji;
    if (url != null && url.isNotEmpty) {
      return CircleAvatar(radius: 20, backgroundImage: NetworkImage(url));
    }
    // The house grey circle with blue-ink initials, the mark every row wears.
    return CircleAvatar(
      radius: 20,
      backgroundColor: context.house.circle,
      child: (emoji != null && emoji.isNotEmpty)
          ? Text(emoji, style: const TextStyle(fontSize: MimiType.heading))
          : Text(
              _initials(person.label),
              style: TextStyle(
                fontSize: MimiType.lead,
                fontWeight: FontWeight.w700,
                color: context.house.circleInk,
              ),
            ),
    );
  }

  String _initials(String s) {
    final parts =
        s.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }

  // This person's public apps, inline — tap a row to open the app.
  Widget _appsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: 1, thickness: 1, color: context.house.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Public events',
                style: TextStyle(
                  fontSize: MimiType.caption,
                  fontWeight: FontWeight.w600,
                  color: context.house.text,
                ),
              ),
              for (final app in _publicApps.take(20))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Text(
                    (app['icon']?.toString().isNotEmpty ?? false)
                        ? app['icon'].toString()
                        : '📱',
                    style: const TextStyle(fontSize: MimiType.heading),
                  ),
                  title: Text(app['title']?.toString() ?? 'Page'),
                  trailing: IconButton(
                    tooltip: 'Open page',
                    icon: const Icon(Icons.open_in_new, size: 20),
                    onPressed: () => _openPublicApp(app),
                  ),
                  onTap: () => _openPublicApp(app),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // App-collaboration invites involving THIS person, shown inline on their card
  // as a primary action: invites they sent you get Accept/Decline; invites you
  // sent them show as Pending.
  Widget _invitesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: 1, thickness: 1, color: context.house.hairline),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (person.receivedInvites.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    'Invited you to collaborate',
                    style: TextStyle(
                      fontSize: MimiType.caption,
                      fontWeight: FontWeight.w600,
                      color: context.house.text,
                    ),
                  ),
                ),
              for (final invite in person.receivedInvites)
                _ReceivedInviteTile(invite: invite, svc: svc),
              if (person.sentInvites.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    'You invited them to',
                    style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                  ),
                ),
              for (final invite in person.sentInvites)
                _SentInviteTile(invite: invite),
            ],
          ),
        ),
      ],
    );
  }

}

class _Dot extends StatelessWidget {
  const _Dot();

  @override
  Widget build(BuildContext context) => Container(
    width: 9,
    height: 9,
    decoration: BoxDecoration(
      color: context.house.danger,
      shape: BoxShape.circle,
    ),
  );
}


class _ReceivedInviteTile extends StatelessWidget {
  final Map<String, dynamic> invite;
  final UserChannelService svc;
  const _ReceivedInviteTile({required this.invite, required this.svc});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.apps_outlined),
      title: Text(invite['build_title']?.toString() ?? 'Page'),
      subtitle: const Text('Pending'),
      trailing: Wrap(
        spacing: 4,
        children: [
          MimiLink(
            onPressed: () =>
                svc.respondToInvite((invite['id'] as num).toInt(), 'declined'),
            label: 'Decline',
          ),
          MimiPill(
            onPressed: () =>
                svc.respondToInvite((invite['id'] as num).toInt(), 'accepted'),
            label: 'Accept',
          ),
        ],
      ),
    );
  }
}

class _SentInviteTile extends StatelessWidget {
  final Map<String, dynamic> invite;
  const _SentInviteTile({required this.invite});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.apps_outlined),
      title: Text(invite['build_title']?.toString() ?? 'Page'),
      subtitle: const Text('Pending'),
    );
  }
}


class _SearchResultRow extends StatelessWidget {
  final UserSearchResult result;
  final VoidCallback onSend;
  final VoidCallback onCancel;

  const _SearchResultRow({
    required this.result,
    required this.onSend,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    Widget action;
    if (result.relationship.isAccepted) {
      action = const Chip(
        label: Text('In community', style: TextStyle(fontSize: MimiType.micro)),
        visualDensity: VisualDensity.compact,
      );
    } else if (result.relationship.youSent) {
      action = MimiLink(
        onPressed: onCancel,
        label: 'Cancel',
      );
    } else if (result.relationship.theySent) {
      action = const Chip(
        label: Text('Awaiting you', style: TextStyle(fontSize: MimiType.micro)),
        visualDensity: VisualDensity.compact,
      );
    } else {
      action = MimiPill(
        onPressed: onSend,
        label: 'Add',
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: SignatureText(
              name: _identityLabel(
                result.signatureName,
                result.username,
                result.email,
                result.displayHandle,
              ),
              font: result.signatureFont,
              style: const TextStyle(fontSize: MimiType.heading),
            ),
          ),
          action,
        ],
      ),
    );
  }
}

class _IncomingRequestRow extends StatelessWidget {
  final FriendRequest request;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  const _IncomingRequestRow({
    required this.request,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    // A row on the requests card, not a card of its own.
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            _requestAvatar(context, request),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Words stay whole at any text size (word_fit.dart,
                  // RENDER-PLAN part 3): "Sama / ntha Okon / kwo…" at 3.1x.
                  WordFit(
                    text: _identityLabel(
                      request.signatureName,
                      request.username,
                      request.email,
                      request.displayHandle,
                    ),
                    style: googleFontStyle(
                      request.signatureFont,
                      const TextStyle(fontSize: MimiType.heading, fontWeight: FontWeight.w600, letterSpacing: 0, height: 1.1),
                    ),
                    child: SignatureText(
                      name: _identityLabel(
                        request.signatureName,
                        request.username,
                        request.email,
                        request.displayHandle,
                      ),
                      font: request.signatureFont,
                      // Three at 1x: once WordFit brings the size down, the
                      // scaled one-line cap came down with it and cut the
                      // surname ("Okonkwo…").
                      maxLines: 3,
                      style: const TextStyle(fontSize: MimiType.heading),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Text(
                      'Wants to connect',
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ),
                ],
              ),
            ),
            // Icon-only answers are the house circles. The green tick and red
            // cross went with the stock buttons; the icons and tooltips still
            // say which is which.
            MimiCircleButton(
              icon: Icons.check,
              onPressed: onAccept,
              tooltip: 'Accept',
              onCard: true,
            ),
            const SizedBox(width: 8),
            MimiCircleButton(
              icon: Icons.close,
              onPressed: onDecline,
              tooltip: 'Decline',
              onCard: true,
            ),
          ],
        ),
    );
  }
}

class _OutgoingRequestRow extends StatelessWidget {
  final FriendRequest request;
  final VoidCallback onCancel;

  const _OutgoingRequestRow({required this.request, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    // A row on the requests card, not a card of its own.
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            _requestAvatar(context, request),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SignatureText(
                    name: _identityLabel(
                      request.signatureName,
                      request.username,
                      request.email,
                      request.displayHandle,
                    ),
                    font: request.signatureFont,
                    style: const TextStyle(fontSize: MimiType.heading),
                  ),
                  Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Text(
                      'Request sent',
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ),
                ],
              ),
            ),
            MimiLink(onPressed: onCancel, label: 'Cancel'),
          ],
        ),
    );
  }
}

Widget _requestAvatar(BuildContext context, FriendRequest request) {
  final url = request.profileIconUrl;
  final emoji = request.profileIconEmoji;
  if (url != null && url.isNotEmpty) {
    return CircleAvatar(radius: 20, backgroundImage: NetworkImage(url));
  }

  final label = _identityLabel(
    request.signatureName,
    request.username,
    request.email,
    request.displayHandle,
  );
  // Same grey circle as the community rows below it.
  return CircleAvatar(
    radius: 20,
    backgroundColor: context.house.circle,
    child: emoji != null && emoji.isNotEmpty
        ? Text(emoji, style: const TextStyle(fontSize: MimiType.heading))
        : Text(
            _requestInitials(label),
            style: TextStyle(
              fontSize: MimiType.lead,
              fontWeight: FontWeight.w700,
              color: context.house.circleInk,
            ),
          ),
  );
}

String _requestInitials(String value) {
  final parts = value
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
}

String _identityLabel(
  String? signatureName,
  String? username,
  String? email,
  String fallback,
) {
  final sig = signatureName?.trim();
  if (sig != null && sig.isNotEmpty) return sig;
  final name = username?.trim();
  if (name != null && name.isNotEmpty) return name;
  final mail = email?.trim();
  if (mail != null && mail.isNotEmpty) return mail;
  return fallback;
}

/// One co-attendance suggestion: name, "from <event>", Add.
class _SuggestedPersonRow extends StatelessWidget {
  const _SuggestedPersonRow({required this.person, required this.onAdd});
  final Map<String, dynamic> person;
  final Future<bool> Function() onAdd;

  @override
  Widget build(BuildContext context) {
    final name = identityName(
      signatureName: person['signature_name'] as String?,
      username: person['username'] as String?,
      fallback: (person['display_handle'] as String?) ?? 'Someone',
    );
    final n = int.tryParse('${person['shared_count'] ?? 1}') ?? 1;
    final title = '${person['shared_title'] ?? ''}';
    final sub = n > 1 ? 'From $title and ${n - 1} more' : (title.isEmpty ? 'You were at an event together' : 'From $title');
    // A row on the "met at events" card: the card's own padding, the grey
    // circle, the house pill.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: context.house.circle,
            child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?', style: TextStyle(fontWeight: FontWeight.w700, color: context.house.circleInk)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: MimiType.caption, color: context.house.muted)),
              ],
            ),
          ),
          MimiPill(
            onPressed: onAdd,
            label: 'Add',
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  // THE HOUSE SECTION HEADING (17, brand face) over each group's card. It was
  // a small 12pt label in the scheme's secondary blue.
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 2, top: 4, bottom: 10),
        child: MimiHeading(text),
      );
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  const _MenuRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 10),
          Text(label),
        ],
      );
}


class _MutedLine extends StatelessWidget {
  final String text;
  const _MutedLine({required this.text});

  @override
  Widget build(BuildContext context) {
    return Text(text, style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted));
  }
}

