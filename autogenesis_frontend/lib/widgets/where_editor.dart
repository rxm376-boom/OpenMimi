// THE WHERE EDITOR (owner, Sep 26 2026).
//
// "Where" was a text box: a name, and – only in Settings – a second box for
// the street, with nothing to say which was which and no search behind either.
// A name alone gave no map, no directions and no weather, and nothing told the
// host why.
//
// ONE EDITOR FOR THE WHOLE QUESTION, which is where people ARE:
//
//   A place          your saved places first (one tap fills everything); then
//                    the NAME (what guests call it – "University Center" is a
//                    whole answer) and the ADDRESS, a separate field that
//                    searches as you type: your recent streets first, then
//                    real places. Picking one fills the street and its pin.
//                    "Also online" adds a link (a hybrid event).
//   Online           no physical place at all (owner: an online event shows
//                    none) – the link, or Mimi creates the Zoom meeting.
//   The group picks  guests suggest places and vote; the host locks one in.
//
// Both the place chip and the link chip open it, from Make it yours, the
// desk's details row, and (its address field) Settings. It returns a
// `FactEdit` for `set_build_facts`; a saved place travels by ID and the server
// fills it in from the host's own list.

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/user_channel_service.dart';
import 'setup_facts_block.dart' show FactEdit;
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Typed text -> place suggestions (`{name, address, formatted, lat, lon}`);
/// null when the lookup failed.
typedef PlaceSearch = Future<List<Map<String, dynamic>>?> Function(String query);

/// Open the Where editor for a `where` fact (the place or the link chip).
Future<FactEdit?> showWhereEditor(
  BuildContext context,
  Map<String, dynamic> fact, {
  UserChannelService? places,
  PlaceSearch? search,
}) {
  return showModalBottomSheet<FactEdit>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _WhereSheet(fact: fact, places: places, search: search),
  );
}

class _WhereSheet extends StatefulWidget {
  const _WhereSheet({required this.fact, this.places, this.search});

  final Map<String, dynamic> fact;
  final UserChannelService? places;
  final PlaceSearch? search;

  @override
  State<_WhereSheet> createState() => _WhereSheetState();
}

class _WhereSheetState extends State<_WhereSheet> {
  late final Map<String, dynamic> _where = widget.fact['where'] is Map
      ? Map<String, dynamic>.from(widget.fact['where'] as Map)
      : const <String, dynamic>{};

  String get _channel => '${_where['channel'] ?? ''}';
  bool get _hadVote => _where['place_vote'] == true;
  String get _hadName => '${_where['name'] ?? ''}';
  String get _hadAddress => '${_where['address'] ?? ''}';
  String get _hadLink => '${_where['link'] ?? ''}';

  late String _mode = _channel == 'virtual' ? 'online' : (_hadVote ? 'vote' : 'place');
  late bool _alsoOnline = _channel == 'hybrid';
  late final _name = TextEditingController(text: _hadName);
  late final _address = TextEditingController(text: _hadAddress);
  late final _link = TextEditingController(text: _hadLink);
  bool _saveToMine = false;
  String? _error;

  /// The pin a picked suggestion brought, and how it was picked – kept only
  /// while the address still reads what was picked.
  Map<String, dynamic>? _picked;

  @override
  void initState() {
    super.initState();
    final p = widget.places;
    if (p != null && !p.placesLoaded) p.listPlaces();
  }

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _link.dispose();
    super.dispose();
  }

  // ── saving ───────────────────────────────────────────────────────────────

  /// One of the host's saved places: by id, the server fills in the rest.
  void _useSaved(Map<String, dynamic> place) {
    final id = place['id'];
    if (id is! int) return;
    Navigator.of(context).pop(FactEdit(
      placeId: id,
      placeHow: 'saved',
      placeVote: _hadVote ? false : null,
      details: {
        // A saved place is somewhere people go: an online event becomes one
        // in person; a hybrid one stays hybrid.
        if (_channel == 'virtual') 'channel': 'in_person',
      },
    ));
  }

  void _savePlace() {
    final name = _name.text.trim();
    final address = _address.text.trim();
    if (name.isEmpty && address.isEmpty) {
      setState(() => _error = 'Add a name, an address, or both.');
      return;
    }
    final picked = _picked != null && _picked!['address'] == address ? _picked : null;
    final link = _link.text.trim();
    final wantChannel = _alsoOnline ? 'hybrid' : 'in_person';

    final location = <String, dynamic>{
      'name': name.isEmpty ? address : name,
      if (address.isNotEmpty) 'address': address,
      if (picked != null) 'lat': picked['lat'],
      if (picked != null) 'lon': picked['lon'],
    };

    Navigator.of(context).pop(FactEdit(
      details: {
        'location': location,
        // Only when it changes: an event that never said keeps saying nothing
        // (an unsaid channel already reads as in person).
        if (wantChannel != _channel && !(wantChannel == 'in_person' && _channel.isEmpty)) 'channel': wantChannel,
        if (_alsoOnline && link.isNotEmpty) 'join_url': link,
      },
      // The street taken back: the place stays a name.
      clear: [if (address.isEmpty && _hadAddress.isNotEmpty) 'address'],
      placeVote: _hadVote ? false : null,
      placeHow: picked != null ? '${picked['how']}' : 'typed',
      savePlace: _saveToMine
          ? {
              'name': name.isEmpty ? address : name,
              if (address.isNotEmpty) 'address': address,
              if (picked != null) 'lat': picked['lat'],
              if (picked != null) 'lon': picked['lon'],
            }
          : null,
    ));
  }

  void _saveOnline({bool createCall = false}) {
    final link = _link.text.trim();
    Navigator.of(context).pop(FactEdit(
      createCall: createCall,
      details: {
        'channel': 'virtual',
        if (!createCall && link.isNotEmpty) 'join_url': link,
      },
      // AN ONLINE EVENT SHOWS NO PHYSICAL PLACE (owner): a place left on the
      // row would still be announced, geocoded and put in the calendar.
      clear: [if (_hadName.isNotEmpty || _hadAddress.isNotEmpty) 'location'],
      placeVote: _hadVote ? false : null,
    ));
  }

  void _saveVote() {
    Navigator.of(context).pop(FactEdit(
      placeVote: true,
      details: {if (_channel == 'virtual') 'channel': 'in_person'},
    ));
  }

  void _save() => switch (_mode) {
        'online' => _saveOnline(),
        'vote' => _saveVote(),
        _ => _savePlace(),
      };

  // ── drawing ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 10,
          bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(color: context.house.circle, borderRadius: BorderRadius.circular(999)),
                ),
              ),
              const SizedBox(height: 16),
              Text('Where', style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: context.house.text)),
              const SizedBox(height: 12),
              // The kind first: it decides which questions follow.
              _kinds(context),
              const SizedBox(height: 16),
              ...switch (_mode) {
                'online' => _onlineBody(),
                'vote' => [
                    Text(
                      'Everyone suggests places and votes, and you lock one in.',
                      style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted),
                    ),
                  ],
                _ => _placeBody(),
              },
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(fontSize: MimiType.rowLine, color: context.house.danger)),
              ],
              const SizedBox(height: 18),
              FilledButton(onPressed: _save, child: const Text('Save')),
            ],
          ),
        ),
      ),
    );
  }

  static const _kindOptions = [
    ('place', 'A place', Icons.place_outlined),
    ('online', 'Online', Icons.videocam_outlined),
    ('vote', 'The group picks', Icons.how_to_vote_outlined),
  ];

  void _pickKind(String id) => setState(() {
        _mode = id;
        _error = null;
      });

  /// Chips at ordinary text; FULL-WIDTH ROWS at large text. A chip holds one
  /// line and does not grow taller, so at 3.1x "The group picks" was either
  /// cut to "The group pick…" or wrapped over the heading under it (the
  /// render, Sep 26 2026).
  Widget _kinds(BuildContext context) {
    final big = MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.6;
    if (!big) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (id, label, icon) in _kindOptions)
            ChoiceChip(
              avatar: Icon(icon, size: 15),
              showCheckmark: false,
              label: Text(label, style: const TextStyle(fontSize: MimiType.rowLine)),
              selected: _mode == id,
              onSelected: (_) => _pickKind(id),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (id, label, icon) in _kindOptions)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Semantics(
              selected: _mode == id,
              button: true,
              child: Material(
                color: _mode == id ? context.house.soft : Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: context.house.hairline),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _pickKind(id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        Icon(icon, size: 18, color: context.house.text),
                        const SizedBox(width: 10),
                        Expanded(child: Text(label, style: TextStyle(fontSize: MimiType.body, color: context.house.text))),
                        if (_mode == id) Icon(Icons.check, size: 18, color: context.house.text),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<Widget> _placeBody() {
    final p = widget.places;
    return [
      // YOUR PLACES, FIRST: one tap and the event has the name, the street,
      // the pin and how to get in.
      if (p != null)
        ListenableBuilder(
          listenable: p,
          builder: (context, _) {
            final saved = [for (final s in p.places) if (s['id'] is int) s];
            if (saved.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('YOUR PLACES', style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: context.house.muted)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in saved)
                        ActionChip(
                          key: ValueKey('saved-place-${s['id']}'),
                          avatar: Icon(Icons.bookmark_outline, size: 15, color: context.house.text),
                          label: Text('${s['name']}', style: const TextStyle(fontSize: MimiType.rowLine)),
                          tooltip: '${s['address'] ?? ''}'.isEmpty ? null : '${s['address']}',
                          onPressed: () => _useSaved(s),
                        ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      TextField(
        key: const ValueKey('where-name'),
        controller: _name,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: 'Name',
          hintText: "University Center, Sam's place…",
          helperText: 'What guests call it.',
          helperMaxLines: 3,
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
      const SizedBox(height: 12),
      AddressSearchField(
        key: const ValueKey('where-address'),
        controller: _address,
        search: widget.search,
        recent: widget.places?.recentPlaces ?? const [],
        helperText: 'Optional – with it, guests get a map and directions.',
        onPicked: (result, how) => setState(() {
          _picked = {...result, 'how': how, 'address': _address.text.trim()};
          if (_name.text.trim().isEmpty) {
            final n = '${result['name'] ?? ''}'.trim();
            if (n.isNotEmpty && n != _address.text.trim()) _name.text = n;
          }
        }),
      ),
      const SizedBox(height: 8),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        dense: true,
        value: _alsoOnline,
        onChanged: (v) => setState(() => _alsoOnline = v),
        title: const Text('Also online', style: TextStyle(fontSize: MimiType.body)),
        subtitle: const Text('People can join from anywhere too.', style: TextStyle(fontSize: MimiType.caption)),
      ),
      if (_alsoOnline)
        TextField(
          controller: _link,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Link',
            hintText: 'https://…',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      if (p != null)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          value: _saveToMine,
          onChanged: (v) => setState(() => _saveToMine = v == true),
          title: const Text('Save to my places', style: TextStyle(fontSize: MimiType.body)),
        ),
    ];
  }

  List<Widget> _onlineBody() {
    final zoom = '${widget.fact['zoom'] ?? ''}';
    return [
      // CALLS-PLAN §3.2: Zoom first, with its reason in one line.
      if (zoom == 'create') ...[
        OutlinedButton.icon(
          onPressed: () => _saveOnline(createCall: true),
          icon: const Icon(Icons.videocam_outlined, size: 18),
          label: const Text('Create the Zoom meeting'),
        ),
        const SizedBox(height: 4),
        Text(
          'Mimi makes it on your Zoom and keeps it in step. Recordings land in Memories. Or paste any link:',
          style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
        ),
        const SizedBox(height: 10),
      ] else if (zoom == 'connect') ...[
        Text(
          'Connect Zoom in Profile settings and Mimi makes the meeting for you. Or paste any link:',
          style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
        ),
        const SizedBox(height: 10),
      ],
      TextField(
        key: const ValueKey('where-link'),
        controller: _link,
        keyboardType: TextInputType.url,
        decoration: const InputDecoration(
          labelText: 'Link',
          hintText: 'https://…',
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
    ];
  }
}

/// AN ADDRESS FIELD THAT SEARCHES (owner, Sep 26 2026) – the Where editor,
/// Settings and Profile settings' place form. Typing shows the host's recent
/// streets that match first, then real places from the search; tapping one
/// puts its full address in the field and hands its pin to [onPicked]. Typing
/// without picking is fine: the street is looked up when it is saved.
class AddressSearchField extends StatefulWidget {
  const AddressSearchField({
    super.key,
    required this.controller,
    required this.onPicked,
    this.search,
    this.recent = const [],
    this.enabled = true,
    this.label = 'Address',
    this.helperText,
  });

  final TextEditingController controller;

  /// A suggestion was tapped: the result (`{name, address, formatted, lat,
  /// lon}`) and how it was found – `recent` or `search`.
  final void Function(Map<String, dynamic> result, String how) onPicked;

  /// Null: no search behind the field (it is still a field).
  final PlaceSearch? search;

  /// The host's recent streets, offered first.
  final List<Map<String, dynamic>> recent;

  final bool enabled;
  final String label;
  final String? helperText;

  @override
  State<AddressSearchField> createState() => _AddressSearchFieldState();
}

class _AddressSearchFieldState extends State<AddressSearchField> {
  final _focus = FocusNode();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = const [];
  bool _searching = false;
  int _asked = 0;

  /// What the field read when the host last picked – a pick is not a new
  /// query, so it does not search again for its own address.
  String? _pickedText;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String text) {
    _debounce?.cancel();
    final q = text.trim();
    if (q == _pickedText) return;
    _pickedText = null;
    if (widget.search == null || q.length < 3) {
      setState(() {
        _results = const [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final ask = ++_asked;
      final found = await widget.search!(q);
      if (!mounted || ask != _asked) return;
      setState(() {
        _searching = false;
        // A failed lookup keeps what the field already showed.
        if (found != null) _results = found;
      });
    });
  }

  String _full(Map<String, dynamic> r) {
    final formatted = '${r['formatted'] ?? ''}'.trim();
    if (formatted.isNotEmpty) return formatted;
    final address = '${r['address'] ?? ''}'.trim();
    return address.isNotEmpty ? address : '${r['name'] ?? ''}'.trim();
  }

  void _pick(Map<String, dynamic> r, String how) {
    final full = _full(r);
    widget.controller.text = full;
    widget.controller.selection = TextSelection.collapsed(offset: full.length);
    _pickedText = full;
    setState(() => _results = const []);
    _focus.unfocus();
    widget.onPicked(r, how);
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.controller.text.trim().toLowerCase();
    final showing = _focus.hasFocus && widget.controller.text.trim() != _pickedText;
    final recent = !showing
        ? const <Map<String, dynamic>>[]
        : [
            for (final r in widget.recent)
              if (q.isEmpty || '${r['address']} ${r['name']}'.toLowerCase().contains(q)) r,
          ].take(3).toList();
    final found = showing ? _results : const <Map<String, dynamic>>[];

    Widget row(Map<String, dynamic> r, String how) {
      final title = '${r['name'] ?? ''}';
      final sub = how == 'recent' ? '${r['address'] ?? ''}' : '${r['address'] ?? r['formatted'] ?? ''}';
      return InkWell(
        key: ValueKey('address-$how-${_full(r)}'),
        onTap: () => _pick(r, how),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(how == 'recent' ? Icons.history : Icons.place_outlined, size: 18, color: context.house.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: context.house.text)),
                    if (sub.trim().isNotEmpty && sub.trim() != title.trim())
                      Text(sub, style: TextStyle(fontSize: MimiType.caption, color: context.house.muted)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: widget.controller,
          focusNode: _focus,
          enabled: widget.enabled,
          onChanged: _changed,
          keyboardType: TextInputType.streetAddress,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.search == null ? 'The street' : 'Search for the street or the place',
            helperText: widget.helperText,
            // Room for the whole line at large text (the 3.1x render cut it).
            helperMaxLines: 4,
            border: const OutlineInputBorder(),
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 18),
            suffixIcon: _searching
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : null,
          ),
        ),
        if (recent.isNotEmpty || found.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: context.house.hairline),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final r in recent) row(r, 'recent'),
                for (final r in found.take(5)) row(r, 'search'),
              ],
            ),
          ),
      ],
    );
  }
}
