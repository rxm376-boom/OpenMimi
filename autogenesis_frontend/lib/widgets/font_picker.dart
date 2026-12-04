// PICK A FONT (owner, Sep 20 2026).
//
// The host's door onto the per-text `font` prop, and onto the page's own
// theme.font. It opens from the edit-mode style sheet beside the colour
// picker, which is the shape it is modelled on: every OTHER control in that
// sheet is a chip row over a closed vocabulary, and these two are open values
// that need somewhere to go and look around.
//
// THE RULE THIS FILE EXISTS FOR: a host choosing a font is choosing a LOOK,
// not a word. A list of names set in the UI's own face tells them nothing —
// "Fraunces" and "Cormorant" read identically until you see them. So every row
// renders its own name in its own face, and the sheet is worth the space it
// takes only because of that.
//
// UNLIMITED MEANS UNLIMITED. The curated grid is a starting point, not the
// set: the search finds any Google font. But A REAL ONE (LLM-CALLS-PLAN E,
// Sep 26 2026): a typed name must be a font this app can draw, in the
// loader's own spelling, or the page would store a name that fetches nothing
// and falls back without a word. The server makes the same check
// (`ThemeTokenValidator.family_value/1` → `Autogenesis.Fonts`), against the
// same list – this package's own, which is where the server's comes from.

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../renderer/design_tokens.dart';
import 'text_roles.dart';
import 'mimi_ui.dart';

/// Faces worth putting in front of somebody planning an event, grouped so the
/// grid reads as a shortlist rather than a directory. Deliberately short: a
/// host scrolling 1,800 families picks nothing.
///
/// These are NOT a closed set — see the file header. Anything typed in the
/// field is accepted, and the ten pairing tokens still live in the theme
/// control, which is where a choice about the WHOLE page belongs.
const List<(String, List<String>)> kFontShortlist = [
  ('Clean', ['Inter', 'Sora', 'Lato', 'Work Sans', 'Karla', 'Manrope']),
  ('Serif', ['Fraunces', 'Playfair Display', 'Libre Baskerville', 'Cormorant', 'Lora', 'DM Serif Display']),
  ('Loud', ['Anton', 'Bebas Neue', 'Oswald', 'Archivo Black', 'Righteous', 'Abril Fatface']),
  ('Handwritten', ['Dancing Script', 'Caveat', 'Pacifico', 'Satisfy', 'Shadows Into Light', 'Permanent Marker']),
  ('Playful', ['Fredoka', 'Baloo 2', 'Chewy', 'Lobster', 'Bungee', 'Titan One']),
  ('Technical', ['Space Grotesk', 'JetBrains Mono', 'IBM Plex Mono', 'Roboto Mono', 'Share Tech Mono', 'Chakra Petch']),
];

// TWO SURFACES, ONE SHEET. Edit mode styles one text node and carries the
// event's own DesignTokens; the theme control sets the whole page's font and
// has only a Material ColorScheme. Rather than two pickers that drift, the
// sheet takes the handful of colours it needs from either.
class _Pal {
  const _Pal({
    required this.surface,
    required this.border,
    required this.text,
    required this.textStrong,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
  });

  factory _Pal.of(DesignTokens? tok, ColorScheme cs) => tok == null
      ? _Pal(
          surface: cs.surface,
          border: cs.outlineVariant,
          text: cs.onSurface,
          textStrong: cs.onSurface,
          textMuted: cs.onSurfaceVariant,
          textFaint: cs.outline,
          accent: cs.primary,
        )
      : _Pal(
          surface: tok.surface,
          border: tok.border,
          text: tok.text,
          textStrong: tok.textStrong,
          textMuted: tok.textMuted,
          textFaint: tok.textFaint,
          accent: tok.accent,
        );

  final Color surface, border, text, textStrong, textMuted, textFaint, accent;
}

String _fontKey(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

/// The real family a typed name is – in the loader's own spelling – or null
/// when there is no Google font by that name.
String? realFontFamily(String typed) {
  final k = _fontKey(typed.trim());
  if (k.isEmpty) return null;
  for (final f in GoogleFonts.asMap().keys) {
    if (_fontKey(f) == k) return f;
  }
  return null;
}

/// Google fonts whose name contains `query`, beyond the shortlist, a few.
List<String> _moreFonts(String query, {int limit = 12}) {
  final q = _fontKey(query.trim());
  if (q.length < 2) return const [];
  final listed = {for (final (_, fams) in kFontShortlist) ...fams.map(_fontKey)};
  return [
    for (final f in GoogleFonts.asMap().keys)
      if (_fontKey(f).contains(q) && !listed.contains(_fontKey(f))) f,
  ].take(limit).toList();
}

/// Show the picker. Returns the chosen family, `''` to clear back to the
/// page's own font, or null if the host backed out without choosing.
///
/// `clearLabel` is what "no font of my own" means on the calling surface: a
/// text node falls back to the PAGE's font, the page itself falls back to the
/// theme's pairing — the same tap, two true sentences.
Future<String?> showFontPicker(
  BuildContext context, {
  DesignTokens? tok,
  String current = '',
  // What the host is styling, so the preview reads like the thing itself.
  String sample = 'The quick brown fox',
  String clearLabel = "page's font",
}) {
  final pal = _Pal.of(tok, Theme.of(context).colorScheme);

  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: pal.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => _FontPicker(
      pal: pal,
      current: current,
      sample: sample,
      clearLabel: clearLabel,
    ),
  );
}

class _FontPicker extends StatefulWidget {
  const _FontPicker({
    required this.pal,
    required this.current,
    required this.sample,
    required this.clearLabel,
  });

  final _Pal pal;
  final String current;
  final String sample;
  final String clearLabel;

  @override
  State<_FontPicker> createState() => _FontPickerState();
}

class _FontPickerState extends State<_FontPicker> {
  late final TextEditingController _typed = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  // A face we could not load draws in the platform font rather than taking the
  // sheet down. The picker is the one place a host is deliberately reaching for
  // an unfamiliar name, so a miss here is ordinary, not exceptional.
  TextStyle _face(String family, TextStyle base) {
    try {
      return GoogleFonts.getFont(family, textStyle: base);
    } catch (_) {
      return base;
    }
  }

  List<(String, List<String>)> get _groups {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return kFontShortlist;

    return [
      for (final (name, fams) in kFontShortlist)
        if (fams.any((f) => f.toLowerCase().contains(q)))
          (name, [for (final f in fams) if (f.toLowerCase().contains(q)) f]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.pal;
    final groups = _groups;
    final typed = _query.trim();
    final real = typed.isEmpty ? null : realFontFamily(typed);
    final more = _moreFonts(typed).where((f) => f != real).toList();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          maxChildSize: 0.92,
          builder: (ctx, scroll) => Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: tok.border,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Font',
                        style: TextStyle(
                          fontSize: MimiType.section,
                          fontWeight: FontWeight.w700,
                          color: tok.textStrong,
                        ),
                      ),
                    ),
                    // CLEARING IS A FIRST-CLASS CHOICE, not something buried:
                    // "back to the page's font" is the state most nodes should
                    // be in, and the host needs a one-tap way back to it.
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(''),
                      child: Text(
                        widget.current.isEmpty
                            ? 'Using the ${widget.clearLabel}'
                            : 'Use the ${widget.clearLabel}',
                        style: TextStyle(
                          color: widget.current.isEmpty ? tok.textMuted : tok.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(color: tok.text),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18, color: tok.textMuted),
                    hintText: 'Search any Google font',
                    hintStyle: TextStyle(color: tok.textFaint, fontSize: MimiType.rowLine),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    // ANY GOOGLE FONT. The one typed, when it is a real font
                    // and not already in the shortlist, in the face itself, so
                    // the host sees what they are about to get before they
                    // commit – and a plain line when it is no font at all.
                    if (real != null &&
                        !kFontShortlist.any((g) => g.$2.any((f) => f.toLowerCase() == real.toLowerCase())))
                      _row(real, tok, ctx, hint: 'Use this font'),
                    if (typed.length >= 3 && real == null && more.isEmpty && groups.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No Google font called “$typed”.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: tok.textMuted, fontSize: MimiType.rowLine),
                        ),
                      ),
                    for (final (group, families) in groups) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 14, 0, 6),
                        child: RoleLabel(group, color: tok.textMuted),
                      ),
                      for (final family in families) _row(family, tok, ctx),
                    ],
                    if (more.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 14, 0, 6),
                        child: Text(
                          'MORE GOOGLE FONTS',
                          style: TextStyle(
                            fontSize: MimiType.label,
                            letterSpacing: 0.8,
                            fontWeight: FontWeight.w700,
                            color: tok.textMuted,
                          ),
                        ),
                      ),
                      for (final family in more) _row(family, tok, ctx),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String family, _Pal tok, BuildContext ctx, {String? hint}) {
    final selected = family.toLowerCase() == widget.current.toLowerCase();

    return InkWell(
      onTap: () => Navigator.of(ctx).pop(family),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? tok.accent : tok.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // THE SAMPLE IN THE FACE — the whole reason this is a sheet
                  // and not a dropdown.
                  Text(
                    widget.sample,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _face(
                      family,
                      TextStyle(fontSize: MimiType.section, color: tok.textStrong),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    hint ?? family,
                    style: TextStyle(fontSize: MimiType.caption, color: tok.textMuted),
                  ),
                ],
              ),
            ),
            if (selected) Icon(Icons.check, size: 18, color: tok.accent),
          ],
        ),
      ),
    );
  }
}
