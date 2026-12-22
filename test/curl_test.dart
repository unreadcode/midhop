import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shunt/engine/curl.dart';

void main() {
  test('a command copied from a browser', () {
    final d = parseCurl(r'''
curl 'https://api.test/v1/users?x=1' \
  -H 'accept: */*' \
  -H 'x-quote: it'\''s' \
  -b 'sid=1; b=2' \
  --data-raw $'{"name":"J\u00fcrgen\'s","n":"a\\nb"}' \
  --compressed --insecure''');
    expect((d.method, d.url), ('POST', 'https://api.test/v1/users?x=1'));
    expect(d.headers, [
      ('accept', '*/*'),
      ('x-quote', "it's"),
      ('Cookie', 'sid=1; b=2'),
      ('Accept-Encoding', 'gzip, deflate, br, zstd'),
      ('Content-Type', 'application/x-www-form-urlencoded'),
    ]);
    expect(d.body, '{"name":"Jürgen\'s","n":"a\\nb"}');
  });

  test('other ways to write options', () {
    expect(parseCurl('curl -XPUT "http://a.test/a b" -d a=1 -d b=2').body, 'a=1&b=2');
    expect(parseCurl('curl -XPUT "http://a.test/a b" -d a=1').method, 'PUT');
    expect(parseCurl('curl -G a.test/s -d q=1 --data-urlencode "w=a b"').url, 'http://a.test/s?q=1&w=a+b');
    expect(parseCurl('curl -sSLo out.txt -o x --url=https://a.test').url, 'https://a.test');
    expect(parseCurl('curl -sSLo out.txt -sX DELETE https://a.test').method, 'DELETE');
    expect(parseCurl('/usr/bin/curl -u me:pw https://a.test').headers, [('Authorization', 'Basic bWU6cHc=')]);
    expect(parseCurl('curl -I https://a.test').method, 'HEAD');
    final json = parseCurl("curl --json '{\"a\":1}' https://a.test");
    expect((json.method, json.headers.length), ('POST', 2));
  });

  test('what cannot be sent is refused', () {
    for (final c in [
      '',
      'wget x',
      'curl',
      "curl 'open",
      'curl -d @file http://a',
      'curl -F a=b http://a',
      'curl http://a -H',
    ]) {
      expect(() => parseCurl(c), throwsA(isA<CurlError>()), reason: c);
    }
  });

  test('a real shell reads the command back unchanged', () async {
    const headers = [
      (
        'X-Odd',
        r'a "b" $HOME `id` \ '
            "it's",
      ),
      ('X-Empty', ''),
    ];
    const body = 'line 1\nline \'2\' \$(id) é';
    final command = toCurl(method: 'PATCH', url: 'https://a.test/?q=[1]&b', headers: headers, body: body);
    final d = parseCurl(command);
    expect((d.method, d.url, d.body), ('PATCH', 'https://a.test/?q=[1]&b', body));
    expect(d.headers, [...headers, ('Content-Type', 'application/x-www-form-urlencoded')]);
    final echoed = await Process.run('/bin/sh', [
      '-c',
      'curl() { for a in "\$@"; do printf "%s\\0" "\$a"; done; }; $command',
    ]);
    expect((echoed.stdout as String).split('\x00'), [...shellWords(command).skip(1), '']);
  }, skip: Platform.isWindows);

  test('simple commands stay simple', () {
    expect(toCurl(method: 'GET', url: 'https://a.test/x', headers: [], body: ''), 'curl https://a.test/x');
    expect(
      toCurl(method: 'POST', url: 'https://a.test/x', headers: [('accept-encoding', 'br')], body: null),
      'curl https://a.test/x \\\n  --compressed \\\n  --data-binary @body.bin',
    );
  });
}
