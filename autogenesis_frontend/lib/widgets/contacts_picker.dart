import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'contacts_source_stub.dart'
    if (dart.library.io) 'contacts_source_io.dart';
import 'mimi_panel_theme.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// INVITE FROM THE DEVICE'S OWN ADDRESS BOOK.
///
/// A CSV is what a planner has; contacts are what everybody else has. The two
/// doors end in the same place — the server's `invite_contacts` hands its rows
/// to the same `Invites.send_many/3` the file import uses, so the cap, the
/// de-duplication, the already-invited skip and the tally are one
/// implementation.
///
/// AN ADDRESS OR A NUMBER (UX-AUDIT-2 M6). A contact with an email is invited
/// by email, as before. One with only a number used to be greyed out ("Mimi
/// can't text invitations yet") – half of anybody's address book. There is
/// still no SMS provider, and none is needed: the host texts the invitation
/// from their own device, with that person's own link in it
/// (`Invites.invite_by_text/3`), so their answer lands on their own row.
///
/// NOTHING LEAVES THE DEVICE BUT THE ROWS THE HOST PICKED. The list is read
/// locally and never uploaded; only the selected name-and-address pairs are
/// sent, on the tap that sends them.
class ContactPick {
  const ContactPick({required this.name, this.email, this.phone});
  final String name;

  /// Set for a contact invited by email; null for one texted.
  final String? email;

  /// Set for a contact with only a number – the host texts them.
  final String? phone;
}

/// HOW MANY GO OUT AT ONCE. `Autogenesis.Invites.import_cap/0` is the
/// authority and enforces it whatever the client sends; this is what the
/// picker stops you at, so the number is honest BEFORE the tap rather than
/// explained afterwards. If the two ever drift, the server wins and its own
/// tally says so in the summary — which is why nothing here counts for
/// itself.
const int kInviteImportCap = 500;

/// Whether this build can read contacts at all. Android and iOS only — the
/// web and desktop have no address book to ask for, and the caller hides its
/// entry point rather than offering something that cannot answer.
bool get contactsAvailable =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Opens the picker. Returns the chosen contacts, or null if the host backed
/// out or refused permission — which is not an error and gets no snackbar.
Future<List<ContactPick>?> pickContactsToInvite(
  BuildContext context, {
  required int cap,
}) {
  return showModalBottomSheet<List<ContactPick>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => MimiPanelTheme(child: _ContactsSheet(cap: cap)),
  );
}

class _ContactsSheet extends StatefulWidget {
  const _ContactsSheet({required this.cap});
  final int cap;

  @override
  State<_ContactsSheet> createState() => _ContactsSheetState();
}

class _Row {
  _Row(this.name, this.email, this.phone);
  final String name;
  final String? email;
  final String? phone;
  bool get byEmail => email != null && email!.isNotEmpty;
  bool get byText => !byEmail && phone != null && phone!.isNotEmpty;
  bool get invitable => byEmail || byText;

  /// One key per person, whichever way they are reached.
  String get key => byEmail ? 'e:${email!}' : 't:${phone ?? ''}';
}

class _ContactsSheetState extends State<_ContactsSheet> {
  Color get _ink => context.house.text;
  Color get _bg => context.house.ground;
  Color get _border => context.house.hairline;
  Color get _muted => context.house.muted;

  List<_Row> _rows = const [];
  final Set<String> _chosen = <String>{};
  String _q = '';
  bool _loading = true;
  bool _denied = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final granted = await requestContactsPermission();
      if (!mounted) return;
      if (!granted) {
        setState(() {
          _loading = false;
          _denied = true;
        });
        return;
      }

      final contacts = await readDeviceContacts();
      if (!mounted) return;

      final rows = [for (final c in contacts) _Row(c.name, c.email, c.phone)];

      // Invitable first, then alphabetical inside each half: the rows that can
      // do something are the ones somebody came here for, and a list that
      // interleaves them makes the reader hunt.
      rows.sort((a, b) {
        if (a.invitable != b.invitable) return a.invitable ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _denied = true;
      });
    }
  }

  List<_Row> get _visible {
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return _rows;
    return _rows
        .where((r) =>
            r.name.toLowerCase().contains(q) ||
            (r.email ?? '').toLowerCase().contains(q) ||
            (r.phone ?? '').contains(q))
        .toList();
  }

  bool get _full => _chosen.length >= widget.cap;

  void _toggle(_Row r) {
    final key = r.key;
    setState(() {
      if (_chosen.contains(key)) {
        _chosen.remove(key);
      } else if (!_full) {
        _chosen.add(key);
      }
    });
  }

  void _send() {
    final picked = <ContactPick>[];
    final seen = <String>{};
    for (final r in _rows) {
      if (!r.invitable || !_chosen.contains(r.key) || !seen.add(r.key)) continue;
      // SEND-PLAN §1: BOTH, when the contact has both. It used to carry one or
      // the other – an address if there was one, otherwise a number – which
      // decided the channel here, in the picker, before the host was asked.
      // The host picks the destination now, so the row has to keep whatever it
      // has or "text them anyway" has nothing to text.
      picked.add(ContactPick(name: r.name, email: r.email, phone: r.phone));
    }
    Navigator.of(context).pop(picked);
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.86,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scroll) => Container(
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: _border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Invite from contacts',
                      style: roleStyle(TextRole.section, house: context.house).copyWith(
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            if (!_loading && !_denied)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Search contacts',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _q = v),
                ),
              ),
            Expanded(child: _body(scroll)),
            if (!_loading && !_denied) _footer(),
          ],
        ),
      ),
    );
  }

  Widget _body(ScrollController scroll) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    if (_denied) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36),
          child: Text(
            "Mimi can't read your contacts. You can turn that on in your settings, "
            'or invite people by email instead.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: MimiType.body, height: 1.45, color: _muted),
          ),
        ),
      );
    }

    final rows = _visible;
    if (rows.isEmpty) {
      return Center(
        child: Text('Nobody here by that name.',
            style: TextStyle(fontSize: MimiType.body, color: _muted)),
      );
    }

    return ListView.separated(
      controller: scroll,
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: rows.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: _border),
      itemBuilder: (context, i) => _row(rows[i]),
    );
  }

  Widget _row(_Row r) {
    if (!r.invitable) {
      // DRAWN, DISABLED, AND TOLD WHY. Not hidden: half an address book has
      // no email on it, and a picker missing half of what somebody can see in
      // their own contacts reads as broken.
      return Opacity(
        opacity: 0.55,
        child: ListTile(
          enabled: false,
          dense: true,
          leading: _avatar(r.name),
          title: Text(r.name, style: TextStyle(fontSize: MimiType.rowTitle, color: _ink)),
          subtitle: Text(
            'No email or number',
            style: TextStyle(fontSize: MimiType.caption, color: _muted),
          ),
        ),
      );
    }

    final on = _chosen.contains(r.key);
    return ListTile(
      dense: true,
      leading: _avatar(r.name),
      title: Text(r.name, style: TextStyle(fontSize: MimiType.rowTitle, color: _ink)),
      subtitle: Text(
        r.byEmail ? r.email! : '${r.phone} · you text them the invite',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: MimiType.caption, color: _muted),
      ),
      trailing: Checkbox(
        value: on,
        // The cap stops you choosing a twenty-first, and says so below rather
        // than refusing a tap with no explanation.
        onChanged: (!on && _full) ? null : (_) => _toggle(r),
      ),
      onTap: (!on && _full) ? null : () => _toggle(r),
    );
  }

  Widget _avatar(String name) {
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    return CircleAvatar(
      radius: 16,
      backgroundColor: _border,
      child: Text(
        initial,
        style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _ink),
      ),
    );
  }

  Widget _footer() {
    final n = _chosen.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: _border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_full)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                "That's ${widget.cap} – the most that can go out at once. "
                'Send these and come back for the rest.',
                style: TextStyle(fontSize: MimiType.caption, color: _muted),
              ),
            ),
          FilledButton(
            onPressed: n == 0 ? null : _send,
            child: Text(n == 0
                ? 'Choose who to invite'
                : 'Invite $n ${n == 1 ? 'person' : 'people'}'),
          ),
        ],
      ),
    );
  }
}
