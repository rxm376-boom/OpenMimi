// WALK (Sep 23 2026): the desk's "Check people in" row – and nine other rows
// and concerns – drew an empty circle, because the server names an icon the
// app's table (`_iconBubble` in host_desk_sheet.dart) had never heard of. This
// reads every name the desk's server files send and holds the table to them.
import 'support/backend_source.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test("every icon the desk's server files send has a picture in the app", () {
    final table = File('lib/widgets/host_desk_sheet.dart').readAsStringSync();
    final start = table.indexOf('Widget _iconBubble(');
    expect(start, greaterThan(0), reason: 'found _iconBubble');
    final body = table.substring(start, table.indexOf('_ => (Icons.circle_outlined', start));
    final known = RegExp(r"'([a-z-]+)' => \(Icons").allMatches(body).map((m) => m[1]!).toSet();

    final sent = <String, String>{};
    for (final name in ['event_brief.ex', 'watchers.ex', 'care.ex', 'manager.ex', 'running.ex']) {
      final src = File('$backendSourceRoot/lib/autogenesis/$name');
      if (!src.existsSync()) {
        markTestSkipped('server source not beside the app');
        return;
      }
      final text = src.readAsStringSync();
      // row("id", "icon", …) in the brief, and icon: "…" on a concern.
      for (final m in RegExp(r'row\("[a-z_]+", "([a-z-]+)"').allMatches(text)) {
        sent[m[1]!] = name;
      }
      for (final m in RegExp(r'icon: "([a-z-]+)"').allMatches(text)) {
        sent[m[1]!] = name;
      }
    }

    expect(sent, isNotEmpty, reason: 'the scan found no icon names – the pattern has drifted');
    final missing = {
      for (final e in sent.entries)
        if (!known.contains(e.key)) e.key: e.value,
    };
    expect(missing, isEmpty, reason: 'these draw an empty circle on the desk');
  });
}
