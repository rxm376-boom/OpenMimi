// Device model lookup, the attribution the OS version alone can't answer
// ("which iPhone was that failed sign-in on?"). One async probe, cached for
// the process lifetime; every failure degrades to 'unknown' — attribution
// must never be able to break anything.
//
// Privacy posture matches the rest of the funnel: this is the device's
// MARKETING identity (iPhone15,3 / Pixel 8), a coarse population bucket —
// not a fingerprint, not a raw user agent. On web we report the derived
// browser name only ('chrome'), never the UA string.

import 'package:flutter/foundation.dart';
import 'package:device_info_plus/device_info_plus.dart';

String? _cached;

/// The cached model if the probe already ran, else null. Sync callers
/// (FunnelClient) use this and let [deviceModel] backfill.
String? deviceModelSync() => _cached;

Future<String> deviceModel() async {
  final existing = _cached;
  if (existing != null) return existing;
  var model = 'unknown';
  try {
    final info = DeviceInfoPlugin();
    if (kIsWeb) {
      model = (await info.webBrowserInfo).browserName.name;
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      // 'iPhone15,3' — the hardware identifier Apple's marketing names map to.
      model = (await info.iosInfo).utsname.machine;
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      final a = await info.androidInfo;
      model = '${a.manufacturer} ${a.model}';
    } else if (defaultTargetPlatform == TargetPlatform.macOS) {
      model = (await info.macOsInfo).model;
    } else if (defaultTargetPlatform == TargetPlatform.windows) {
      model = (await info.windowsInfo).productName;
    } else if (defaultTargetPlatform == TargetPlatform.linux) {
      model = (await info.linuxInfo).prettyName;
    }
  } catch (_) {
    model = 'unknown';
  }
  if (model.trim().isEmpty) model = 'unknown';
  _cached = model;
  return model;
}
