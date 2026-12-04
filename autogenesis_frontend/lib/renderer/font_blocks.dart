// A FONT ON ANY BLOCK THAT SHOWS TEXT (LLM-CALLS-PLAN E, owner Sep 26 2026).
//
// The mirror of `ComponentReference` `@no_font_blocks` on the server – the
// blocks that show no text of their own, so take no `font` – for the two
// readers on this side: the renderer (which blocks scope a font over their
// subtree) and the edit sheet (which blocks offer the FONT row).
// `font_blocks_parity_test.dart` holds the two lists to each other.

/// Blocks that show no text of their own: pictures, lines, space, a map, a
/// slider, a spinner.
const Set<String> kNoFontBlocks = {
  'Page', 'Divider', 'Spacer', 'Image', 'Avatar', 'AvatarGroup', 'ImageViewer', 'BarcodeScanner',
  'SignaturePad', 'Map', 'MapPicker', 'Slider', 'RangeSlider', 'Spinner', 'Skeleton', 'Sparkline',
  'Icon', 'QRCode', 'VideoEmbed', 'Collage', 'ActivityRings', 'Carousel', 'Heatmap',
};

/// The three text blocks that set the font on their own words; every other
/// font block sets its headline face (titles, big numbers) over its subtree.
const Set<String> kOwnWordsFontBlocks = {'Heading', 'Text', 'Overline'};

/// Does this block take a `font`?
bool isFontBlock(String type) => type.isNotEmpty && !kNoFontBlocks.contains(type);
