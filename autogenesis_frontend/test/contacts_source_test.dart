import 'package:autogenesis_frontend/widgets/contacts_source_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_contacts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'invite picker requests read access and accepts limited access',
    () async {
      for (final status in ['granted', 'limited', 'denied']) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'permissions.request');
          expect(call.arguments, {'type': 'read'});
          return status;
        });
        expect(await requestContactsPermission(), status != 'denied');
      }
    },
  );

  test(
    'invite picker reads phone and email and handles contacts without names',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'crud.getAll');
        expect(
          call.arguments['properties'],
          unorderedEquals(['phone', 'email']),
        );
        return [
          {
            'displayName': '  Sam  ',
            'emails': [
              {
                'address': ' sam@example.com ',
                'label': {'label': 'home'},
              },
            ],
          },
          {
            'phones': [
              {
                'number': ' 2125550100 ',
                'label': {'label': 'mobile'},
              },
            ],
          },
          {'id': 'empty'},
        ];
      });

      final contacts = await readDeviceContacts();
      expect(contacts.map((contact) => contact.name), ['Sam', '2125550100']);
      expect(contacts.first.email, 'sam@example.com');
      expect(contacts.last.phone, '2125550100');
    },
  );
}
