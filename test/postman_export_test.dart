import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/imported.dart';
import 'package:midhop/engine/library.dart';
import 'package:midhop/engine/postman.dart';
import 'package:midhop/engine/postman_export.dart';
import 'package:midhop/engine/request_parts.dart';
import 'package:midhop/engine/take.dart';
import 'package:midhop/engine/upload.dart';

import 'fakes.dart';

PostmanExport _export(String text, {String name = 'Shop'}) =>
    PostmanExport.of(name, HttpFile.parse(text), directory: '/work');

List<Map<String, dynamic>> _items(PostmanExport e) =>
    ((jsonDecode(e.text) as Map<String, dynamic>)['item'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> _request(String text) => _items(_export(text)).single['request'] as Map<String, dynamic>;

/// Fails where the structure is not that of the schema for version 2.1.
void _check(Object? json) {
  void only(Map<String, dynamic> m, Set<String> keys) => expect(m.keys.toSet().difference(keys), isEmpty);
  void fields(Object? list) {
    for (final f in (list! as List).cast<Map<String, dynamic>>()) {
      only(f, {'key', 'value', 'type'});
      expect([f['key'], f['value'], f['type']], everyElement(isA<String>()));
    }
  }

  final top = json! as Map<String, dynamic>;
  only(top, {'info', 'item', 'variable'});
  expect(top['info'], {'name': isA<String>(), 'schema': PostmanExport.schema});
  if (top.containsKey('variable')) fields(top['variable']);
  for (final item in (top['item'] as List).cast<Map<String, dynamic>>()) {
    only(item, {'name', 'event', 'request', 'response', 'protocolProfileBehavior'});
    expect(item['name'], isNotEmpty);
    for (final e in item['event'] as List? ?? const <Object>[]) {
      expect(e, {
        'listen': 'test',
        'script': {'type': 'text/javascript', 'exec': isA<List<dynamic>>()},
      });
    }
    final r = item['request'] as Map<String, dynamic>;
    only(r, {'auth', 'method', 'header', 'body', 'url'});
    fields(r['header']);
    if (r['auth'] case final Map<String, dynamic> auth) {
      expect(auth.keys, ['type', auth['type']]);
      fields(auth[auth['type']]);
    }
    final url = r['url'] as Map<String, dynamic>;
    only(url, {'raw', 'protocol', 'host', 'port', 'path', 'query', 'hash', 'variable'});
    expect(url['host'], isA<List<dynamic>>());
    if (r['body'] case final Map<String, dynamic> body) {
      expect(['raw', 'urlencoded', 'formdata', 'file'], contains(body['mode']));
      only(body, {'mode', body['mode'] as String, if (body['mode'] == 'raw') 'options'});
    }
  }
}

/// The address as Postman puts it together from the parts.
String _joined(Map<String, dynamic> url) => [
  if (url['protocol'] != null) '${url['protocol']}://',
  (url['host'] as List).join('.'),
  if (url['port'] != null) ':${url['port']}',
  if (url['path'] != null) '/${(url['path'] as List).join('/')}',
  if (url['query'] case final List<dynamic> q)
    '?${[for (final p in q.cast<Map<String, dynamic>>()) p['value'] == null ? p['key'] : '${p['key']}=${p['value']}'].join('&')}',
  if (url['hash'] != null) '#${url['hash']}',
].join();

/// Without what does not count: the boundary, and the order of the headers.
Saved _plain(Saved r) {
  final boundary = boundaryOf(headerOf(headerPairs(r.headers), 'Content-Type'));
  String same(String s) => boundary.isEmpty ? s : s.replaceAll(boundary, 'x');
  return Saved(
    name: r.name,
    method: r.method,
    url: r.url,
    headers: (same(r.headers).split('\n')..sort()).join('\n'),
    body: same(r.body),
    http1: r.http1,
    takes: r.takes,
  );
}

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));

  test('there and back', () async {
    final form = multipartText([
      const Pair('标题 "x"', 'Sea\n  two lines'),
      Pair.part(
        'meta',
        '{"a": "{{key}}"}',
        partText(const Pair('meta', '{"a": "{{key}}"}'), type: 'application/json'),
        file: false,
      ),
      const Pair('photo', '/tmp/see bild.png', file: true),
      Pair.part(
        'data',
        '/tmp/a.bin',
        partText(const Pair('data', '/tmp/a.bin', file: true), type: 'image/x-own'),
        file: true,
      ),
      const Pair('empty', ''),
    ], 'midhop-abc');
    final requests = [
      const Saved(name: 'Get', url: 'https://a.test/x'),
      const Saved(url: 'https://a.test/no/name?x={{key}}'),
      const Saved(name: '名字 / "odd" {{x}} \\ 🦊', method: 'PROPFIND', url: '{{baseUrl}}'),
      const Saved(
        name: 'Port',
        url: 'http://{{client.host}}:{{port}}/{{a.b}}/x.y//z/?q=a%20b&q=2&empty=&flag&v={{key}}#at',
      ),
      const Saved(name: 'Six', url: 'http://[::1]:8080/a:b/:id/:id/:other.json?t=:id'),
      const Saved(name: 'User', url: 'https://ada:pw@a.test'),
      const Saved(name: 'Old', url: 'https://a.test/', headers: 'X-A: 1\nX-A: 2\nX-V: {{key}} {{\$guid}}', http1: true),
      const Saved(
        name: 'JSON',
        method: 'POST',
        url: 'https://a.test/',
        headers: 'Authorization: Bearer {{token}}\nContent-Type: application/json; charset=utf-8',
        body: '{\n  "名": "{{key}}",\n\n  "n": {{\$randomInt}}, "t": "{{\$timestamp}} {{\$isoTimestamp}}"\n}',
      ),
      const Saved(name: 'XML', method: 'PUT', url: 'https://a.test/', headers: 'Content-Type: text/xml', body: '<a/>'),
      const Saved(name: 'Bare', method: 'POST', url: 'https://a.test/', body: 'no type'),
      const Saved(name: 'Search', url: 'https://a.test/', headers: 'Content-Type: application/json', body: '{"q": 1}'),
      const Saved(
        name: 'Form',
        method: 'POST',
        url: 'https://a.test/',
        headers: 'Content-Type: application/x-www-form-urlencoded',
        body: 'a+b=c%26d&%E5%90%8D=%2B&v={{key}}&empty=',
      ),
      const Saved(
        name: 'Odd form',
        method: 'POST',
        url: 'https://a.test/',
        headers: 'Content-Type: application/x-www-form-urlencoded',
        body: 'a=100%&b&c=%7B%7Bkey%7D%7D',
      ),
      Saved(
        name: 'Parts',
        method: 'POST',
        url: 'https://a.test/',
        headers: 'Content-Type: multipart/form-data; boundary=midhop-abc\nX-B: 1',
        body: form,
        files: true,
      ),
      const Saved(
        name: 'Mixed',
        method: 'POST',
        url: 'https://a.test/',
        headers: 'Content-Type: multipart/mixed; boundary=b',
        body: '--b\nContent-Type: text/plain\n\nx\n--b--',
      ),
      const Saved(
        name: 'File',
        method: 'PUT',
        url: 'https://a.test/',
        headers: 'Content-Type: image/x-own',
        body: '< /tmp/a b.png',
        files: true,
      ),
      const Saved(name: 'Untyped file', method: 'PUT', url: 'https://a.test/', body: '< /tmp/a.png', files: true),
      Saved(name: 'Basic', url: 'https://a.test/', headers: 'Authorization: ${basicAuth('ada', 'x:y ü')}'),
      const Saved(name: 'Basic words', url: 'https://a.test/', headers: 'Authorization: Basic {{user}} {{password}}'),
      const Saved(name: 'Basic variable', url: 'https://a.test/', headers: 'Authorization: Basic {{encoded}}'),
      Saved(
        name: 'Basic braces',
        url: 'https://a.test/',
        headers: 'Authorization: Basic ${base64.encode(utf8.encode('{{user}}:x'))}',
      ),
      const Saved(name: 'Digest', url: 'https://a.test/', headers: 'Authorization: Digest a="b"'),
      const Saved(
        name: 'Takes',
        url: 'https://a.test/',
        takes: [
          Take('token', 'data.items[0].id'),
          Take('odd', r'["a key"]["it\"s %}"].x'),
          Take('名', '[2]["名-x"]'),
          Take('all', r'$'),
        ],
      ),
    ];
    var text = '@baseUrl = https://{{host}}/v1\n@key = 1 2\n';
    for (final r in requests) {
      text = HttpFile.parse(text).add(r);
    }
    final before = HttpFile.parse(text).requests, out = _export(text);
    expect(before, hasLength(requests.length));
    expect(out.left, isEmpty);
    expect(out.needed, {'client.host', 'port', 'a.b', 'user', 'password', 'encoded', 'host'});
    final json = jsonDecode(out.text) as Map<String, dynamic>;
    _check(json);
    for (final item in _items(out)) {
      final url = (item['request'] as Map)['url'] as Map<String, dynamic>;
      expect(_joined(url), url['raw']);
    }

    final lib = Library('${home.path}/favorites.http', () => const []);
    await lib.load();
    final from = Postman.parse(out.text);
    final (groups, _) = await from.keepIn(lib);
    expect(from.left, isEmpty);
    final after = lib.at(groups.single).file.requests;
    expect(after, hasLength(before.length));
    for (final (i, r) in before.indexed) {
      final a = _plain(r), b = _plain(after[i]);
      expect(
        a.same(b),
        isTrue,
        reason:
            '${r.name}\n${a.url}\n${a.headers}\n${a.body}\n${a.takes.map((t) => t.path)}\n--\n'
            '${b.name}\n${b.url}\n${b.headers}\n${b.body}\n${b.takes.map((t) => t.path)}',
      );
    }
    expect(Environments.near(lib.own).values(Environments.shared), {'baseUrl': 'https://{{host}}/v1', 'key': '1 2'});
  });

  test('what Postman reads', () {
    final r = _request(
      'GET https://api.{{zone.x}}.test:8443/a/:id?x=1&y#z\nAuthorization: Basic ada {{pw}}\nContent-Type: application/json\n\n{}',
    );
    expect(r['url'], {
      'raw': 'https://api.{{zone.x}}.test:8443/a/:id?x=1&y#z',
      'protocol': 'https',
      'host': ['api', '{{zone.x}}', 'test'],
      'port': '8443',
      'path': ['a', ':id'],
      'query': [
        {'key': 'x', 'value': '1'},
        {'key': 'y', 'value': null},
      ],
      'hash': 'z',
      'variable': [
        {'key': 'id', 'value': ':id'},
      ],
    });
    expect(r['auth'], {
      'type': 'basic',
      'basic': [
        {'key': 'username', 'value': 'ada', 'type': 'string'},
        {'key': 'password', 'value': '{{pw}}', 'type': 'string'},
      ],
    });
    expect((r['header'] as List).single, containsPair('key', 'Content-Type'));
    expect(r['body'], {
      'mode': 'raw',
      'raw': '{}',
      'options': {
        'raw': {'language': 'json'},
      },
    });
    final item = _items(
      _export('GET https://a.test/\n\nx\n\n> {%\n  client.global.set("id", response.body.list[0]["a b"]);\n%}\n'),
    ).single;
    expect(item['protocolProfileBehavior'], {
      'disableBodyPruning': true,
      'disabledSystemHeaders': {'content-type': true},
    });
    expect(((item['event'] as List).single as Map)['script'], {
      'type': 'text/javascript',
      'exec': ['const json = pm.response.json();', 'pm.environment.set("id", json.list[0]["a b"]);'],
    });
    // Parts of another kind need the line ends that Midhop would send.
    final mixed = _request('POST https://a.test/\nContent-Type: multipart/mixed\n\n--b\n\nx\n--b--');
    expect((mixed['body'] as Map)['raw'], '--b\r\n\r\nx\r\n--b--\r\n');
    expect(((mixed['header'] as List).single as Map)['value'], 'multipart/mixed; boundary=b');
  });

  test('names of variables', () {
    final out = _export(
      '@own = 1\n\n### a\nGET https://a.test/{{ own }}/{{ mine }}/{{\$shared common}}/{{\$shared own}}\n'
      'A: {{\$uuid}} {{\$random.uuid}} {{\$randomInt 1 10}} {{\$randomCity}} {{\$processEnv HOME}} {{later}}\n\n'
      '> {% client.global.set("later", response.body.x) %}\n',
    );
    expect(out.needed, {'mine', 'common'});
    expect(out.left, {
      LeftOut.variable: {r'$shared own', r'$randomInt 1 10', r'$processEnv HOME'},
    });
    final r = _items(out).single['request'] as Map;
    expect((r['url'] as Map)['raw'], r'https://a.test/{{own}}/{{mine}}/{{common}}/{{$shared own}}');
    expect(((r['header'] as List).single as Map)['value'], startsWith(r'{{$guid}} {{$guid}} {{$randomInt 1 10}}'));
  });

  test('what cannot be brought along', () {
    final parts =
        'POST https://a.test/\nContent-Type: multipart/form-data; boundary=b\n\n'
        '--b\nContent-Disposition: form-data; name="a"\n\n<@ ./a.txt\n'
        '--b\nContent-Disposition: form-data; name="f"; filename="f.png"\nContent-Type: image/png\n\n< ./f.png\n--b--\n';
    final out = _export(
      '### socket\nWEBSOCKET {{ws}}/x\n\n### socket 2\nGET wss://a.test/\n\n'
      '### before\n< {%\n  request.variables.set("a", "1")\n%}\nGET https://a.test/\n\n'
      '### after\nGET https://a.test/\n\n> {%\n  client.global.set("x", response.body.x);\n  client.log("x");\n%}\n\n'
      '### script\nGET https://a.test/\n\n> ./after.js\n\n'
      '### note\nGET https://a.test/\n\n> {%\n  // only a note\n  client.global.set("y", response.body.y); // here\n  /* and\n one */\n%}\n\n'
      '### near\nPUT https://a.test/\n\n< ../b c.png\n\n### where\nPUT https://a.test/\n\n< {{dir}}/b.png\n\n'
      '### filled\nPUT https://a.test/\n\n<@ /tmp/a.json\n\n### parts\n$parts\n'
      '### other name\n${parts.replaceAll('<@ ./a.txt', 'a').replaceAll('"f.png"', '"g.png"')}\n'
      '### related\n${parts.replaceAll('form-data;', 'related;')}',
    );
    expect(out.left, {
      LeftOut.request: {'socket', 'socket 2'},
      LeftOut.script: {'before', 'after', 'script'},
      LeftOut.body: {'filled', 'parts', 'other name', 'related'},
      LeftOut.file: {'near', 'where', 'parts', 'other name'},
    });
    _check(jsonDecode(out.text));
    final all = {for (final i in _items(out)) i['name']: (i['request'] as Map)['body'] as Map?};
    expect(all.keys, hasLength(10));
    expect(all['near'], {
      'mode': 'file',
      'file': {'src': '/b c.png'},
    });
    expect(all['filled'], isNull);
    expect(all['related'], isNull);
    expect(all['parts']!['formdata'], [
      {'key': 'f', 'src': '/work/f.png', 'type': 'file'},
    ]);
    expect(all['note'], isNull);
  });

  test('a file that cannot be written stays as it was', () async {
    final out = _export('GET https://a.test/');
    final path = '${home.path}/a.json';
    File(path).writeAsStringSync('old');
    await out.save(path);
    expect(File(path).readAsStringSync(), out.text);
    final folder = Directory('${home.path}/taken')..createSync();
    await expectLater(out.save(folder.path), throwsA(isA<FileSystemException>()));
    await expectLater(out.save('${home.path}/none/a.json'), throwsA(isA<FileSystemException>()));
    expect([for (final f in home.listSync()) f.path.split('/').last]..sort(), ['a.json', 'taken']);
  });

  testWidgets('from the menu of a group', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final group = File('${home.path}/Shop %2f One.http')
      ..writeAsStringSync('### Log in\nGET https://{{host}}/\n\n### Live\nWEBSOCKET wss://a.test/ws\n');
    File('${home.path}/${Environments.privateName}').writeAsStringSync('{"Dev": {"host": "secret.test"}}');
    String? path = '${home.path}/out.json', asked;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('midhop/window'), (call) async {
      if (call.method != 'pickSave') return null;
      asked = call.arguments as String;
      return path;
    });
    Future<void> settle() async {
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    Future<void> export() async {
      await tester.tap(find.text('Shop / One'), buttons: kSecondaryButton);
      await settle();
      await tester.tap(find.text('Export for Postman…'));
      await settle();
    }

    await pump(
      tester,
      FakeSession([record(1, 200)], home: home.path),
      const Locale('en'),
      Brightness.dark,
      const Size(1280, 800),
    );
    await tester.tap(tip('API requests'));
    await settle();
    await export();
    expect(asked, 'Shop - One.postman_collection.json');
    expect(find.text('Saved to out.json · Not brought along'), findsOneWidget);
    expect(find.text('WebSocket requests'), findsOneWidget);
    expect(find.text('Variables to set in Postman'), findsOneWidget);
    expect(find.text('host'), findsOneWidget);
    final text = File(path).readAsStringSync();
    expect(text, contains('"name": "Shop / One"'));
    expect(text, isNot(contains('secret')));
    await tester.tap(find.text('Close').last);
    await settle();

    // As the file is now, not as it was read.
    group.writeAsStringSync('### New\nGET https://a.test/\n');
    path = '${home.path}/two.json';
    await export();
    expect(find.text('Saved to $path'), findsOneWidget);
    expect(File(path).readAsStringSync(), contains('"name": "New"'));

    path = '${home.path}/none/x.json';
    await export();
    expect(find.textContaining('none/x.json'), findsOneWidget);
    path = null; // cancelled
    await export();
    expect(find.textContaining('none/x.json'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  });
}
