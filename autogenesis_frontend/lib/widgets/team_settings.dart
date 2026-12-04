import '../config.dart';
import 'package:flutter/material.dart';

import '../models/user_profile.dart';
import '../services/funnel_client.dart';
import '../services/host_scope.dart' show TeamScope;
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import 'brand_kit.dart';
import 'domain_door.dart' show breakableAddress;
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'public_page_card.dart';
import 'saved_looks.dart';
import 'saved_places_card.dart';

/// TEAMS IN PROFILE SETTINGS (TEAMS-PLAN §2–§3, owner Sep 29 2026).
///
/// A team is a host kept by a group: its own name, address, logo and colours,
/// looks, places, public page and followers. It lives in Profile settings,
/// under "Your events", because it is the same set of things a person keeps
/// there – belonging to a group instead.
///
/// [teamRowsCard] is the section's card on the summary: a row per team (and
/// per invitation), then "Make a team". [TeamPage] is one team, the Profile
/// settings shape again – the team's card, then rows that each open a page.
/// The pages are the SAME cards Profile settings uses, pointed at the team
/// through a [TeamScope]. [NewTeamPage] names a new one.
///
/// Navigation state is the Profile settings screen's own (the team open, the
/// page within it), so its one back button steps back one level at a time.

/// The sub-pages of a team, by key: their titles.
const teamPageTitles = <String, String>{
  'people': 'Organizers',
  'look': "How the team's events look",
  'places': "The team's places",
  'public': "The team's public page",
  'name': 'Name',
  'handle': 'Address',
};

/// "Owner · 3 organizers" – what a team's row says about it.
String teamRowLine(TeamSummary t) {
  if (!t.active) return 'Invited – tap to answer';
  final n = t.organizers;
  final who = n <= 1 ? 'just you' : '$n organizers';
  return t.owner ? 'Owner · $who' : 'Organizer · $who';
}

/// Profile settings' Teams card: a row per team, then "Make a team".
Widget teamRowsCard(
  BuildContext context, {
  required List<TeamSummary> teams,
  required ValueChanged<TeamSummary> onOpen,
  required VoidCallback onNew,
}) {
  return EventPanelCard(
    platform: true,
    children: [
      for (final t in teams)
        EventPanelRow(
          key: ValueKey('profile-team-${t.id}'),
          platform: true,
          icon: t.active ? Icons.groups_outlined : Icons.mail_outline,
          title: t.name,
          subtitle: teamRowLine(t),
          onTap: () => onOpen(t),
        ),
      EventPanelRow.add(
        key: const ValueKey('profile-team-new'),
        platform: true,
        icon: Icons.group_add_outlined,
        title: 'Make a team',
        subtitle: 'For a business, club or school group that hosts together',
        onTap: onNew,
      ),
    ],
  );
}

String _words(Object e) => e.toString().replaceFirst('Exception: ', '');

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(SnackBar(content: Text(text)));

/// NAME A NEW TEAM – one field and one button. The team's address is minted
/// from its name and can be changed on its page.
class NewTeamPage extends StatefulWidget {
  const NewTeamPage({super.key, required this.svc, required this.onMade});

  final UserChannelService svc;

  /// The team just made, as the server now has it.
  final ValueChanged<TeamSummary> onMade;

  @override
  State<NewTeamPage> createState() => _NewTeamPageState();
}

class _NewTeamPageState extends State<NewTeamPage> {
  final _name = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final body = await widget.svc.teamCall('create_team', {'name': name});
      final t = body['team'];
      if (!mounted) return;
      if (t is Map) {
        FunnelClient.instance.track('team_section_opened', props: {'door': 'made'});
        widget.onMade(TeamSummary.fromJson(Map<String, dynamic>.from(t)));
      }
    } catch (e) {
      if (mounted) _say(context, _words(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'A team hosts events together – a restaurant and its staff, a club, a '
          'school group. It gets its own address, logo, looks, places and public '
          'page, and everyone you add runs its events with you.',
          style: roleStyle(TextRole.body, house: h).copyWith(color: h.muted),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('team-new-name'),
          controller: _name,
          enabled: !_busy,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          maxLength: 60,
          decoration: const InputDecoration(labelText: "The team's name", isDense: true, border: OutlineInputBorder()),
          onSubmitted: (_) => _make(),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: MimiPrimaryButton(
            key: const ValueKey('team-new-make'),
            label: _busy ? 'Making it…' : 'Make the team',
            onPressed: _busy ? null : _make,
          ),
        ),
      ],
    );
  }
}

/// ONE TEAM – its card and rows, or one of its pages ([sub]).
class TeamPage extends StatefulWidget {
  const TeamPage({
    super.key,
    required this.svc,
    required this.team,
    required this.sub,
    required this.openSub,
    required this.onGone,
    required this.onBackToTeam,
  });

  final UserChannelService svc;
  final TeamScope team;

  /// The page open within the team (a [teamPageTitles] key), or null.
  final String? sub;
  final ValueChanged<String> openSub;

  /// The team is no longer this person's to look at (left, deleted, declined).
  final VoidCallback onGone;

  /// Back from one of its pages to the team (after a name or address saves).
  final VoidCallback onBackToTeam;

  @override
  State<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends State<TeamPage> {
  bool _busy = false;
  final _email = TextEditingController();
  final _field = TextEditingController();
  String? _fieldFor;

  @override
  void initState() {
    super.initState();
    if (widget.team.detail == null) widget.team.load();
    // What the rows say is set.
    if (!widget.team.looksLoaded) widget.team.listLooks();
    if (!widget.team.placesLoaded) widget.team.listPlaces();
  }

  @override
  void dispose() {
    _email.dispose();
    _field.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _d => widget.team.detail;
  bool get _owner => _d?['role'] == 'owner';
  int get _id => widget.team.teamId;

  Future<void> _call(String event, Map<String, dynamic> payload, {String? done, bool gone = false, bool back = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.svc.teamCall(event, {'team_id': _id, ...payload});
      if (!mounted) return;
      if (done != null) _say(context, done);
      if (gone) {
        widget.onGone();
      } else {
        await widget.team.load();
        if (back && mounted) widget.onBackToTeam();
      }
    } catch (e) {
      if (mounted) _say(context, _words(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.of(c).pop(true), child: Text(yes)),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.team,
      builder: (context, _) {
        final d = _d;
        if (d == null) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        if (d['state'] == 'invited') return _invitation(d);
        return switch (widget.sub) {
          'people' => _people(d),
          'look' => _look(),
          'places' => SavedPlacesCard(places: widget.team, showHeading: false),
          'public' => PublicPageCard(svc: widget.team, showHeading: false),
          'name' || 'handle' => _edit(d, widget.sub!),
          _ => _summary(d),
        };
      },
    );
  }

  Widget _heading(String text, {double top = 20}) =>
      Padding(padding: EdgeInsets.fromLTRB(4, top, 4, 10), child: MimiHeading(text));

  Widget _logo(Map<String, dynamic> d, {double size = 48}) {
    final logo = '${d['logo'] ?? ''}';
    final h = context.house;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size / 4),
      child: Container(
        width: size,
        height: size,
        color: h.field,
        alignment: Alignment.center,
        child: logo.isEmpty
            ? Icon(Icons.groups_outlined, size: size * 0.5, color: h.muted)
            : Image.network(logo, width: size, height: size, fit: BoxFit.contain, errorBuilder: (_, _, _) => Icon(Icons.groups_outlined, color: h.muted)),
      ),
    );
  }

  Widget _card(Map<String, dynamic> d) {
    final h = context.house;
    final url = '${d['url'] ?? ''}'.replaceFirst(RegExp(r'^https?://'), '');
    return MimiCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          _logo(d),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${d['name'] ?? ''}', style: roleStyle(TextRole.section, house: h)),
                if (url.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(url, style: roleStyle(TextRole.rowLine, house: h).copyWith(color: h.muted)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _invitation(Map<String, dynamic> d) {
    final h = context.house;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(d),
        _heading('Your invitation'),
        MimiCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "You're asked to organize events for ${d['name']}. Say yes and you run every event it hosts, "
                'with its look, places and public page.',
                style: roleStyle(TextRole.body, house: h),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  MimiPrimaryButton(
                    key: const ValueKey('team-accept'),
                    label: 'Join the team',
                    onPressed: _busy ? null : () => _call('respond_team_invite', {'accept': true}, done: "You're on the team."),
                  ),
                  MimiLink(
                    key: const ValueKey('team-decline'),
                    label: 'No thanks',
                    onPressed: _busy ? null : () => _call('respond_team_invite', {'accept': false}, gone: true),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _summary(Map<String, dynamic> d) {
    final people = (d['people'] as List?)?.whereType<Map>().toList() ?? const [];
    final active = people.where((p) => p['state'] == 'active').length;
    final invited = people.where((p) => p['state'] == 'invited').length;
    final brand = widget.team.brand;
    final looksN = widget.team.looksLoaded ? widget.team.looks.length : null;
    final placesN = widget.team.placesLoaded ? widget.team.places.length : null;
    final lookParts = [
      if ('${brand['logo'] ?? ''}'.isNotEmpty || '${brand['logo_dark'] ?? ''}'.isNotEmpty) 'Its logo',
      if (widget.team.brandColors.isNotEmpty) '${widget.team.brandColors.length} brand colour${widget.team.brandColors.length == 1 ? '' : 's'}',
      if (looksN != null && looksN > 0) '$looksN saved look${looksN == 1 ? '' : 's'}',
    ];
    final url = '${d['url'] ?? ''}'.replaceFirst(RegExp(r'^https?://'), '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(d),
        if (_owner) ...[
          _heading('About the team'),
          EventPanelCard(
            platform: true,
            children: [
              EventPanelRow(
                key: const ValueKey('team-row-name'),
                platform: true,
                icon: Icons.badge_outlined,
                title: 'Name',
                subtitle: '${d['name'] ?? ''}',
                onTap: () => widget.openSub('name'),
              ),
              EventPanelRow(
                key: const ValueKey('team-row-handle'),
                platform: true,
                icon: Icons.alternate_email,
                title: 'Address',
                subtitle: url.isEmpty ? 'None yet' : url,
                onTap: () => widget.openSub('handle'),
              ),
            ],
          ),
        ],
        _heading("The team's events"),
        EventPanelCard(
          platform: true,
          children: [
            EventPanelRow(
              key: const ValueKey('team-row-people'),
              platform: true,
              icon: Icons.groups_outlined,
              title: 'Organizers',
              subtitle: [
                active == 1 ? 'Just you' : '$active organizers',
                if (invited > 0) '$invited invited',
              ].join(' · '),
              onTap: () => widget.openSub('people'),
            ),
            EventPanelRow(
              key: const ValueKey('team-row-look'),
              platform: true,
              icon: Icons.palette_outlined,
              title: "How the team's events look",
              subtitle: lookParts.isEmpty ? 'Its logo, brand colours and saved looks' : lookParts.join(' · '),
              onTap: () => widget.openSub('look'),
            ),
            EventPanelRow(
              key: const ValueKey('team-row-places'),
              platform: true,
              icon: Icons.place_outlined,
              title: "The team's places",
              subtitle: placesN == null || placesN == 0 ? 'The places its events happen at' : '$placesN saved',
              onTap: () => widget.openSub('places'),
            ),
            EventPanelRow(
              key: const ValueKey('team-row-public'),
              platform: true,
              icon: Icons.public,
              title: "The team's public page",
              subtitle: d['public_page'] == true ? 'On – its link and website list' : 'Off – a link and website list for its events',
              onTap: () => widget.openSub('public'),
            ),
          ],
        ),
        _heading(_owner ? 'Delete' : 'Leave'),
        EventPanelCard(
          platform: true,
          children: [
            if (_owner)
              EventPanelRow(
                key: const ValueKey('team-delete'),
                platform: true,
                icon: Icons.delete_outline,
                title: 'Delete the team',
                titleColor: Theme.of(context).colorScheme.error,
                subtitle: "Its events go back to the people who made them. Its address keeps opening them.",
                onTap: _busy
                    ? null
                    : () async {
                        if (await _confirm('Delete ${d['name']}?', "Its events go back to the people who made them, and its followers are let go. Links sent under its address keep working.", 'Delete')) {
                          await _call('delete_team', const {}, done: 'The team is deleted.', gone: true);
                        }
                      },
              )
            else
              EventPanelRow(
                key: const ValueKey('team-leave'),
                platform: true,
                icon: Icons.logout,
                title: 'Leave the team',
                subtitle: "Events you made for it stay with it – its owner takes them on.",
                onTap: _busy
                    ? null
                    : () async {
                        if (await _confirm('Leave ${d['name']}?', "You stop running its events. Any you made for it pass to its owner, and you stay on them as a guest.", 'Leave')) {
                          await _call('leave_team', const {}, done: "You've left the team.", gone: true);
                        }
                      },
              ),
          ],
        ),
        if (_owner && active > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'To leave it, make another organizer its owner first – in Organizers.',
              style: roleStyle(TextRole.caption, house: context.house).copyWith(color: context.house.muted),
            ),
          ),
      ],
    );
  }

  Widget _people(Map<String, dynamic> d) {
    final h = context.house;
    final people = (d['people'] as List?)?.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList() ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('On the team', top: 0),
        EventPanelCard(
          platform: true,
          children: [
            for (final p in people)
              EventPanelRow(
                key: ValueKey('team-person-${p['member_id']}'),
                platform: true,
                icon: p['state'] == 'invited' ? Icons.mail_outline : Icons.person_outline,
                // An invited address may wrap at its dots, not mid-word.
                title: breakableAddress('${p['name']}') + (p['you'] == true ? ' (you)' : ''),
                subtitle: p['role'] == 'owner' ? 'Owner' : (p['state'] == 'invited' ? 'Invited' : 'Organizer'),
                trailing: _owner && p['role'] != 'owner' ? _personMenu(p) : null,
              ),
          ],
        ),
        if (_owner) ...[
          _heading('Add an organizer'),
          MimiCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "They run every event the team hosts, with you. Somebody without Mimi gets an email, and the invitation waits for them.",
                  style: roleStyle(TextRole.caption, house: h).copyWith(color: h.muted),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('team-invite-email'),
                  controller: _email,
                  enabled: !_busy,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Their email', isDense: true, border: OutlineInputBorder()),
                  onSubmitted: (_) => _invite(),
                ),
                const SizedBox(height: 10),
                MimiPill(key: const ValueKey('team-invite-send'), label: 'Invite', onPressed: _busy ? null : _invite),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _invite() async {
    final email = _email.text.trim();
    if (email.isEmpty) return;
    await _call('invite_organizer', {'email': email}, done: 'Invitation sent.');
    if (mounted) _email.clear();
  }

  Widget _personMenu(Map<String, dynamic> p) {
    final invited = p['state'] == 'invited';
    return PopupMenuButton<String>(
      key: ValueKey('team-person-menu-${p['member_id']}'),
      tooltip: 'More',
      icon: const Icon(Icons.more_horiz),
      onSelected: (v) async {
        if (v == 'owner') {
          if (await _confirm('Make ${p['name']} the owner?', 'They run the team from now on. You stay on as an organizer.', 'Make owner')) {
            await _call('hand_over_team', {'user_id': p['user_id']}, done: '${p['name']} owns the team now.');
          }
        } else if (v == 'remove') {
          await _call('remove_organizer', {'member_id': p['member_id']}, done: invited ? 'Invitation withdrawn.' : '${p['name']} is off the team.');
        }
      },
      itemBuilder: (_) => [
        if (!invited && p['user_id'] != null) const PopupMenuItem(value: 'owner', child: Text('Make owner')),
        PopupMenuItem(value: 'remove', child: Text(invited ? 'Withdraw the invitation' : 'Take off the team')),
      ],
    );
  }

  Widget _look() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading("The team's brand", top: 0),
        BrandCard(svc: widget.team, showHeading: false),
        _heading("The team's looks"),
        SavedLooksCard(looks: widget.team, showHeading: false),
      ],
    );
  }

  Widget _edit(Map<String, dynamic> d, String which) {
    final h = context.house;
    final handle = which == 'handle';
    if (_fieldFor != which) {
      _fieldFor = which;
      _field.text = handle ? '${d['handle'] ?? ''}' : '${d['name'] ?? ''}';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          handle
              ? "Its public page and its events' links. Links already sent keep working."
              : 'What guests see as the host, on every event the team runs.',
          style: roleStyle(TextRole.body, house: h).copyWith(color: h.muted),
        ),
        const SizedBox(height: 14),
        TextField(
          key: ValueKey('team-edit-$which'),
          controller: _field,
          enabled: !_busy,
          autofocus: true,
          maxLength: handle ? 30 : 60,
          decoration: InputDecoration(
            labelText: handle ? 'Address' : "The team's name",
            prefixText: handle ? '${Config.webApexDomain}/' : null,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: MimiPrimaryButton(
            key: ValueKey('team-edit-save-$which'),
            label: _busy ? 'Saving…' : 'Save',
            onPressed: _busy
                ? null
                : () => _call(handle ? 'set_team_handle' : 'rename_team', {handle ? 'handle' : 'name': _field.text.trim()}, done: 'Saved.', back: true),
          ),
        ),
      ],
    );
  }
}
