// Devices: Dart reads only the zone's abbreviation ("CDT") off the system
// clock, which names no place – the host picks their zone on the event
// (event_details_sheet.dart's clock row) instead.
String? platformTimeZone() => null;
