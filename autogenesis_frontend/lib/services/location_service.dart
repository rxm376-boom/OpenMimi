import 'package:geolocator/geolocator.dart';
 
class LocationService {
  /// Try to get the user's current coordinates. Returns null if:
  ///   - Location services are off
  ///   - Permission was denied (or denied forever)
  ///   - Any other error
  ///
  /// Times out after 8 seconds. We don't block app startup on this; if it
  /// fails, we report "unavailable" to the server and apps that need
  /// location will gracefully degrade.
  static Future<({double lat, double lon})?> getCurrentCoords() async {
    try {
      // Check if location services are enabled at the OS level.
      if (!await Geolocator.isLocationServiceEnabled()) {
        return null;
      }
 
      // Check & request permission.
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) return null;
      }
      if (permission == LocationPermission.deniedForever) return null;
 
      // Get position. Low accuracy is plenty for weather/regional data —
      // saves battery and is faster than high-accuracy GPS.
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.low,
        timeLimit: const Duration(seconds: 8),
      );
 
      return (lat: coarsen(position.latitude), lon: coarsen(position.longitude));
    } catch (_) {
      return null;
    }
  }

  /// Round a coordinate to 2 decimal places (~1 km) BEFORE it leaves the
  /// device.
  ///
  /// Every reader of the ambient location is regional — the weather at the
  /// venue, the reverse-geocoded place name, "what's near" on create — and the
  /// server already rounds to exactly this for its geocode cache. Sending the
  /// device's full precision (~1 cm, a home address) added nothing any reader
  /// used, and it rode the channel join where the server's info-level join
  /// line logs its parameters. A location a person deliberately PICKS (the
  /// renderer's place picker) is a different thing and keeps its precision.
  static double coarsen(double v) => (v * 100).roundToDouble() / 100;
}