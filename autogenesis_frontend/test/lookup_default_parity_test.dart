// THE DEVICE'S array_lookup_field HONOURS "default", AS THE SERVER'S DOES.
//
// The server learned "default" (fill a miss so a count reads 0, not nothing);
// the device's copy of the same derivation never did, and the device
// recomputes derived keys on every change. The walk of Sep 22 opened a taco
// night's bring list as a guest: every row read "of 2 claimed", because
// `filled` was missing on each row until somebody claimed something.
//
// The spec below is the one that event's page declared, verbatim.

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:flutter_test/flutter_test.dart';

final _spec = <String, dynamic>{
  'from': 'array_lookup_field',
  'source': 'items',
  'source_key': 'id',
  'lookup_source': 'brings_by_item',
  'lookup_key': 'label',
  'bring': 'value',
  'as': 'filled',
  'default': 0,
};

final _items = [
  {'id': 'food', 'label': 'A taco topping', 'needed': 2},
  {'id': 'drink', 'label': 'Something to drink', 'needed': 2},
];

void main() {
  final svc = BuildChannelService(socketClient: SocketClient.guest('lookup'), buildId: 1);

  test('nothing claimed yet: every row reads 0, not nothing', () {
    final rows = svc.computeDerivationForTest(_spec, {'items': _items, 'brings_by_item': const []}) as List;
    expect(rows.map((r) => (r as Map)['filled']), [0, 0]);
  });

  test('a claim is counted, and the miss beside it still reads 0', () {
    final rows = svc.computeDerivationForTest(_spec, {
      'items': _items,
      'brings_by_item': [
        {'label': 'food', 'value': 1},
      ],
    }) as List;
    expect(rows.map((r) => (r as Map)['filled']), [1, 0]);
  });

  test('no default declared: a miss stays absent, as before', () {
    final spec = Map<String, dynamic>.from(_spec)..remove('default');
    final rows = svc.computeDerivationForTest(spec, {'items': _items, 'brings_by_item': const []}) as List;
    expect(rows.map((r) => (r as Map)['filled']), [null, null]);
  });
}
