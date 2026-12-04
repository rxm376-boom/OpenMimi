import 'package:flutter/widgets.dart';

/// Non-web platforms: no inline PDF rendering (no dependency-free way).
/// The renderer shows a document card with a copy-link fallback instead.
const bool pdfInlineSupported = false;

Widget buildPdfView(String src, double height) => const SizedBox.shrink();
