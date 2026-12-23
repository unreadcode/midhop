import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/client.dart';
import 'package:tapira/engine/environments.dart';
import 'package:tapira/engine/http_file.dart';
import 'package:tapira/engine/take.dart';

import 'fakes.dart';

void main() {
  test('scripts are read, but only what is sure to run', () {
    const script = r'''
      client.test("ok", function() { client.global.set("no", response.body.a); });
      client.global.set("token", response.body.data.token);
      client . global.set('b', response.body["a b"][0].c) // why
      // client.global.set("no", response.body.a);
      /* client.global.set("no", response.body.a); */
      if (response.status === 200) client.global.set("no", response.body.a);
      if (x)
        client.global.set("no", response.body.a);
      if (x) { client.global.set("no", response.body.a); }
      else
        client.global.set("no", response.body.a)
      client.global.set("no", response.body.a + "x");
      client.global.set("no", response.headers.valueOf("a"));
      client.global.set("no", response.body.items.map(i => i.a)); client.global.set("c", response.body)''';
    final takes = takesIn(script);
    expect(
      [for (final (t, _, _) in takes) (t.name, t.path)],
      [('token', 'data.token'), ('b', '["a b"][0].c'), ('c', r'$')],
    );
    expect(script.substring(takes[0].$2, takes[0].$3), 'client.global.set("token", response.body.data.token);');
    for (final broken in ['"', '/*', '(', '`', 'client.global.set("a", response.body.a']) {
      expect(takesIn(broken), isEmpty);
    }
    for (final t in const [Take('a', 'x[2]["%}"]'), Take('a-b', r'$.$x'), Take('ä', 'données["q r"]')]) {
      expect(takesIn(t.script).single.$1.script, t.script);
      expect(t.script, isNot(contains('%}')));
    }
    expect(
      [const Take('', 'a').valid, const Take('a', 'b[*]').valid, const Take('a', 'b[-1]').valid],
      [false, false, false],
    );
  });

  test('a file keeps them, and the rest of its scripts', () {
    const token = Take('token', 'data.token'), id = Take('id', 'items[0].id');
    final f = HttpFile.parse('### Login\nPOST https://a.test/login\n\n{"a": 1}\n\n### Next\nGET https://a.test/\n');
    final with1 = f.replace(0, f.requests[0].taking([token]));
    expect(
      with1,
      '### Login\nPOST https://a.test/login\n\n{"a": 1}\n\n'
      '> {%\n    client.global.set("token", response.body.data.token);\n%}\n\n### Next\nGET https://a.test/\n',
    );
    final g = HttpFile.parse(with1);
    expect(
      [g.requests[0].takes, g.requests[0].body, g.requests[1].takes],
      [
        [token],
        '{"a": 1}',
        isEmpty,
      ],
    );
    expect(g.replace(0, g.requests[0]), with1);
    expect(HttpFile.parse(g.replace(0, g.requests[0].taking([token, id]))).requests[0].takes, [token, id]);
    expect(g.replace(0, g.requests[0].taking([])), HttpFile.parse(with1).replace(0, f.requests[0]));
    expect(HttpFile.parse(g.replace(0, f.requests[0])).requests, hasLength(2));
    expect(g.replace(0, f.requests[0]), isNot(contains('%')));

    // Without a body, and with a script of one's own.
    final own = HttpFile.parse('GET https://a.test/\n> {% client.test("ok", function() {}) %}\n<> 1.json\n');
    expect(own.requests.single.headers, isEmpty);
    final text = own.replace(0, own.requests.single.taking([id])), back = HttpFile.parse(text);
    expect(text, contains('client.test("ok", function() {})\n    client.global.set'));
    expect(text, endsWith('%}\n<> 1.json\n'));
    expect(back.requests.single.takes, [id]);
    expect(back.requests.single.body, isEmpty);
    final gone = back.replace(0, back.requests.single.taking([]));
    expect(gone, allOf(contains('client.test'), isNot(contains('global'))));
    expect(HttpFile.parse(gone).requests, hasLength(1));

    final added = HttpFile.parse('').add(const Saved(url: 'https://a.test/', takes: [token]));
    expect(HttpFile.parse(added).requests.single.takes, [token]);
    expect(() => own.replace(0, own.requests.single.taking(const [Take('a', 'b[*]')])), throwsA(isA<NotStorable>()));
    final windows = with1.replaceAll('\n', '\r\n'), w = HttpFile.parse(windows);
    expect(w.requests[0].takes, [token]);
    expect(w.replace(0, w.requests[0].taking([id])).replaceAll('\r\n', ''), isNot(contains('\n')));
  });

  test('only harmless values are taken', () {
    BodyData json(Object o) => BodyData(utf8.encode(jsonEncode(o)), '');
    expect(takeFrom(json({'a': 'x', 'n': 1, 'b': true}), 'a'), 'x');
    expect(takeFrom(BodyData(utf8.encode('{"n": 12345678901234567890123}'), ''), 'n'), '12345678901234567890123');
    for (final bad in <Object?>[null, {}, [], '{{secret}}', 'a\r\nX-Admin: 1']) {
      expect(takeFrom(json({'a': bad}), 'a'), isNull, reason: '$bad');
    }
    expect(takeFrom(json({'b': 1}), 'a'), isNull);
    expect(takeFrom(BodyData(utf8.encode('<html>'), ''), 'a'), isNull);
    expect(takeFrom(BodyData(utf8.encode('{"a":1}'), 'br'), 'a'), isNull);
  });

  test('they go to the private file of the environment', () async {
    final home = Directory.systemTemp.createTempSync('tapira');
    addTearDown(() => home.deleteSync(recursive: true));
    File('${home.path}/http-client.env.json').writeAsStringSync('{"dev": {"name": "", "host": "h"}}');
    final path = '${home.path}/a.http';
    Future<List<Take>> take(String environment) => takeAll(
      FakeClient(),
      1,
      const [Take('name', 'user.name'), Take('first', 'user.tags[0]'), Take('none', 'user.none')],
      source: path,
      environment: environment,
    );
    expect([for (final t in await take('dev')) t.name], ['none']);
    expect(Environments.near(path).values('dev'), {'name': 'Ada', 'host': 'h', 'first': 'admin'});
    expect(File('${home.path}/http-client.env.json').readAsStringSync(), '{"dev": {"name": "", "host": "h"}}');
    await take('');
    await take('new');
    expect(Environments.near(path).values(Environments.shared)['name'], 'Ada');
    expect(Environments.near(path).names, ['dev', 'new']);
  });
}
