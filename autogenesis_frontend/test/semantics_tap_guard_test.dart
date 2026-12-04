// WALK-LOG journey 7: "Add your logo" did nothing when tapped through the
// accessibility tree. It was wrapped in Semantics(button: true,
// excludeSemantics: true) – which drops the InkWell's tap along with its
// words – and the Semantics had no onTap of its own, so a screen reader's
// double-tap reached nothing. Every such wrapper must carry the tap itself.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a button that hides its child from screen readers carries the tap itself', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync().replaceAll('\r\n', '\n');
      var from = 0;
      while (true) {
        final ex = src.indexOf('excludeSemantics: true', from);
        if (ex < 0) break;
        from = ex + 1;
        final open = src.lastIndexOf('Semantics(', ex);
        final child = src.indexOf('child:', ex);
        if (open < 0 || child < 0) continue;
        final args = src.substring(open, child);
        final isButton = RegExp(r'button:\s*(?!false)').hasMatch(args);
        if (isButton && !args.contains('onTap:')) {
          offenders.add('${f.path}:${'\n'.allMatches(src.substring(0, ex)).length + 1}');
        }
      }
    }
    expect(offenders, isEmpty, reason: 'Semantics(button, excludeSemantics) without onTap');
  });
}
