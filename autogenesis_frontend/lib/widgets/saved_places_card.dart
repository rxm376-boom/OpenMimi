// "YOUR PLACES" IN PROFILE SETTINGS (owner, Sep 26 2026).
//
// The places a host runs events at, managed away from any event: each with a
// name, the street (a field that searches) and how to get in – the wifi, the
// gate code, where to park – the note a restaurant or a campus coordinator
// retypes on every event otherwise. One of them may be the place new events
// start with: the switch under each ("Start events with this address"), off
// until the host turns it on, one at a time.
//
// The house colours: this is the account, not an event.

import 'package:flutter/material.dart';

import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'where_editor.dart' show AddressSearchField;
import 'house_palette.dart';
import '../services/host_scope.dart';

class SavedPlacesCard extends StatefulWidget {
  const SavedPlacesCard({super.key, required this.places, this.showHeading = true});

  final HostScope places;

  /// False on its own page in Profile settings, whose title names it.
  final bool showHeading;

  @override
  State<SavedPlacesCard> createState() => _SavedPlacesCardState();
}

class _SavedPlacesCardState extends State<SavedPlacesCard> {
  int? _busy;
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    widget.places.listPlaces();
  }

  Future<void> _run(int? id, Future<String?> Function() call) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = id);
    try {
      final err = await call();
      if (err != null) messenger?.showSnackBarCapped(SnackBar(content: Text(err)));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _add() async {
    setState(() => _adding = true);
    try {
      final form = await showPlaceForm(context, places: widget.places);
      if (form == null || !mounted) return;
      await _run(null, () => widget.places.savePlace(form));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _edit(Map<String, dynamic> place) async {
    final id = place['id'];
    if (id is! int) return;
    final form = await showPlaceForm(context, places: widget.places, place: place);
    if (form == null || !mounted) return;
    await _run(id, () => widget.places.updatePlace(id, form));
  }

  Future<void> _delete(Map<String, dynamic> place) async {
    final id = place['id'];
    if (id is! int) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete “${place['name']}”?'),
        content: const Text(
          'It comes off Your places. Events already there keep their address.',
          style: TextStyle(fontSize: MimiType.body, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: eventPanelDangerStyle(),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(id, () => widget.places.deletePlace(id));
  }

  Widget _row(Map<String, dynamic> place) {
    final id = place['id'] as int;
    final name = '${place['name'] ?? ''}';
    final address = '${place['address'] ?? ''}'.trim();
    final note = '${place['arrival_note'] ?? ''}'.trim();
    final starts = place['starts_events'] == true;
    final busy = _busy != null;

    return Padding(
      key: ValueKey('profile-place-$id'),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: MimiIconDot(Icons.place_outlined, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: context.house.text)),
                    Text(
                      address.isEmpty ? 'No address – a name only' : address,
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                    if (note.isNotEmpty)
                      Text(
                        'Getting in: $note',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                      ),
                  ],
                ),
              ),
              // Icons beside the name: they hold their size at any text size.
              IconButton(
                tooltip: 'Edit $name',
                onPressed: busy ? null : () => _edit(place),
                icon: Icon(Icons.edit_outlined, size: 20, color: context.house.body),
              ),
              IconButton(
                tooltip: 'Delete $name',
                onPressed: busy ? null : () => _delete(place),
                icon: Icon(Icons.delete_outline, size: 20, color: context.house.danger),
              ),
            ],
          ),
          // Under the words, indented to them, so its label wraps in its own
          // width at a large text size.
          Padding(
            padding: const EdgeInsets.only(left: 42, top: 2),
            child: MergeSemantics(
              child: Row(
                children: [
                  MimiToggle(
                    value: starts,
                    onChanged: busy ? null : (on) => _run(id, () => widget.places.setPlaceStartsEvents(on ? id : null)),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text('Start events with this address', style: TextStyle(fontSize: MimiType.body, color: context.house.text)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.places,
      builder: (context, _) {
        final places = [for (final p in widget.places.places) if (p['id'] is int) p];
        return MimiCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.showHeading) ...[
                      const MimiHeading('Your places'),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      places.isEmpty
                          ? 'Save the places you run events at – then pick one on any event in a tap.'
                          : 'Pick one in Where on any event you run. Name one in your sentence and Mimi uses it.',
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ],
                ),
              ),
              for (final place in places) ...[
                Divider(height: 1, thickness: 1, color: context.house.hairline),
                _row(place),
              ],
              Divider(height: 1, thickness: 1, color: context.house.hairline),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: MimiPill(
                    key: const ValueKey('add-place'),
                    label: 'Add a place',
                    icon: Icons.add,
                    onPressed: _adding || _busy != null ? null : _add,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The place form – add, or edit [place]. Returns `{name, address, lat?,
/// lon?, arrival_note}`, or null when the host backed out.
Future<Map<String, dynamic>?> showPlaceForm(
  BuildContext context, {
  required HostScope places,
  Map<String, dynamic>? place,
}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.house.card,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => _PlaceForm(places: places, place: place),
  );
}

class _PlaceForm extends StatefulWidget {
  const _PlaceForm({required this.places, this.place});

  final HostScope places;
  final Map<String, dynamic>? place;

  @override
  State<_PlaceForm> createState() => _PlaceFormState();
}

class _PlaceFormState extends State<_PlaceForm> {
  late final _name = TextEditingController(text: '${widget.place?['name'] ?? ''}');
  late final _address = TextEditingController(text: '${widget.place?['address'] ?? ''}');
  late final _note = TextEditingController(text: '${widget.place?['arrival_note'] ?? ''}');

  /// The pin: the place's own while its street is unchanged, or a picked one.
  late Map<String, dynamic>? _pin = widget.place != null && widget.place!['lat'] is num
      ? {'lat': widget.place!['lat'], 'lon': widget.place!['lon'], 'address': _address.text.trim()}
      : null;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give it a name – what you and your guests call it.');
      return;
    }
    final address = _address.text.trim();
    final pin = _pin != null && _pin!['address'] == address ? _pin : null;
    Navigator.of(context).pop({
      'name': name,
      'address': address,
      if (pin != null) 'lat': pin['lat'],
      if (pin != null) 'lon': pin['lon'],
      'arrival_note': _note.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 16, bottom: MediaQuery.of(context).viewInsets.bottom + 18),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.place == null ? 'Add a place' : 'Edit the place',
                style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: context.house.text),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('place-form-name'),
                controller: _name,
                autofocus: widget.place == null,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'The Rail, Studio B, University Center…',
                  helperText: 'Say it in a sentence and Mimi puts this place on the event.',
                  helperMaxLines: 2,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              AddressSearchField(
                key: const ValueKey('place-form-address'),
                controller: _address,
                label: 'Address (optional)',
                search: widget.places.searchPlaces,
                recent: widget.places.recentPlaces,
                onPicked: (r, how) => setState(() {
                  _pin = {'lat': r['lat'], 'lon': r['lon'], 'address': _address.text.trim()};
                  final n = '${r['name'] ?? ''}'.trim();
                  if (_name.text.trim().isEmpty && n.isNotEmpty && n != _address.text.trim()) _name.text = n;
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('place-form-note'),
                controller: _note,
                maxLines: 3,
                minLines: 2,
                maxLength: 400,
                decoration: const InputDecoration(
                  labelText: 'Getting in (optional)',
                  hintText: 'Wifi password, gate code, which door, where to park…',
                  helperText: 'Guests see it once they can see the address, and no earlier.',
                  helperMaxLines: 2,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(_error!, style: TextStyle(fontSize: MimiType.rowLine, color: context.house.danger)),
              ],
              const SizedBox(height: 14),
              MimiPrimaryButton(label: 'Save', onPressed: _save),
            ],
          ),
        ),
      ),
    );
  }
}
