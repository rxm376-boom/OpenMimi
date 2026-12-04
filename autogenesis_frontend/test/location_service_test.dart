import 'package:flutter_test/flutter_test.dart';
import 'package:autogenesis_frontend/services/location_service.dart';

void main() {
  test('coarsen rounds to two decimals (~1 km) in both hemispheres', () {
    expect(LocationService.coarsen(39.44110127821583), 39.44);
    expect(LocationService.coarsen(-87.41095882482706), -87.41);
    expect(LocationService.coarsen(51.505), closeTo(51.51, 1e-9));
    expect(LocationService.coarsen(0.0), 0.0);
  });
}
