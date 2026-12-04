/// READING THE DEVICE'S ADDRESS BOOK — the platform-neutral half.
///
/// The house pattern (see image_save_stub / _io / _web): the picker imports
/// THIS file conditionally, so the contacts plugin's own import never reaches
/// a build that has no address book to read. A web or desktop build compiles
/// against these two functions and gets the honest answer — no permission and
/// no rows — while the caller has already hidden its entry point there
/// anyway. Belt and braces on purpose: the entry point is a UI decision and
/// this is a build one, and a plugin import that only fails at BUILD time is
/// the expensive kind to discover.
class DeviceContact {
  const DeviceContact({required this.name, this.email, this.phone});
  final String name;
  final String? email;

  /// UX-AUDIT-2 M6: the first number, for a contact with no address – the
  /// host texts them the invitation from their own device.
  final String? phone;
}

Future<bool> requestContactsPermission() async => false;

Future<List<DeviceContact>> readDeviceContacts() async => const [];
