import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class MimiBrand {
  const MimiBrand._();

  static const Color skyBlue = Color(0xFF87CEEB);
}

/// THE TOOLBAR BUTTON HEIGHT, and the grey of a round button or icon dot ON
/// A CARD (the light look). Toolbar buttons on the page are white pills with a
/// hairline and dark ink (HOUSE-PALETTE-PLAN); read `context.house.circle` /
/// `context.house.pill` for the colours.
const Color kChromeButtonGround = Color(0xFFF0F1F3);
const double kChromeButtonSize = 38;

// === Brand typeface: Montserrat =========================================
//
// One source of truth for the brand font so the wordmark, app titles, and every
// screen title / section header stay on the same typeface.
//
// Bundling: drop the Montserrat .ttf files into assets/fonts/, uncomment the
// `fonts:` block in pubspec.yaml, and flip `kBrandFontBundled` to true. The app
// then renders straight from the local asset with NO runtime download. While
// it's false we fall back to GoogleFonts.montserrat (fetched + cached once).
const String kBrandFont = 'Montserrat';
const bool kBrandFontBundled = true;

// The "Mimi" wordmark + app names: Montserrat Black (w900) + italic.
TextStyle _mimiBrandStyle(TextStyle base) {
  if (kBrandFontBundled) {
    return base.copyWith(
      fontFamily: kBrandFont,
      fontWeight: FontWeight.w900,
      fontStyle: FontStyle.italic,
      letterSpacing: 0,
    );
  }
  return GoogleFonts.montserrat(
    textStyle: base,
    fontWeight: FontWeight.w900,
    fontStyle: FontStyle.italic,
    letterSpacing: 0,
  );
}

/// Brand styling for screen titles and section headers. Renders them in the
/// same Montserrat as the logo, keeping each site's own size/weight/color, just
/// upright (the heavy italic is reserved for the logo + app names). Use this for
/// EVERY title and section header so the whole app stays on one typeface.
TextStyle mimiHeaderStyle(TextStyle base) {
  if (kBrandFontBundled) return base.copyWith(fontFamily: kBrandFont);
  return GoogleFonts.montserrat(textStyle: base);
}

/// Shared styling for every event's name across the app.
///
/// App names used to support per-app custom Google Fonts, which were slow to
/// load and changeable on the home screen. They then all rendered in the
/// wordmark's own look – Montserrat Black italic – which made every event on
/// the home read as a second logo, so nothing on the screen led (owner, Sep
/// 24 2026: "too many competing visual elements"). An event's name is now
/// the brand face UPRIGHT and Bold, one step under a section title (Black):
/// the heavy italic belongs to the "Mimi" wordmark alone. Pass the contextual
/// base style (size/color) and this applies the treatment on top.
TextStyle mimiAppTitleStyle(TextStyle base) {
  if (kBrandFontBundled) {
    return base.copyWith(
      fontFamily: kBrandFont,
      fontWeight: FontWeight.w700,
      fontStyle: FontStyle.normal,
      letterSpacing: -0.2,
    );
  }
  return GoogleFonts.montserrat(
    textStyle: base,
    fontWeight: FontWeight.w700,
    fontStyle: FontStyle.normal,
    letterSpacing: -0.2,
  );
}

class MimiWordmark extends StatelessWidget {
  final Color color;
  final double fontSize;
  final TextAlign? textAlign;

  const MimiWordmark({
    super.key,
    this.color = Colors.white,
    this.fontSize = 30,
    this.textAlign,
  });

  @override
  Widget build(BuildContext context) {
    return Text(
      'Mimi',
      textAlign: textAlign,
      style: _mimiBrandStyle(
        TextStyle(color: color, fontSize: fontSize, height: 1),
      ),
    );
  }
}

/// AppBar `leading` for secondary screens: a back button with the "Mimi"
/// wordmark right next to it. Both return to the previous (home) screen. Use a
/// wide enough `leadingWidth` (≈132) and `centerTitle: true` so the page title
/// stays centered.
class MimiHomeLeading extends StatelessWidget {
  final VoidCallback onTap;
  final double fontSize;

  const MimiHomeLeading({super.key, required this.onTap, this.fontSize = 22});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back to home',
          onPressed: onTap,
        ),
        Flexible(
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: MimiWordmark(fontSize: fontSize),
            ),
          ),
        ),
      ],
    );
  }
}

class MimiScreenTitle extends StatelessWidget {
  final String title;

  const MimiScreenTitle({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return Row(
      // Min size + center so the title can be centered by an AppBar with
      // centerTitle: true (a max-size Row would fill the bar and left-align).
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const MimiWordmark(fontSize: 26),
        const SizedBox(width: 14),
        Flexible(
          child: Text(
            title,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 20,
            ),
          ),
        ),
      ],
    );
  }
}
