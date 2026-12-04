// lib/widgets/make_it_yours/panel_look.dart
//
// THE LOOK PAGE of Make it yours (ONE-PANEL-PLAN §2).
//
// Two surfaces answered "what does this event look like": Make it yours'
// look strip (Mimi's picks for the event, the host's saved looks, and the
// artwork's quick swap) and edit mode's Colors & fonts sheet, which had all
// of that and far more – every ready look, the artwork with "make new
// artwork", both accents with any colour, the host's brand and a picture's
// colours, the page's fonts, surface, style, corners, density, light or
// dark, the background photo and how much of it shows, whether the artwork
// moves, and resetting colours set on single blocks. This page is that sheet,
// whole, with the one thing Make it yours did better: MIMI'S PICKS FOR THIS
// EVENT LEAD THE STRIP (`list_vibes`' `suggested`, the look it wears first),
// then every other look.
//
// Every tap here stages into the draft (the panel is an edit session) and
// shows on the event beside the panel at once; guests see it once the host
// saves. Headings are the house section titles (never small grey capitals).

import 'package:flutter/material.dart';

import '../../renderer/decor.dart' show kEventEmoji;
import '../../renderer/design_tokens.dart';
import '../../services/build_channel_service.dart';
import '../../services/funnel_client.dart';
import '../../services/user_channel_service.dart';
import '../../snackbar_ext.dart';
import '../artwork_section.dart';
import '../event_panel.dart';
import '../saved_looks.dart';
import '../theme_token_controls.dart';
import '../vibe_tile.dart';
import '../mimi_ui.dart';
import '../page_artwork.dart';
import '../picture_tone.dart' show readAccents;
import 'panel_background.dart';
import '../house_palette.dart';

/// The emoji an Emoji effect can rain (MEDIA-AUDIT U5): the occasions people
/// throw most, one tap each.
// The event's one emoji set (DECORATE-PLAN §6): the page's stickers pick from it too.
const _kEffectEmoji = kEventEmoji;

/// THEME, SPLIT IN TWO (owner, Sep 29 2026). The looks – the most common
/// change, one tap – stand on Make it yours' Design side itself; the rest of
/// this page (artwork, colours and fonts, background, effect) opens from the
/// one row under them, "Colours, fonts and artwork".
enum PanelLookPart {
  /// The strip of looks and Save this look.
  looks,

  /// Everything under the looks.
  rest,
}

class PanelLook extends StatefulWidget {
  const PanelLook({
    super.key,
    required this.svc,
    required this.mergedState,
    required this.onPickPhoto,
    this.looks,
    this.brandColours = const [],
    this.part,
  });

  final BuildChannelService svc;

  /// The page's merged state, so every tile draws the event's real first
  /// screen in that look.
  final Map<String, dynamic> mergedState;

  /// The event screen's own picker, for the artwork and the background.
  final Future<String?> Function() onPickPhoto;

  /// The account channel, for the host's SAVED LOOKS (each host their own –
  /// UX-AUDIT-12). Null leaves them out.
  final UserChannelService? looks;

  /// The OWNER's brand colours (a co-host's are not this event's).
  final List<String> brandColours;

  /// One half of the page; null draws it whole.
  final PanelLookPart? part;

  @override
  State<PanelLook> createState() => _PanelLookState();
}

class _PanelLookState extends State<PanelLook> {
  late final Future<List<Map<String, dynamic>>> _vibes = widget.svc.listVibes();

  // FROM YOUR PHOTO (Journey 17: every look threw the cover's mood away):
  // the cover's own two colours, read once per picture from the download the
  // page already made (`readAccents`).
  Future<({String accent, String accent2})?>? _photoAccents;
  String? _accentsFor;

  Future<({String accent, String accent2})?>? _accentsOf(String? cover) {
    if (cover == null || cover.isEmpty) return null;
    if (cover != _accentsFor) {
      _accentsFor = cover;
      _photoAccents = readAccents(NetworkImage(cover));
    }
    return _photoAccents;
  }

  @override
  void initState() {
    super.initState();
    // Read fresh on every open – saved looks are the account's, and may have
    // been saved on another event since.
    widget.looks?.listLooks();
  }

  Map<String, dynamic> get _theme =>
      widget.svc.ast?['theme'] is Map ? Map<String, dynamic>.from(widget.svc.ast!['theme'] as Map) : <String, dynamic>{};

  Future<void> _applySaved(Map<String, dynamic> look) async {
    final id = lookIdOf(look);
    if (id == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await widget.svc.applyLook(id, door: 'make_it_yours');
    if (r.error != null) messenger?.showSnackBarCapped(SnackBar(content: Text(r.error!)));
  }

  /// A line of the event's OWN words for the body-font picker to preview –
  /// the first sentence-sized text the page keeps (its intro, its pitch). It
  /// previewed "Bring a dish to share…" on a trail race (walk, Journey 35).
  static String? _bodySample(Map<String, dynamic> state) {
    for (final v in state.values) {
      if (v is! String) continue;
      final s = v.trim();
      if (s.length >= 40 && s.length <= 240 && s.contains(' ') && !s.startsWith(r'$') && !s.startsWith('http')) return s;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final panel = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final theme = _theme;
        String cur(String k) => '${theme[k] ?? ''}';
        // The tokens the EVENT is drawn with – from the DRAFTED theme, so an
        // artwork preview shows what the page would actually look like.
        // Light or dark as the event is drawn (COVER-PLAN §3: the host's
        // Mode, else the cover's tone, else the look's).
        final eventTokens = DesignTokens.fromThemeBlock(
          theme,
          eventBrightness(context, theme, widget.svc.build),
        );
        final ast = widget.svc.ast;

        bool presetSelected(Map<String, dynamic> t) =>
            t.entries.every((e) => '${e.value}'.toUpperCase() == cur(e.key).toUpperCase());

        Widget vibeTile(Map<String, dynamic> v) {
          final t = v['theme'] is Map ? Map<String, dynamic>.from(v['theme'] as Map) : <String, dynamic>{};
          if (ast == null) return const SizedBox.shrink();
          return VibeTile(
            id: '${v['id'] ?? ''}',
            // The host's name for the look (`Vibes.name/1`), not its id.
            label: v['name'] is String ? v['name'] as String : null,
            theme: t,
            ast: ast,
            state: widget.mergedState,
            selected: presetSelected(t),
            event: widget.svc.build,
            pageTheme: {...theme, ...t},
            onTap: () {
              widget.svc.draftTheme(t);
              FunnelClient.instance.track('look_picked', buildId: widget.svc.buildId, props: {
                'look': '${v['id'] ?? ''}',
                'for_event': v['for_event'] == true,
                'has_cover': eventCoverImage(widget.svc.build) != null,
              });
            },
          );
        }

        final looksHalf = widget.part != PanelLookPart.rest;
        final restHalf = widget.part != PanelLookPart.looks;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (looksHalf) ...[
            if (widget.part == null) ...[
              Text(
                'Same event, different feel – tap one to try it on. Guests see it once you save.',
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: panel.textMuted),
              ),
              const EventPanelSection('Looks'),
            ],
            FutureBuilder<List<Map<String, dynamic>>>(
              future: _vibes,
              builder: (context, snap) {
                final vibes = snap.data ?? const [];
                if (vibes.isEmpty) {
                  return const SizedBox(
                    height: 60,
                    child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                  );
                }
                // MIMI'S PICKS FIRST (the look it wears leads them), then the
                // rest in the platform's order.
                final picks = widget.svc.vibesSuggested;
                final byId = {for (final v in vibes) '${v['id']}': v};
                final ordered = [
                  for (final id in picks)
                    if (byId[id] != null) byId[id]!,
                  for (final v in vibes)
                    if (!picks.contains('${v['id']}')) v,
                ];
                final presets = [
                  // The cover's colours on everything else the page wears –
                  // first, because it is the look made from the host's own
                  // choice. Only once the picture has colour to give.
                  if (_accentsOf(eventCoverImage(widget.svc.build)) case final accents?)
                    FutureBuilder<({String accent, String accent2})?>(
                      future: accents,
                      builder: (context, snap) {
                        final a = snap.data;
                        if (a == null || ast == null) return const SizedBox.shrink();
                        final t = <String, dynamic>{'accent': a.accent, 'accent2': a.accent2};
                        return VibeTile(
                          key: const ValueKey('look-from-photo'),
                          id: 'from-photo',
                          label: 'From your photo',
                          theme: {...theme, ...t},
                          ast: ast,
                          state: widget.mergedState,
                          selected: presetSelected(t),
                          event: widget.svc.build,
                          pageTheme: {...theme, ...t},
                          onTap: () {
                            widget.svc.draftTheme(t);
                            FunnelClient.instance.track('look_picked', buildId: widget.svc.buildId, props: {
                              'look': 'from_photo',
                              'for_event': true,
                              'has_cover': true,
                            });
                          },
                        );
                      },
                    ),
                  for (final v in ordered) vibeTile(v),
                ];
                final looks = widget.looks;
                if (looks == null || ast == null) {
                  return LookStrip(saved: const [], presets: presets, gap: 8, labelColor: panel.textMuted);
                }
                // SAVED LOOKS first, then the presets; Save this look under the
                // strip is the door (and the only one while there are none).
                return ListenableBuilder(
                  listenable: looks,
                  builder: (context, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LookStrip(
                        saved: savedLookTiles(
                          looks: looks,
                          ast: ast,
                          state: widget.mergedState,
                          selected: (look) => lookMatches(look, theme),
                          onApply: _applySaved,
                          door: 'make_it_yours',
                          buildId: widget.svc.buildId,
                          tokens: panel,
                        ),
                        presets: presets,
                        gap: 8,
                        labelColor: panel.textMuted,
                      ),
                      const SizedBox(height: 10),
                      SaveLookButton(
                        tokens: panel,
                        onPressed: () => saveLookFlow(
                          context,
                          looks: looks,
                          theme: theme,
                          door: 'make_it_yours',
                          buildId: widget.svc.buildId,
                          tokens: panel,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            ],
            if (restHalf) ...[
            // The artwork sits with the looks, not with the token rows: both
            // answer "what does this event look like", and the artwork follows
            // whichever look is chosen above.
            const EventPanelSection('Artwork'),
            ArtworkSection(
              svc: widget.svc,
              tokens: eventTokens,
              onPickPhoto: widget.onPickPhoto,
              offerNewArtwork: true,
              offerPhotoColour: true,
              pageState: widget.mergedState,
            ),
            const EventPanelSection('Colours and fonts'),
            ThemeTokenControls(
              theme: theme,
              onChange: widget.svc.draftTheme,
              brandColours: widget.brandColours,
              door: 'make_it_yours',
              buildId: widget.svc.buildId,
              coverTone: eventCoverTone(widget.svc.build),
              eventName: widget.svc.appTitle,
              bodySample: _bodySample(widget.svc.state),
            ),
            // COVER-PLAN §2: what is behind the page, how much of it shows and
            // how soft it is – its own section (panel_background.dart).
            const EventPanelSection('Background'),
            PanelBackground(svc: widget.svc, onPickPhoto: widget.onPickPhoto),
            // THE EFFECT (owner, Sep 28 2026 – MEDIA-AUDIT U5): what drifts
            // across the page, its own choice. Unset follows the drawing (its
            // figure moves on Bold) – shown as Drawing. "Still" above stops
            // all of it, and so does a device set to reduce motion.
            const EventPanelSection('Effect'),
            Text(
              'Something drifting across the page, behind the words. It stays faint so everything reads.',
              style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: panel.textMuted),
            ),
            const SizedBox(height: 8),
            Wrap(
              children: [
                for (final (value, label) in const [
                  ('artwork', 'Drawing'),
                  ('confetti', 'Confetti'),
                  ('snow', 'Snow'),
                  ('hearts', 'Hearts'),
                  ('emoji', 'Emoji'),
                  ('none', 'None'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ChoiceChip(
                      key: ValueKey('effect-$value'),
                      label: Text(label),
                      selected: (cur('effect').isEmpty ? 'artwork' : cur('effect')) == value,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        widget.svc.draftTheme({
                          'effect': value,
                          if (value == 'emoji' && cur('effect_emoji').isEmpty) 'effect_emoji': _kEffectEmoji.first,
                        });
                        FunnelClient.instance.track('effect_picked', buildId: widget.svc.buildId, props: {'effect': value});
                      },
                    ),
                  ),
              ],
            ),
            // The event's own stickers first – its occasion's and its month's
            // (Journey 21) – then the everyday set; the one it wears always
            // stays in the list.
            if (cur('effect') == 'emoji')
              FutureBuilder<List<({String key, String label, List<String> stickers})>>(
                future: widget.svc.stickerGroups(),
                builder: (context, snap) {
                  final chosen = cur('effect_emoji').isEmpty ? _kEffectEmoji.first : cur('effect_emoji');
                  final served = [for (final g in snap.data ?? const <({String key, String label, List<String> stickers})>[]) ...g.stickers];
                  final base = served.isNotEmpty ? served : _kEffectEmoji;
                  final emoji = [...base, if (!base.contains(chosen)) chosen];
                  return Wrap(
                    children: [
                      for (final e in emoji)
                        Padding(
                          padding: const EdgeInsets.only(right: 6, bottom: 6),
                          child: ChoiceChip(
                            label: Text(e, style: const TextStyle(fontSize: MimiType.section)),
                            selected: chosen == e,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => widget.svc.draftTheme({'effect_emoji': e}),
                          ),
                        ),
                    ],
                  );
                },
              ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: eventPanelLinkStyle(panel, house: context.house),
                onPressed: () => widget.svc.draftClearStyles(),
                icon: const Icon(Icons.format_color_reset, size: 16),
                label: const Text('Reset colours set on single blocks'),
              ),
            ),
            ],
          ],
        );
      },
    );
  }
}
