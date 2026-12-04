import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:autogenesis_frontend/models/template.dart';
import 'package:autogenesis_frontend/ui/agent_draft_preview.dart';
import 'package:autogenesis_frontend/ui/create_app_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backend_source.dart';
import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(() async {
    await loadRealFonts(extraFamilies: ['Shrikhand', 'Nunito']);
    standInGoogleFonts();
  });
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'gallery search and a template review work at ${width.round()} pixels',
      (tester) async {
        final templates =
            Directory('$backendSourceRoot/priv/templates')
                .listSync()
                .whereType<File>()
                .where((file) => file.path.endsWith('.json'))
                .map((file) => jsonDecode(file.readAsStringSync()))
                .whereType<Map<String, dynamic>>()
                .where(
                  (entry) => entry['slug'] is String && entry['ast'] is Map,
                )
                .toList()
              ..sort(
                (a, b) =>
                    a['title'].toString().compareTo(b['title'].toString()),
              );
        final potluck = templates.singleWhere(
          (entry) => entry['slug'] == 'potluck',
        );
        final svc = FakeUserChannel()
          ..templateList = templates.map(AppTemplate.fromJson).toList();
        tester.view.physicalSize = Size(width, 860);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final boundary = GlobalKey();
        final snapshots = Platform.environment['MIMI_RENDER_DIR'];
        Future<void> capture(String label) async {
          if (snapshots == null) return;
          final box =
              boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final img = await box.toImage(pixelRatio: 1);
            try {
              final png = await img.toByteData(format: ui.ImageByteFormat.png);
              await File(
                '$snapshots/${label}_${width.round()}.png',
              ).writeAsBytes(png!.buffer.asUint8List());
            } finally {
              img.dispose();
            }
          });
        }

        String? selected;
        await tester.pumpWidget(
          MaterialApp(theme: ThemeData(fontFamily: 'Roboto'),
            home: RepaintBoundary(
              key: boundary,
              child: CreateAppDialog(
                svc: svc,
                onUseTemplate: (template) => selected = template.slug,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (find.text('Browse').evaluate().isNotEmpty) {
          await tester.tap(find.text('Browse'));
          await tester.pumpAndSettle();
        }
        await capture('gallery');
        await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Search occasions'), 'potluck');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const ValueKey('tpl_potluck')));
        await tester.tap(find.byKey(const ValueKey('tpl_potluck')));
        expect(selected, 'potluck');
        await tester.pumpWidget(
          MaterialApp(theme: ThemeData(fontFamily: 'Roboto'),
            home: RepaintBoundary(
              key: boundary,
              child: AgentDraftCanvas(
                draft: {
                  'title': potluck['title'],
                  'revision': 1,
                  'mode': 'host',
                  'document': potluck['ast'],
                  'appearance': {
                    'motif': potluck['motif'],
                    'motif_variant': potluck['motif_variant'],
                  },
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 800));
        expect(find.text('Potluck'), findsWidgets);
        expect(tester.takeException(), isNull);
        await capture('event');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
