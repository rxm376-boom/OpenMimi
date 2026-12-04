import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('model vocabulary is limited to personal agent connections', () {
    // A single- or double-quoted literal on one line.
    final literal = RegExp(r"'([^'\\\n]|\\.)*'" '|' r'"([^"\\\n]|\\.)*"');
    final word = RegExp(r'\bAI\b|\bA\.I\.|\bagents?\b', caseSensitive: false);
    // Wire keys and telemetry: snake_case identifiers, never read by a person.
    final key = RegExp(r'^[a-z0-9_:.\-]*$');
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//') || line.startsWith('*')) continue;
        for (final m in literal.allMatches(lines[i])) {
          final s = m.group(0)!;
          final inner = s.substring(1, s.length - 1);
          if (key.hasMatch(inner)) continue;
          // "user-agent" is a request header, not copy.
          if (inner.toLowerCase().contains('user-agent') || inner.contains('userAgent')) continue;
          if (inner.contains('/agent/') || inner.contains('/agent-socket/') || inner.contains('/auth/agent-session')) continue;
          final integration = const {
            'lib/ui/agent_connection_screen.dart', 'lib/ui/guest_event_screen.dart',
            'lib/ui/landing_screen.dart', 'lib/ui/profile_screen.dart',
            'lib/auth/agent_browser_session.dart', 'lib/auth/auth_state.dart', 'lib/main.dart',
          }.contains(f.path);
          if (integration && RegExp(r'\bagents?\b', caseSensitive: false).hasMatch(inner) &&
              !RegExp(r'\bAI\b|\bA\.I\.', caseSensitive: false).hasMatch(inner)) continue;
          if (word.hasMatch(inner)) hits.add('${f.path}:${i + 1}: $inner');
        }
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });
}
