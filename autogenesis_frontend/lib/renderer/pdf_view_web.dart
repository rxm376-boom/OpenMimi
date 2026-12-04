// Web implementation of the inline PDF view: an <iframe> rendered through a
// platform view. Browsers ship a native PDF renderer, so this is
// dependency-free and faithful (zoom, search, paging all come from the
// browser's viewer).
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

const bool pdfInlineSupported = true;

final Set<String> _registeredViewTypes = <String>{};

Widget buildPdfView(String src, double height) {
  final viewType = 'mimi-pdf-${src.hashCode}';

  if (!_registeredViewTypes.contains(viewType)) {
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int _) {
      final iframe = web.HTMLIFrameElement()
        ..src = src
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%';
      return iframe;
    });
    _registeredViewTypes.add(viewType);
  }

  return SizedBox(height: height, child: HtmlElementView(viewType: viewType));
}
