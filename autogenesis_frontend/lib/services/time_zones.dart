// WALK 2026-10-09 F13 – THE ZONES A HOST CAN PICK FOR AN EVENT'S CLOCK.
//
// An online event needs one clock everybody's calendar converts from. The
// host's own zone fills it on its own where the device can name it (the web);
// a device cannot, and a host planning a class for another city wants that
// city's. So the clock row offers a list: the cities most events are run
// from, searchable, and any IANA name typed whole ("Pacific/Fiji") – the
// server checks a typed one against its own zone database before it is kept.

/// IANA names, a city or two per zone that people actually live in.
const List<String> kCommonTimeZones = [
  // The Americas
  'America/Anchorage', 'America/Los_Angeles', 'America/Vancouver', 'America/Tijuana',
  'America/Phoenix', 'America/Denver', 'America/Edmonton', 'America/Mexico_City',
  'America/Chicago', 'America/Winnipeg', 'America/Guatemala', 'America/Costa_Rica',
  'America/New_York', 'America/Toronto', 'America/Detroit', 'America/Bogota',
  'America/Lima', 'America/Panama', 'America/Havana', 'America/Halifax',
  'America/Puerto_Rico', 'America/Caracas', 'America/Santiago', 'America/St_Johns',
  'America/Sao_Paulo', 'America/Argentina/Buenos_Aires', 'America/Montevideo',
  'Pacific/Honolulu',
  // Europe and Africa
  'Atlantic/Reykjavik', 'Europe/London', 'Europe/Dublin', 'Europe/Lisbon',
  'Africa/Casablanca', 'Africa/Lagos', 'Europe/Madrid', 'Europe/Paris',
  'Europe/Brussels', 'Europe/Amsterdam', 'Europe/Berlin', 'Europe/Zurich',
  'Europe/Rome', 'Europe/Vienna', 'Europe/Prague', 'Europe/Warsaw',
  'Europe/Stockholm', 'Europe/Oslo', 'Europe/Copenhagen', 'Africa/Johannesburg',
  'Africa/Cairo', 'Europe/Athens', 'Europe/Helsinki', 'Europe/Kyiv',
  'Europe/Bucharest', 'Europe/Istanbul', 'Africa/Nairobi', 'Europe/Moscow',
  // Asia and the Pacific
  'Asia/Jerusalem', 'Asia/Riyadh', 'Asia/Tehran', 'Asia/Dubai', 'Asia/Karachi',
  'Asia/Kolkata', 'Asia/Kathmandu', 'Asia/Dhaka', 'Asia/Bangkok', 'Asia/Jakarta',
  'Asia/Ho_Chi_Minh', 'Asia/Singapore', 'Asia/Kuala_Lumpur', 'Asia/Manila',
  'Asia/Hong_Kong', 'Asia/Shanghai', 'Asia/Taipei', 'Australia/Perth',
  'Asia/Seoul', 'Asia/Tokyo', 'Australia/Adelaide', 'Australia/Darwin',
  'Australia/Brisbane', 'Australia/Sydney', 'Australia/Melbourne', 'Pacific/Guam',
  'Pacific/Auckland', 'Pacific/Fiji',
  // No place at all
  'UTC',
];

/// "America/Los_Angeles" → "Los Angeles"; "America/Argentina/Buenos_Aires" →
/// "Buenos Aires"; "UTC" stays.
String zoneCity(String zone) {
  final last = zone.split('/').last;
  return last.replaceAll('_', ' ');
}

/// "America/Los_Angeles" → "America": the row's second line, under the city.
String zoneRegion(String zone) {
  final parts = zone.split('/');
  return parts.length > 1 ? parts.first : '';
}

/// Does [text] look like a whole IANA name somebody typed ("Pacific/Fiji")?
bool looksLikeZone(String text) => RegExp(r'^[A-Za-z]+(/[A-Za-z0-9_+\-]+){1,2}$').hasMatch(text.trim());
