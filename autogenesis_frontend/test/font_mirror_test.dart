// OUR OWN FONT SERVER (UX-AUDIT-12 M5 step 2): google_fonts' requests go to
// our server, Google only when ours cannot answer, and nothing else is
// touched.
import 'package:autogenesis_frontend/services/font_mirror.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const hash = 'aa11bb22cc33dd44ee55ff6600112233445566778899aabbccddeeff00112233';

  test('the package\'s files and the fallback faces map onto our routes', () {
    final c = MimiFontClient(http.Client(), base: 'https://api.test');
    expect(c.mirrored(Uri.parse('https://fonts.gstatic.com/s/a/$hash.ttf')).toString(), 'https://api.test/fonts/a/$hash.ttf');
    expect(c.mirrored(Uri.parse('https://fonts.gstatic.com/s/notosans/v30/abc.ttf')).toString(), 'https://api.test/fonts/g/notosans/v30/abc.ttf');
    expect(c.mirrored(Uri.parse('https://example.com/s/a/$hash.ttf')), isNull);
    expect(c.mirrored(Uri.parse('https://fonts.gstatic.com/other/$hash.ttf')), isNull);
  });

  test('a font comes from our server, and Google is never asked', () async {
    final asked = <String>[];
    final c = MimiFontClient(MockClient((r) async {
      asked.add(r.url.toString());
      return http.Response('font', 200);
    }), base: 'https://api.test');

    final r = await c.get(Uri.parse('https://fonts.gstatic.com/s/a/$hash.ttf'));
    expect(r.body, 'font');
    expect(asked, ['https://api.test/fonts/a/$hash.ttf']);
  });

  test('when our server cannot answer, Google does – the page keeps its face', () async {
    final asked = <String>[];
    final c = MimiFontClient(MockClient((r) async {
      asked.add(r.url.host);
      return r.url.host == 'api.test' ? http.Response('', 502) : http.Response('from google', 200);
    }), base: 'https://api.test');

    final r = await c.get(Uri.parse('https://fonts.gstatic.com/s/a/$hash.ttf'));
    expect(r.body, 'from google');
    expect(asked, ['api.test', 'fonts.gstatic.com']);
  });

  test('anything that is not a Google font file goes where it was going', () async {
    final asked = <String>[];
    final c = MimiFontClient(MockClient((r) async {
      asked.add(r.url.toString());
      return http.Response('ok', 200);
    }), base: 'https://api.test');

    await c.get(Uri.parse('https://example.com/data.json'));
    expect(asked, ['https://example.com/data.json']);
  });
}
