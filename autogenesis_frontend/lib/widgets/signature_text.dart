import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// A broad pool of script / handwriting / display faces suitable for a
// signature. The picker only renders a handful at a time (see
// SignatureFontPicker), so a large pool here stays cheap — fonts are only
// fetched from Google Fonts for the page currently on screen.
const List<String> kSignatureFonts = [
  'Dancing Script',
  'Pacifico',
  'Caveat',
  'Satisfy',
  'Lobster',
  'Playfair Display',
  'Great Vibes',
  'Sacramento',
  'Allura',
  'Alex Brush',
  'Tangerine',
  'Cookie',
  'Kaushan Script',
  'Yellowtail',
  'Parisienne',
  'Damion',
  'Niconne',
  'Pinyon Script',
  'Mr Dafoe',
  'Rouge Script',
  'Italianno',
  'Petit Formal Script',
  'Bad Script',
  'Courgette',
  'Norican',
  'Clicker Script',
  'League Script',
  'Homemade Apple',
  'Reenie Beanie',
  'Shadows Into Light',
  'Gochi Hand',
  'Permanent Marker',
  'Cedarville Cursive',
  'Handlee',
  'Berkshire Swash',
  'Grand Hotel',
  'Yesteryear',
  'Calligraffitti',
  'Style Script',
  'Marck Script',
];

String identityName({
  String? signatureName,
  String? username,
  String? email,
  String fallback = 'user',
}) {
  final sig = signatureName?.trim();
  if (sig != null && sig.isNotEmpty) return sig;
  final name = username?.trim();
  if (name != null && name.isNotEmpty) return name;
  final mail = email?.trim();
  if (mail != null && mail.isNotEmpty) return mail;
  return fallback;
}

TextStyle googleFontStyle(String? font, TextStyle base) {
  final name = font?.trim();
  if (name == null || name.isEmpty) return base;
  try {
    return GoogleFonts.getFont(name, textStyle: base);
  } catch (_) {
    return base;
  }
}

class SignatureText extends StatelessWidget {
  final String name;
  final String? font;
  final TextStyle? style;
  final int maxLines;
  final TextOverflow overflow;
  final TextAlign? textAlign;

  const SignatureText({
    super.key,
    required this.name,
    this.font,
    this.style,
    this.maxLines = 1,
    this.overflow = TextOverflow.ellipsis,
    this.textAlign,
  });

  @override
  Widget build(BuildContext context) {
    final base =
        style ??
        Theme.of(context).textTheme.titleMedium ??
        const TextStyle(fontSize: 18);
    return Text(
      name,
      // RENDER-PLAN part 3: [maxLines] is set for 1x text. At iOS's 3.1x one
      // line cut a request's "Samantha Okonkwo-Richardson" to "Sam…", so the
      // cap holds the same amount of name at every size.
      maxLines: (maxLines * MediaQuery.textScalerOf(context).scale(1)).ceil(),
      overflow: overflow,
      textAlign: textAlign,
      style: googleFontStyle(
        font,
        base.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
          height: 1.1,
        ),
      ),
    );
  }
}

/// Signature font chooser that shows a small batch of fonts at a time.
///
/// Most people don't know font names, so each tile renders the font's own name
/// *in that font* — a self-describing sample. The full pool can be large, but
/// only [pageSize] fonts are ever on screen at once, so only those few are
/// fetched from Google Fonts. The pool is shuffled once on open; Back/Next page
/// through that fixed shuffle so navigation is stable (Back returns to the
/// exact previous batch).
class SignatureFontPicker extends StatefulWidget {
  final List<String> fonts;
  final String? selectedFont;
  final ValueChanged<String> onSelected;
  final int pageSize;

  const SignatureFontPicker({
    super.key,
    required this.fonts,
    required this.selectedFont,
    required this.onSelected,
    this.pageSize = 6,
  });

  @override
  State<SignatureFontPicker> createState() => _SignatureFontPickerState();
}

class _SignatureFontPickerState extends State<SignatureFontPicker> {
  late List<String> _order;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _order = List<String>.from(widget.fonts)..shuffle();
    // Float the currently-selected font to the front so the user sees their
    // current choice on the first page without having to go hunting for it.
    final sel = widget.selectedFont;
    if (sel != null && _order.remove(sel)) {
      _order.insert(0, sel);
    }
  }

  int get _pageCount => (_order.length / widget.pageSize).ceil().clamp(1, 9999);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final start = _page * widget.pageSize;
    final visible = _order.skip(start).take(widget.pageSize).toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: visible.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            childAspectRatio: 3.0,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          itemBuilder: (context, index) {
            final font = visible[index];
            final selected = font == widget.selectedFont;
            return InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => widget.onSelected(font),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: selected ? scheme.primary : scheme.outlineVariant,
                    width: selected ? 1.5 : 1,
                  ),
                  color: selected
                      ? scheme.primaryContainer.withValues(alpha: 0.36)
                      : scheme.surface,
                ),
                // Tile shows the FONT NAME rendered in its own font.
                child: Text(
                  font,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: googleFontStyle(
                    font,
                    TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _page > 0 ? () => setState(() => _page--) : null,
              icon: const Icon(Icons.chevron_left, size: 18),
              label: const Text('Back'),
            ),
            const Spacer(),
            Text(
              '${_page + 1} / $_pageCount',
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _page < _pageCount - 1
                  ? () => setState(() => _page++)
                  : null,
              icon: const Icon(Icons.chevron_right, size: 18),
              label: const Text('Next'),
            ),
          ],
        ),
      ],
    );
  }
}
