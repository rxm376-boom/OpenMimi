// The seventeenth follow-up walks (Oct 22 2026, Journeys 74–76): the app's half.
//
// F101 – a kit club member who had pledged Red torches opened the event cold
// and was offered "I'll grab it" again: the page was derived before it knew
// who was looking.
// F99 – a kit line needs somebody only while it runs low: a row that says it
// needs none is no job, here as on the server.
import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

Map<String, dynamic> _kit() {
  final file = File('$backendSourceRoot/priv/templates/gear-locker.json');
  return Map<String, dynamic>.from((jsonDecode(file.readAsStringSync()) as Map)['ast'] as Map);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    standInGoogleFonts();
    await loadRealFonts();
  });

  test('F101 – a cold open knows the pledge is mine', () {
    final svc = BuildChannelService(socketClient: SocketClient.guest('kit'), buildId: 75);
    svc.absorbJoinReplyForTest({
      'build': {'id': 75, 'title': 'Fieldwork'},
      'ast': _kit(),
      'state': {
        'gear': [
          {'id': 'red', 'name': 'Red torches', 'qty': 0, 'reorder_at': 1},
          {'id': 'aa', 'name': 'AA battery packs', 'qty': 0, 'reorder_at': 2},
        ],
        'restock_claims': [
          {'id': 'f1', 'item_id': 'red', 'user_id': 'g:tess', 'user_name': 'Tess Vale'},
        ],
      },
      'caller_id': 'g:tess',
      'caller_name': 'Tess Vale',
    });
    final rows = {for (final r in svc.derived['gear_claimed'] as List) (r as Map)['id']: r};
    expect(rows['red']!['im_grabbing'], true, reason: "Tess's own pledge");
    expect(rows['aa']!['im_grabbing'], false);
    expect(rows['aa']!['pledged'], false);
  });

  test('F99 – a row that says it needs none needs nobody', () {
    expect(quotaNeeded(false), 0);
    expect(quotaNeeded(true), 1);
    expect(quotaNeeded(0), 0);
    expect(quotaNeeded('3'), 3);
    expect(quotaNeeded(null), 1);
    expect(quotaNeeded('soon'), 1);

    final spec = QuotaSpec.fromAst(_kit()).single;
    final rows = withClaimFields(
      [
        {'id': 'cloth', 'name': 'Microfibre cloths', 'low': false},
        {'id': 'red', 'name': 'Red torches', 'low': true},
      ],
      'gear_flagged',
      [spec],
      {'restock_claims': const []},
    );
    expect((rows[0] as Map)['_left'], 0, reason: 'stocked: nobody needed');
    expect((rows[1] as Map)['_left'], 1, reason: 'low: one person needed');
  });
}
