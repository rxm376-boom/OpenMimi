import 'package:flutter_contacts/flutter_contacts.dart';

import 'contacts_source_stub.dart' show DeviceContact;

export 'contacts_source_stub.dart' show DeviceContact;

/// READING THE DEVICE'S ADDRESS BOOK — the real one, Android and iOS.
///
/// Read-only, asked for at the moment somebody taps "Invite from contacts"
/// and never on launch. The rows stay here: only the name and address of
/// whoever the host picks are ever sent.
Future<bool> requestContactsPermission() async {
  final status = await FlutterContacts.permissions.request(PermissionType.read);
  return status == PermissionStatus.granted ||
      status == PermissionStatus.limited;
}

Future<List<DeviceContact>> readDeviceContacts() async {
  final contacts = await FlutterContacts.getAll(
    properties: {ContactProperty.phone, ContactProperty.email},
  );

  final out = <DeviceContact>[];
  for (final c in contacts) {
    final name = c.displayName?.trim() ?? '';
    final email = c.emails.isEmpty ? null : c.emails.first.address.trim();
    final phone = c.phones.isEmpty ? null : c.phones.first.number.trim();
    // A row with neither a name nor a way to reach them is not a person you
    // could recognise OR invite.
    if (name.isEmpty &&
        (email == null || email.isEmpty) &&
        (phone == null || phone.isEmpty)) {
      continue;
    }
    out.add(
      DeviceContact(
        name: name.isEmpty
            ? (email?.isNotEmpty == true ? email! : phone!)
            : name,
        email: email,
        phone: phone,
      ),
    );
  }
  return out;
}
