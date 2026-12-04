import 'package:flutter_test/flutter_test.dart';
import 'package:autogenesis_frontend/config.dart';

// ADDRESS-PLAN: which paths the app reads as mimi.example/<handle>/<event>.
// The server's resolve door decides whether an event is there; this decides
// only whether to ask, so a static page is never taken for an event.
void main() {
  test('a handle and an event path are an address, lowercased', () {
    expect(Config.eventAddress(['Sam_4821', 'summer-bbq']), ('sam_4821', 'summer-bbq'));
    expect(Config.eventAddress(['sam', 'bbq-2', '']), ('sam', 'bbq-2'));
  });

  test('platform routes never resolve as event owners', () {
    for (final name in ['agents', 'agent', 'mcp', 'oauth', 'fonts', 'exports',
      'embed', 'socket', '__event_head', 'anthropic', 'claude', 'null', 'undefined']) {
      expect(Config.eventAddress([name.toUpperCase(), 'picnic']), isNull, reason: name);
    }
    for (final owner in ['agent_club', 'fontsquad']) {
      expect(Config.eventAddress([owner, 'picnic']), (owner, 'picnic'));
    }
  });

  test('anything else is not', () {
    expect(Config.eventAddress(['e', 'tok123']), isNull); // too short a handle
    expect(Config.eventAddress(['privacy', 'index']), isNull); // reserved
    expect(Config.eventAddress(['auth', 'callback']), isNull); // reserved
    expect(Config.eventAddress(['icons', 'Icon-192.png']), isNull);
    expect(Config.eventAddress(['sam', 'bbq', 'extra']), isNull);
    expect(Config.eventAddress(['sam']), isNull);
    expect(Config.eventAddress(['sa-m', 'bbq']), isNull); // no hyphen in a handle
    expect(Config.eventAddress(['sam', '-bbq']), isNull);
  });
}
