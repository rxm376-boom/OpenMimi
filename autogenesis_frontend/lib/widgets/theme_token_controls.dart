import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/funnel_client.dart';
import 'brand_kit.dart';
import 'font_picker.dart';
import 'wheel_color_picker.dart';
import 'mimi_ui.dart';

/// THE THEME TOKEN ROWS — accent, second accent, font, headings, body text,
/// surface, style, corners, density, mode.
///
/// ONE IMPLEMENTATION, two surfaces (2026-09-13). Edit mode's theme sheet drew
/// these inline; the wait screen now restyles an event too, and two surfaces
/// that edit the same tokens must not each own their own idea of the choices.
/// So the rows live here and each surface decides what a tap DOES: edit mode
/// stages a draft (`draftTheme`), the wait screen declares the host's theme
/// (`setBuildTheme`).
///
/// The values are the closed sets `ThemeTokenValidator` accepts server-side.
/// A value outside them would be dropped there, so it is never offered here.
class ThemeTokenControls extends StatelessWidget {
  const ThemeTokenControls({
    super.key,
    required this.theme,
    required this.onChange,
    this.rows = allRows,
    this.brandColours = const [],
    this.door = 'edit_mode',
    this.buildId,
    this.coverTone,
    this.eventName,
    this.bodySample,
  });

  /// WALK-LOG Journey 29: the font picker previews each heading face on the
  /// event's own name ("Brasa – Opening Night"), never a stock line. null
  /// (not an event) keeps the stock line.
  final String? eventName;

  /// The body faces preview on a line of the event's own words (walk,
  /// Journey 35: a race previewed a potluck's line). null keeps a neutral one.
  final String? bodySample;

  /// COVER-PLAN §3 – the event's cover is a "light" or "dark" picture, and a
  /// host who has not chosen Light or Dark gets the page its picture suits.
  /// The MODE row then leads with "Match the cover", lit until the host taps
  /// a mode of their own; tapping it hands the choice back. null (no cover,
  /// not read yet, or not an event) leaves the row as it was.
  final String? coverTone;

  /// The theme the event wears now (a tapped value lights from this).
  final Map<String, dynamic> theme;

  /// One partial theme per tap — just the key that changed.
  final void Function(Map<String, dynamic> partial) onChange;

  /// Which rows to draw, in order.
  final List<String> rows;

  /// BRAND (owner, Sep 22 2026): the host's brand colours (`#RRGGBB`, main
  /// first) — one tap puts them on. Empty for a host who has none, and the
  /// chip is simply not there.
  final List<String> brandColours;

  /// Where these controls are drawn (edit_mode | wait | public_page), for the
  /// colour doors' telemetry.
  final String door;
  final int? buildId;

  static const allRows = [
    'accent',
    'accent2',
    'font',
    // THE PAGE'S TWO FONTS (LLM-CALLS-PLAN E, owner Sep 26 2026): each
    // overrides its half of the font above, so the headings can take a
    // themed face while the body stays readable. Choosing a font above
    // clears both (the server's rule: the whole-page font means the whole
    // page).
    'heading_font',
    'body_font',
    'surface',
    'style',
    'radius',
    'density',
    'mode',
  ];

  static const accentSwatches = [
    '#4F46E5',
    '#0EA5E9',
    '#0891B2',
    '#16A34A',
    '#84CC16',
    '#F59E0B',
    '#EA580C',
    '#DC2626',
    '#E11D48',
    '#EC4899',
    '#8B5CF6',
    '#6D28D9',
    '#B45309',
    '#0D9488',
    '#1E3A8A',
    '#18181B',
  ];

  static const _labels = {
    'accent': 'ACCENT',
    'accent2': 'SECOND ACCENT',
    'font': 'FONT',
    'heading_font': 'HEADINGS',
    'body_font': 'BODY TEXT',
    'surface': 'SURFACE',
    'style': 'STYLE',
    'radius': 'CORNERS',
    'density': 'DENSITY',
    'mode': 'MODE',
  };

  static const _choices = {
    'font': [
      'geometric',
      'editorial',
      'refined',
      'technical',
      'humanist',
      'bold',
      'elegant',
      'playful',
      'classic',
      'mono',
    ],
    'surface': ['paper', 'slate', 'warm', 'ink'],
    'style': ['clean', 'soft', 'minimal', 'premium', 'brutalist', 'terminal'],
    'radius': ['sharp', 'rounded', 'soft', 'pill'],
    'density': ['compact', 'comfortable', 'spacious'],
    'mode': ['light', 'dark', 'auto'],
  };

  static Color? hexColor(dynamic v) {
    if (v is! String) return null;
    final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(v.trim());
    if (m == null) return null;
    return Color(int.parse(m.group(1)!, radix: 16) | 0xFF000000);
  }

  String _cur(String k) => '${theme[k] ?? ''}';

  /// A theme font that is a real family rather than one of the ten pairings.
  static bool _isCustomFont(String v) =>
      v.isNotEmpty && !(_choices['font'] ?? const []).contains(v.toLowerCase());

  /// The chip's own face, or the plain one if that family will not load. A
  /// picker chip that throws would take the whole theme sheet with it.
  static TextStyle? _safeFace(String family) {
    try {
      return GoogleFonts.getFont(family);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final row in rows) ...[
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 6),
            child: Text(
              _labels[row] ?? row.toUpperCase(),
              style: TextStyle(
                fontSize: MimiType.caption,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          // THE COLOUR DOORS sit over the first colour row: the host's own
          // brand in one tap, and any picture's colours. Both write accent
          // AND accent2 in one partial, so the event repaints once.
          if (row == 'accent') _colourDoors(context),
          if (row == 'accent' || row == 'accent2')
            _swatchRow(context, row)
          else
            Wrap(
              children: [
                if (row == 'mode' && coverTone != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ChoiceChip(
                      label: Text(coverTone == 'dark' ? 'Match the cover (dark)' : 'Match the cover (light)'),
                      selected: _cur('mode_by') != 'host',
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => onChange({'mode_by': ''}),
                    ),
                  ),
                for (final v in _choices[row] ?? const <String>[])
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ChoiceChip(
                      label: Text(v),
                      // With a cover to match, a mode is lit only once the
                      // host chose it – the look's own mode is not in force.
                      selected: _cur(row) == v && (row != 'mode' || coverTone == null || _cur('mode_by') == 'host'),
                      visualDensity: VisualDensity.compact,
                      // The host's own Light / Dark / Auto outranks the cover
                      // (COVER-PLAN §3), so the tap says it was theirs.
                      onSelected: (_) => onChange(row == 'mode' ? {row: v, 'mode_by': 'host'} : {row: v}),
                    ),
                  ),
                // FONT IS THE ONE OPEN ROW (owner, Sep 20 2026). The ten above
                // are PAIRINGS — a display face and a matching body face — and
                // they stay, because a single family cannot say that. But they
                // are no longer the whole set: the server takes any family on
                // `theme.font`, so a host who wants Pacifico can have it, and
                // a chip row that stopped at ten would be the only thing still
                // saying otherwise.
                //
                // A custom face shows as its own selected chip, IN the face,
                // so the row reads as "one of eleven" rather than as ten and a
                // mystery.
                if (row == 'heading_font' || row == 'body_font') ...[
                  if (_cur(row).isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6, bottom: 6),
                      child: ChoiceChip(
                        label: Text(_cur(row), style: _safeFace(_cur(row))),
                        selected: true,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {},
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ActionChip(
                      avatar: const Icon(Icons.text_fields, size: 15),
                      label: Text(_cur(row).isEmpty ? 'Choose…' : 'Change…'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () async {
                        final picked = await showFontPicker(
                          context,
                          current: _cur(row),
                          sample: row == 'heading_font' ? ((eventName ?? '').trim().isNotEmpty ? eventName!.trim() : 'The big night') : ((bodySample ?? '').trim().isNotEmpty ? bodySample!.trim() : 'Everything you need to know, all in one place.'),
                          clearLabel: row == 'heading_font' ? "page font's headings" : "page font's body text",
                        );
                        // '' clears it back to the font row's own half.
                        if (picked != null) onChange({row: picked});
                      },
                    ),
                  ),
                ],
                if (row == 'font') ...[
                  if (_isCustomFont(_cur(row)))
                    Padding(
                      padding: const EdgeInsets.only(right: 6, bottom: 6),
                      child: ChoiceChip(
                        label: Text(_cur(row), style: _safeFace(_cur(row))),
                        selected: true,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {},
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ActionChip(
                      avatar: const Icon(Icons.text_fields, size: 15),
                      label: const Text('Any font…'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () async {
                        final picked = await showFontPicker(
                          context,
                          current: _isCustomFont(_cur(row)) ? _cur(row) : '',
                          clearLabel: 'theme font',
                        );
                        // '' means "back to the pairing", and the pairing row
                        // above is where that choice lives — so a clear here
                        // restores the default rather than leaving the page
                        // with no font at all.
                        if (picked != null) {
                          onChange({row: picked.isEmpty ? 'geometric' : picked});
                        }
                      },
                    ),
                  ),
                ],
              ],
            ),
        ],
      ],
    );
  }

  Widget _colourDoors(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final wearing = brandColours.isNotEmpty &&
        _cur('accent').toUpperCase() == brandColours.first.toUpperCase() &&
        (brandColours.length < 2 ||
            _cur('accent2').toUpperCase() == brandColours[1].toUpperCase());
    return Wrap(
      children: [
        if (brandColours.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 6, bottom: 8),
            child: ChoiceChip(
              // Both colours in the chip's one avatar slot: two overlapping
              // dots, the main one in front.
              avatar: ExcludeSemantics(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: Stack(
                    children: [
                      for (final (i, hex) in brandColours.take(2).toList().reversed.indexed)
                        Positioned(
                          left: brandColours.length > 1 && i == 0 ? 6 : 0,
                          top: brandColours.length > 1 && i == 0 ? 6 : 3,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: hexColor(hex),
                              shape: BoxShape.circle,
                              border: Border.all(color: cs.surface, width: 1),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              label: const Text('Your brand'),
              selected: wearing,
              visualDensity: VisualDensity.compact,
              onSelected: (_) {
                onChange(brandThemePartial(brandColours));
                FunnelClient.instance.track(
                  'brand_colors_worn',
                  buildId: buildId,
                  props: {'door': door},
                );
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(right: 6, bottom: 8),
          child: ActionChip(
            avatar: const Icon(Icons.image_outlined, size: 15),
            label: const Text('From a picture…'),
            visualDensity: VisualDensity.compact,
            onPressed: () => coloursFromPictureFlow(
              context,
              onChange: onChange,
              door: door,
              buildId: buildId,
              current: [
                if (_cur('accent').isNotEmpty) _cur('accent'),
                if (_cur('accent2').isNotEmpty) _cur('accent2'),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _swatchRow(BuildContext context, String key) {
    final cs = Theme.of(context).colorScheme;
    final current = _cur(key).toUpperCase();

    return Wrap(
      children: [
        for (final hex in accentSwatches)
          Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 8),
            child: InkWell(
              onTap: () => onChange({key: hex}),
              borderRadius: BorderRadius.circular(999),
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: hexColor(hex),
                  border: Border.all(
                    color: current == hex ? cs.onSurface : cs.outlineVariant,
                    width: current == hex ? 2.5 : 1,
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(right: 8, bottom: 8),
          child: Tooltip(
            message: 'Any color',
            child: InkWell(
              onTap: () async {
                final picked = await showWheelColorPicker(
                  context,
                  initial: hexColor(_cur(key)) ?? cs.primary,
                );
                if (picked != null) {
                  onChange({
                    key:
                        '#${(picked.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
                  });
                }
              },
              borderRadius: BorderRadius.circular(999),
              child: Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: SweepGradient(
                    colors: [
                      Color(0xFFEF4444),
                      Color(0xFFF59E0B),
                      Color(0xFF22C55E),
                      Color(0xFF06B6D4),
                      Color(0xFF3B82F6),
                      Color(0xFFA855F7),
                      Color(0xFFEF4444),
                    ],
                  ),
                ),
                child: const Icon(Icons.colorize, size: 14, color: Colors.white),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
