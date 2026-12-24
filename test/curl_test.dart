import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/curl.dart';
import 'package:midhop/engine/upload.dart';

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

  test('only the curl command itself is read', () {
    for (final after in ['| jq .', '> out.json', '2>/dev/null', '2>&1 | cat', '&& echo done', '; ls', '&']) {
      final d = parseCurl('curl https://a.test/x $after');
      expect((d.url, d.headers.length), ('https://a.test/x', 0), reason: after);
    }
    expect(parseCurl("curl https://a.test --data-raw '--foo=bar'").body, '--foo=bar');
    expect(parseCurl("curl https://a.test -d '-Hx'").body, '-Hx');
    expect(parseCurl('curl -sXPOST https://a.test').method, 'POST');
    expect(parseCurl('curl -r 0-99 https://a.test').headers, [('Range', 'bytes=0-99')]);
  });

  test('neither curl nor the shell changes a copied command', () {
    final c = toCurl(method: 'POST', url: 'https://a.test/{a,b}', headers: [], body: '=ls');
    expect(c, "curl -g 'https://a.test/{a,b}' \\\n  --data-raw '=ls'");
    expect(parseCurl(c).url, 'https://a.test/{a,b}');
  });

  test('files', () {
    final d = parseCurl("curl -F 'a=b c' -F 'f=@/tmp/x y.png;type=image/png' http://a");
    expect((d.method, d.files), ('POST', true));
    final [a, f] = multipartPairs(d.body)!;
    expect((a.name, a.value, a.file, f.name, f.value, f.file), ('a', 'b c', false, 'f', '/tmp/x y.png', true));
    final b = parseCurl('curl -X PUT --data-binary @/tmp/x -H "content-type: image/png" http://a');
    expect((b.method, b.headerText, b.body, b.files), ('PUT', 'content-type: image/png', '< /tmp/x', true));
    expect(parseCurl("curl --data-raw '< /etc/hosts' http://a").files, isFalse);
  });

  test('what cannot be sent is refused', () {
    for (final c in [
      '',
      'wget x',
      'curl',
      "curl 'open",
      'curl -d @file http://a',
      'curl -F a=@photo.png http://a',
      'curl -F a=</b http://a',
      'curl -F a=b -d c http://a',
      'curl -F a http://a',
      'curl http://a -H',
      'curl http://a http://b',
      'curl --cert me.pem http://a',
      'curl --unknown x http://a',
      'curl http://a?x=1&y=2',
      'curl http://a -T f',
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

  test('a body with HEAD', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), got = StringBuffer();
    addTearDown(server.close);
    // As a server answers it: the length of a body that does not come, and then
    // the end, because the command asks for that.
    server.listen((socket) {
      socket.listen((data) {
        got.write(utf8.decode(data));
        if (!'$got'.endsWith('x=1')) return;
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n');
        if ('$got'.contains('Connection: close')) unawaited(socket.close());
      }, onError: (_) {});
    });
    final command = toCurl(method: 'HEAD', url: 'http://127.0.0.1:${server.port}/x', headers: [], body: 'x=1');
    final again = parseCurl(command);
    expect((again.method, again.body), ('HEAD', 'x=1'));
    final ran = await Process.run('sh', ['-c', '$command --noproxy "*" --max-time 5']);
    expect((ran.exitCode, '$got'.split('\r\n').first), (0, 'HEAD /x HTTP/1.1'), reason: '${ran.stderr}');
    expect(toCurl(method: 'HEAD', url: 'https://a.test/x', headers: [], body: ''), 'curl -I https://a.test/x');
  }, skip: Platform.isWindows);
}
