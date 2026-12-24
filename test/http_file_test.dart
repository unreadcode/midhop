import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/check.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/take.dart';

const _file = r'''
# Things for the shop
@host = https://{{name}}.test
@name = shop

GET {{host}}/health

### List
# @name ignored
// a remark
GET {{host}}/items
    ?page=1
    &size=20 HTTP/1.1
Accept: application/json
# off: 1
X-Id: {{$guid}}

### Create
< {%
  request.variables.set("a", "b")
%}
@late = 7
POST {{host}}/items
Content-Type: application/json

{
  "n": {{late}},

  "t": "{{unknown}}"
}

> {% client.test("ok", function() {}) %}

###
https://plain.test/x
''';

void main() {
  test('comments of a request stay when it is changed', () {
    const text = '### Mine\nGET https://a.test/ HTTP/2\n# X-Debug: 1\nAccept: */*\n// Cookie: a=b\n';
    final f = HttpFile.parse(text), r = f.requests.single;
    final checked = f.replace(0, r.checking(const [Check.status(CheckHow.equal, '200')]));
    expect(checked, startsWith('$text\n> {%\n'));
    expect(f.replace(0, r.named('Other')), text.replaceFirst('Mine', 'Other'));
    Saved typed(String headers, [String body = '']) =>
        Saved(name: r.name, url: r.url, headers: headers, body: body, files: true);
    expect(f.replace(0, typed('Accept: text/html')), contains('# X-Debug: 1\nAccept: text/html\n// Cookie: a=b\n'));
    expect(f.replace(0, typed('Accept: */*', 'x')), contains('# X-Debug: 1\nAccept: */*\n// Cookie: a=b\n\nx\n'));
    expect(f.replace(0, typed('')), contains('# X-Debug: 1\n// Cookie: a=b\n'));
    final all = f.replace(0, typed('A: 1\nB: 2\nC: 3'));
    expect(HttpFile.parse(all).requests.single.headers, 'A: 1\nB: 2\nC: 3', reason: 'comments hide nothing');
    expect('#'.allMatches(all).length + '//'.allMatches(all).length, 6);
  });

  test('reads what the editors write', () {
    final f = HttpFile.parse(_file), r = f.requests;
    expect(
      [for (final x in r) (x.name, x.method, x.url)],
      [
        ('', 'GET', '{{host}}/health'),
        ('List', 'GET', '{{host}}/items?page=1&size=20'),
        ('Create', 'POST', '{{host}}/items'),
        ('', 'GET', 'https://plain.test/x'),
      ],
    );
    expect(r[1].http1, isTrue);
    expect(r[1].headers, 'Accept: application/json\nX-Id: {{\$guid}}');
    expect(r[2].body, '{\n  "n": {{late}},\n\n  "t": "{{unknown}}"\n}');
    expect(f.variables, {'host': 'https://{{name}}.test', 'name': 'shop', 'late': '7'});
    expect(HttpFile.parse('').requests, isEmpty);
    expect(HttpFile.parse('# @name one\nGET https://a.test').requests.single.name, 'one');
  });

  test('a change leaves the rest of the file alone', () {
    final f = HttpFile.parse(_file), old = f.requests[2];
    final same = f.replace(2, old);
    expect(same, _file);
    final text = f.replace(2, Saved(name: 'New', method: 'PUT', url: old.url, headers: 'A: 1', body: 'x'));
    expect(
      text,
      _file
          .replaceFirst('### Create', '### New')
          .replaceFirst('POST {{host}}/items\nContent-Type: application/json', 'PUT {{host}}/items\nA: 1')
          .replaceFirst(old.body, 'x'),
    );
    final first = HttpFile.parse(f.replace(0, const Saved(name: 'Health', url: 'https://a.test/')));
    expect(first.requests.first.name, 'Health');
    expect(first.requests, hasLength(4));
    expect(first.variables, f.variables);

    // Variables survive the request that they were written above.
    final without = HttpFile.parse(HttpFile.parse(f.remove(2)).remove(0));
    expect([for (final x in without.requests) x.name], ['List', '']);
    expect(without.variables, f.variables);
  });

  test('line ends stay as they are', () {
    final windows = _file.replaceAll('\n', '\r\n'), f = HttpFile.parse(windows);
    expect(f.requests[2].body, contains('"n": {{late}},\n'));
    expect(f.replace(2, f.requests[2]), windows);
    expect(f.add(const Saved(url: 'https://a.test/')).replaceAll('\r\n', ''), isNot(contains('\n')));
    // A form in parts has its own, also in another file.
    const parts = '--b\r\nContent-Disposition: form-data; name="a"\r\n\r\n1\r\n--b--\r\n';
    final back = HttpFile.parse(
      HttpFile.parse('GET https://a.test\n').add(const Saved(method: 'POST', url: 'https://a.test/', body: parts)),
    );
    expect(back.requests.last.body.trimRight(), parts.trimRight());
  });

  test('what cannot be written is refused, not damaged', () {
    final f = HttpFile.parse('');
    for (final r in const [
      Saved(url: 'https://a.test/', body: 'a\n### b'),
      Saved(url: 'https://a.test/', body: 'a\n> {% x %}'),
      Saved(url: 'https://a.test/', body: '< /etc/hosts'),
      Saved(url: 'https://a.test/', body: '\r\n\nx\n### '),
      Saved(url: 'https://a.test/', headers: '# a: b'),
      Saved(url: ''),
      Saved(url: 'https://a.test/ HTTP/1.1'),
      Saved(method: 'get x', url: 'https://a.test/'),
    ]) {
      expect(() => f.add(r), throwsA(isA<NotStorable>()), reason: '${r.method} ${r.url} ${r.headers} ${r.body}');
    }
    const odd = Saved(name: 'a\nb', url: 'https://a.test/?q=# x', headers: 'A: 1\n\nB: 2', body: '\n# no\n// remark');
    final back = HttpFile.parse(f.add(odd)).requests.single;
    expect((back.name, back.url, back.headers, back.body), ('a b', odd.url, 'A: 1\nB: 2', odd.body));
  });

  test('variables are filled in before sending', () async {
    final f = HttpFile.parse(_file);
    final list = await f.ready(f.requests[1], '/none');
    expect(list.url, 'https://shop.test/items?page=1&size=20');
    expect(list.headers, matches(r'X-Id: [0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'));
    expect((await f.ready(f.requests[2], '/none')).body, contains('"n": 7,\n\n  "t": "{{unknown}}"'));
    await expectLater(
      f.ready(const Saved(url: '{{base}}/x', headers: 'A: {{token}}'), '/none'),
      throwsA(isA<MissingVariables>().having((e) => e.names, 'names', ['base', 'token'])),
    );
    final loop = HttpFile.parse('@a = {{b}}\n@b = {{a}}\nGET {{a}}');
    await expectLater(loop.ready(loop.requests.single, '/none'), throwsA(isA<MissingVariables>()));
  });

  test('what stands behind a script that goes is not sent', () {
    for (final (script, bare) in [
      ('client.global.set("t", response.body.t);', (Saved r) => r.taking(const [])),
      (
        'client.test("status", function() { client.assert(response.status === 200); });',
        (Saved r) => r.checking(const []),
      ),
    ]) {
      for (final body in ['', '{"user": "x"}']) {
        for (final gap in ['\n', '\n\n']) {
          final file = HttpFile.parse(
            '### Login\nPOST https://a.test/login\n${body.isEmpty ? '' : '\n$body\n'}\n'
            '> {% $script %}$gap# All below needs t\n\n### Me\nGET https://a.test/me\n',
          );
          final r = file.requests.first, now = bare(r);
          expect(now.same(r), isFalse, reason: script);
          final text = file.replace(0, now), again = HttpFile.parse(text);
          expect(again.requests.first.same(now), isTrue, reason: text);
          expect(text, contains('\n# All below needs t\n'));
          expect(again.replace(0, now), text);
          expect(HttpFile.parse(again.replace(0, r)).requests.first.same(r), isTrue, reason: text);
        }
      }
    }
  });

  test('a line about the answer does not become a header', () {
    const get = '### Get\nGET https://a.test/x', token = Take('t', 't');
    for (final line in ['<> ./r.json', '>> out.json', '>>! out.json', '> x.js']) {
      final script = HttpFile.parse('$get\n\n> {% client.global.set("t", response.body.t); %}\n$line\n');
      expect(script.requests.single.takes, const [token]);
      final body = HttpFile.parse('$get\nA: b\n\nbody\n$line\n'), was = body.requests.single;
      for (final (text, headers) in [
        (script.replace(0, script.requests.single.taking(const [])), ''),
        (body.replace(0, Saved(name: was.name, url: was.url, headers: was.headers, files: true)), 'A: b'),
        ('$get\n$line\n', ''), // what an earlier version wrote
      ]) {
        final back = HttpFile.parse(text).requests.single;
        expect((back.headers, back.body), (headers, ''), reason: text);
        expect(text, contains(line));
      }
      expect(script.replace(0, script.requests.single.taking(const [])), '$get\n\n$line\n');
    }
  });

  test('a new title goes above all that is written for the request', () {
    const own =
        '< {% request.variables.set("sig", "1") %}\n# Needs the VPN\n# @name login\nGET https://a.test/{{sig}}\n';
    final file = HttpFile.parse('@host = a.test\n\n$own');
    final text = file.replace(0, file.requests.single.named('Sign in'));
    expect(text, '@host = a.test\n\n### Sign in\n$own');
    expect(HttpFile.parse(text).scripted(0), isTrue);
  });

  test('a line break at the end of a body is nothing to save', () {
    final file = HttpFile.parse('### A\nPOST https://a.test/a\n\nabc\n\n### B\nGET https://a.test/b\n');
    for (final end in ['\n', '\n\n', ' \n', '\r\n']) {
      final now = Saved(name: 'A', method: 'POST', url: 'https://a.test/a', body: 'abc\ndef$end', files: true);
      final text = file.replace(0, now), again = HttpFile.parse(text);
      expect(again.requests.first.same(now), isTrue, reason: '"$end"');
      expect(again.replace(0, now), text);
      expect(HttpFile.parse(HttpFile.parse('').add(now)).requests.single.same(now), isTrue, reason: 'a new one');
    }
    expect(const Saved(url: 'a', body: 'x').same(const Saved(url: 'a', body: 'x y')), isFalse);
  });

  test('a value that would not be read again is refused', () {
    final file = HttpFile.parse(
      '### A\nGET https://a.test/a\n\n> {%\n    client.log(/\\((\\d+)/.exec(response.body.text)[1]);\n%}\n',
    );
    expect(() => file.replace(0, file.requests.single.taking(const [Take('n', 'count')])), throwsA(isA<NotStorable>()));
  });

  test('a path to a value can be written in several ways', () {
    final file = HttpFile.parse('### A\nGET https://a.test/a\n');
    final now = file.requests.single.taking(const [Take('n', r'$.user["name"]')]);
    final again = HttpFile.parse(file.replace(0, now)).requests.single;
    expect(again.takes.single.path, 'user.name');
    expect(again.same(now), isTrue); // or it would never count as saved
    expect(const Take('n', '[') == const Take('n', ']'), isFalse);
  });

  test('a file that changes meanwhile', () async {
    final dir = Directory.systemTemp.createTempSync('midhop');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/my list.http';
    final missing = await HttpSource.load(path, mayMiss: true);
    expect(missing.error, isEmpty);
    expect((await HttpSource.load(path)).error, isNotEmpty);
    await missing.change(
      to: const Saved(name: 'a', url: 'https://a.test/'),
    );
    File(path).writeAsStringSync('\n### b\nPOST https://b.test/\n\n<@ ./b.json\n', mode: FileMode.append);
    final s = await HttpSource.load(path);
    final [a, b] = s.file.requests;

    File('${dir.path}/b.json').writeAsStringSync(r'{"n": {{$timestamp}}}');
    expect((await s.ready(b)).body, matches(r'^\{"n": \d{10}\}$'));

    // Someone else adds a request in front, so that places move.
    File(path).writeAsStringSync('GET https://new.test/\n\n${File(path).readAsStringSync()}');
    await s.change(
      old: b,
      to: const Saved(name: 'c', url: 'https://c.test/'),
    );
    await s.change(old: a);
    final now = await HttpSource.load(path);
    expect([for (final r in now.file.requests) r.url], ['https://new.test/', 'https://c.test/']);
    await expectLater(s.change(old: b), throwsA(isA<ChangedMeanwhile>()));
    File(path).writeAsBytesSync([0xff, 0xfe]);
    expect((await HttpSource.load(path)).error, 'UTF-8');
    await expectLater(s.change(old: a), throwsA(isA<FileSystemException>()));
    expect(File(path).readAsBytesSync(), [0xff, 0xfe], reason: 'it is not ours to replace');
  });
}
