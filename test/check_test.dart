import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/check.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/format.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/take.dart';
import 'package:midhop/engine/written.dart';

import 'fakes.dart';

const _odd = [
  'x',
  '',
  ' ',
  '"',
  "'",
  r'\',
  r'\"',
  r'\\',
  'a%}b',
  '%}',
  r'\%}',
  '> {% %}',
  '### x',
  'a\nb',
  'a\r\nb',
  '\t',
  '`\${x}`', //
  '数据 🎉', '\u2028\u2029\u0000', '\ud800', '// no', '/* no', '*/', '); });', '", "msg"); });', "', 'y", '{{name}}',
];

class _Client extends FakeClient {
  _Client(this.data);
  final BodyData data;

  @override
  Future<BodyData> body(int id, {required bool response, required int limit}) async => data;
}

Detail _answer({int status = 200, String headers = '', int size = 1, String truncated = ''}) => Detail.fromJson({
  'id': 1,
  'kind': 'http',
  'url': 'https://a.test/',
  'status': status,
  'resp_header': headers,
  'done': true,
  'duration_us': 1,
  'req': {'size': 0, 'stored': 0},
  'resp': {'size': size, 'stored': size, 'truncated': truncated},
});

void main() {
  final all = [
    const Check.status(CheckHow.equal, '404'),
    const Check.status(CheckHow.below, '400'),
    for (final v in _odd) ...[
      if (v.isNotEmpty) Check.header('X-A', CheckHow.equal, v),
      Check.json('data.name', CheckHow.equal, v),
      if (v.isNotEmpty) Check.header("x-'%", CheckHow.contains, v),
      if (v.isNotEmpty) Check.json('data.items[0]', CheckHow.contains, v),
      Check.json('a[${jsonEncode(v)}][2]', CheckHow.exists),
    ],
    const Check.json(r'$', CheckHow.exists),
    const Check.json(r'$.$x.données', CheckHow.exists),
  ];

  test('every check is read as it was written', () {
    expect(
      const Check.json('data.name', CheckHow.equal, 'x').script,
      r'client.test("data.name is \"x\"", function() { client.assert(String(response.body.data.name) === "x"); });',
    );
    expect(
      const Check.status(CheckHow.equal, '200').script,
      'client.test("status is 200", function() { client.assert(response.status === 200); });',
    );
    for (final c in all) {
      expect(c.valid, isTrue, reason: c.script);
      expect(c.script, allOf(isNot(contains('%}')), isNot(contains('\n')), isNot(contains('\u2028'))));
      final (back, from, to) = checksIn(c.script).single;
      expect(back, c);
      expect((back.of, back.how, from, to), (c.of, c.how, 0, c.script.length));
      if (c.of != CheckOf.json || c.how != CheckHow.exists) expect(back.value, c.value);
    }
    expect({for (final c in all) c.script.split(', function').first}, hasLength(all.length), reason: 'names differ');
  });

  test('only what is sure to run is a check', () {
    const yes = r'''
      client.test('mine', function () {
          client.assert(response.status === 200, "Not \"OK\"")
      })
      client.test("b", function(){client.assert(response.headers.valueOf('A').indexOf('b') >= 0);}); // why
      client.assert(true); client.test("c", function() { client.assert(response.body["a b"][0] !== undefined); })''';
    expect(
      [for (final (c, _, _) in checksIn(yes)) c],
      const [
        Check.status(CheckHow.equal, '200'),
        Check.header('A', CheckHow.contains, 'b'),
        Check.json('["a b"][0]', CheckHow.exists),
      ],
    );
    const is200 = 'client.test("a", function() { client.assert(response.status === 200); });';
    expect(checksIn(is200), hasLength(1));
    for (final no in [
      '// $is200',
      '/* $is200 */',
      'if (x) $is200',
      'if (x)\n $is200',
      'x &&\n $is200',
      'function f() { $is200 }',
      is200.replaceFirst('200)', '200 && x)'),
      is200.replaceFirst('200)', '200, x)'),
      is200.replaceFirst('===', '!=='),
      is200.replaceFirst('200', '20'),
      is200.replaceFirst('200);', '200); more();'),
      is200.replaceFirst('function()', '() =>'),
      is200.replaceFirst('function()', 'function(x)'),
      is200.replaceFirst('{ client', '{ /* why */ client'),
      is200.replaceFirst('});', '}, 1);'),
      is200.replaceFirst('"a"', 'name'),
      is200.substring(0, 60),
      'client.assert(response.status === 200);',
      'client.test("a", function() { client.assert(String(response.body.a.b()) === "x"); });',
      'client.test("a", function() { client.assert(String(response.body.a).indexOf("") >= 0); });',
    ]) {
      expect(checksIn(no), isEmpty, reason: no);
    }
    for (final c in const [
      Check.status(CheckHow.equal, ''),
      Check.status(CheckHow.equal, '2xx'),
      Check.status(CheckHow.contains, '200'),
      Check.header('', CheckHow.equal, 'x'),
      Check.header('a b', CheckHow.equal, 'x'),
      Check.header('a', CheckHow.contains, ''),
      Check.header('a', CheckHow.equal, ''),
      Check.json('', CheckHow.exists),
      Check.json('a[*]', CheckHow.exists),
      Check.json('a[-1]', CheckHow.exists),
    ]) {
      expect(c.valid, isFalse);
      expect(() => HttpFile.parse('').add(Saved(url: 'https://a.test/', checks: [c])), throwsA(isA<NotStorable>()));
    }
  });

  test('a file keeps them, with any line ends', () {
    const token = Take('token', 'data.token');
    for (final eol in ['\n', '\r\n']) {
      final f = HttpFile.parse(
        '### Login\nPOST https://a.test/login\n\n{"a": 1}\n\n### Next\nGET https://a.test/\n'.replaceAll('\n', eol),
      );
      final text = f.replace(0, f.requests[0].checking(all)), g = HttpFile.parse(text);
      expect(g.requests, hasLength(2));
      expect(g.requests[0].checks, all);
      expect(g.requests[0].body, '{"a": 1}');
      expect(g.requests[1].checks, isEmpty);
      expect(text.replaceAll(eol, ''), isNot(contains('\n')));
      expect(g.replace(0, g.requests[0]), text);
      expect(g.replace(0, f.requests[0]), f.replace(0, f.requests[0]), reason: 'nothing is left');
      final both = g.replace(0, g.requests[0].taking([token]));
      expect(HttpFile.parse(both).requests[0].takes, [token]);
      expect(HttpFile.parse(both).requests[0].checks, all);
      expect(HttpFile.parse(both).requests, hasLength(2));
    }
    final added = HttpFile.parse('').add(Saved(url: 'https://a.test/', takes: const [token], checks: all));
    expect('> {%'.allMatches(added.replaceAll('"> {%', '')).length, greaterThan(0));
    expect(HttpFile.parse(added).requests.single.takes, [token]);
    expect(HttpFile.parse(added).requests.single.checks, all);
    expect(HttpFile.parse(added).requests.single.same(HttpFile.parse(added).requests.single.named('')), isTrue);
  });

  test('takes, checks and scripts of others leave each other alone', () {
    const head = 'GET https://a.test/\n\n> {%';
    const ok = Check.status(CheckHow.equal, '200'), id = Check.json('data.id', CheckHow.exists);
    const text =
        '$head\n    // about the status\n'
        '    client.test("My \'own\' words", function () {\n        client.assert(response.status === 200, "oh");\n    });\n'
        '    client.global.set("t", response.body.t); // the token\n'
        '    if (response.status === 200) { client.log("hi"); }\n'
        '    client.test("x", function() { client.assert(response.body.data.id !== undefined); }); client.log("%");\n'
        '%}\n\n> {% client.log("second") %}\n<> 1.json\n';
    final f = HttpFile.parse(text), r = f.requests.single;
    expect(r.checks, [ok, id]);
    expect(r.takes.single.name, 't');
    String checking(List<Check> checks) => f.replace(0, r.checking(checks));
    List<Check> of(String text) => HttpFile.parse(text).requests.single.checks;

    const other = Check.json('data.id', CheckHow.equal, '7');
    expect(
      checking([ok, other]),
      text.replaceFirst(
        'client.test("x", function() { client.assert(response.body.data.id !== undefined); });',
        other.script,
      ),
    );
    expect(
      checking([id]),
      text.replaceFirst(RegExp(r'\n    client\.test\("My.*?\}\);', dotAll: true), ''),
      reason: 'the other one keeps its words',
    );
    expect(
      checking([]),
      allOf(contains('about the status'), contains('// the token'), contains('client.log("hi")'), contains('log("%")')),
    );
    expect(checking([]), isNot(contains('client.test')));
    expect(checking([ok, id, other]), text.replaceFirst('log("%");\n', 'log("%");\n    ${other.script}\n'));
    for (final next in [
      [id, ok],
      [other, ok, id],
      [ok, other, id],
      [other, other],
      [id, other, ok],
      [other],
    ]) {
      final now = checking(next);
      expect(of(now), next);
      expect(HttpFile.parse(now).requests.single.takes, r.takes);
      expect(
        now,
        allOf(contains('// the token'), contains('client.log("hi")'), endsWith('client.log("second") %}\n<> 1.json\n')),
      );
    }

    final untaken = f.replace(0, r.taking([]));
    expect(untaken, text.replaceFirst('client.global.set("t", response.body.t);', ''));
    expect(f.replace(0, r.taking([]).checking([])), isNot(contains('client.test')));
  });

  test('taking out a statement does not hide the next in a comment', () {
    const is200 = Check.status(CheckHow.equal, '200');
    final f = HttpFile.parse(
      'GET https://a.test/\n\n> {%\n// both\nclient.global.set("a", response.body.a); ${is200.script}\n%}\n',
    );
    final now = HttpFile.parse(f.replace(0, f.requests.single.taking([]))).requests.single;
    expect(now.takes, isEmpty);
    expect(now.checks, [is200]);
  });

  test('nothing is added where it would not count', () {
    for (final script in ['if (x) {', 'if (x)', '/* open', 'f(`']) {
      final text = 'GET https://a.test/\n\n> {%\n$script\n%}\n', f = HttpFile.parse(text);
      expect(
        () => f.replace(0, f.requests.single.checking(const [Check.status(CheckHow.equal, '200')])),
        throwsA(isA<NotStorable>()),
        reason: script,
      );
      expect(f.replace(0, f.requests.single), text);
    }
  });

  test('an answer is compared', () async {
    Future<Checked> check(Check c, Object? body, {Detail? d}) async {
      final bytes = body is Uint8List ? body : utf8.encode(body is String ? body : jsonEncode(body));
      return (await checkAnswer(_Client(BodyData(bytes, '')), d ?? _answer(size: bytes.length), [c])).single;
    }

    Future<void> value(String json, CheckHow how, String wanted, bool held, [Lack? lack]) async {
      final c = await check(Check.json('a', how, wanted), '{"a": $json}');
      expect((c.held, c.lack), (held, lack), reason: '$json ${how.name} $wanted');
    }

    const equal = CheckHow.equal, contains_ = CheckHow.contains, exists = CheckHow.exists;
    await value('"x"', equal, 'x', true);
    await value('"x"', equal, 'X', false);
    await value('"\\u00e9\\""', equal, 'é"', true);
    await value('""', equal, '', true);
    await value('12345678901234567890', equal, '12345678901234567890', true);
    await value('12345678901234567890', equal, '12345678901234567891', false);
    await value('9007199254740993', equal, '9007199254740992', false);
    await value('10.50', equal, '10.5', true);
    await value('1e2', equal, '100', true);
    await value('100', equal, '1', false);
    await value('-0.0', equal, '0', true);
    await value('-1', equal, '1', false);
    await value('"1.0"', equal, '1', false);
    await value('7', equal, '007', false);
    await value('1e99999999999999999999', equal, '1', false);
    await value('true', equal, 'true', true);
    await value('null', equal, 'null', true);
    await value('null', exists, '', true);
    await value('{}', exists, '', true);
    await value('[1]', equal, '1', false, Lack.notSimple);
    await value('"abc"', contains_, 'bc', true);
    await value('"abc"', contains_, 'B', false);
    await value('1234', contains_, '23', true);
    for (final how in [exists, equal, contains_]) {
      expect((await check(Check.json('b', how, 'undefined'), {'a': 1})).lack, Lack.missing);
    }

    const a = Check.json('a', exists);
    expect((await check(a, '<html>')).lack, Lack.notJson);
    expect((await check(a, '{"a": 1')).lack, Lack.notJson);
    expect((await check(a, '')).lack, Lack.missing);
    expect((await check(a, Uint8List.fromList([0, 1, 2, 255]))).lack, Lack.notText);
    expect(
      (await check(a, Uint8List.fromList([...utf8.encode('{"a":"'), 0xff, ...utf8.encode('"}')]))).lack,
      Lack.notText,
    );
    expect((await check(a, '{"a": "${'x' * editLimit}"}')).lack, Lack.cut);
    expect((await check(a, '{"a": 1}', d: _answer(truncated: 'queue'))).lack, Lack.cut);
    expect((await checkAnswer(_Client(BodyData(utf8.encode('{"a":1}'), 'br')), _answer(), [a])).single.problem, 'br');
    final gone = (await checkAnswer(FakeClient()..evicted = true, _answer(), [a, const Check.status(equal, '200')]));
    expect([for (final c in gone) (c.held, c.lack)], [(false, Lack.unreadable), (true, null)]);

    expect((await check(const Check.status(equal, '404'), '', d: _answer(status: 404))).held, isTrue);
    expect((await check(const Check.status(CheckHow.below, '400'), '', d: _answer(status: 400))).held, isFalse);
    expect((await check(const Check.status(CheckHow.below, '400'), '', d: _answer(status: 0))).lack, Lack.missing);
    final d = _answer(headers: ':status: 200\r\nX-A: one\r\nx-a: two\r\n');
    expect((await check(const Check.header('x-A', equal, 'one'), '', d: d)).held, isTrue);
    expect((await check(const Check.header('x-A', equal, 'two'), '', d: d)).found, 'one');
    expect((await check(const Check.header('x-b', contains_, 'null'), '', d: d)).lack, Lack.missing);
  });

  test('what is shown of a value is short and harmless', () async {
    final body = BodyData(utf8.encode(jsonEncode({'a': 'x\n\u202e${'🎉' * 5000}'})), '');
    final c = (await checkAnswer(_Client(body), _answer(), const [Check.json('a', CheckHow.equal, 'y')])).single;
    expect(c.found, 'x  ${'🎉' * 197}…');
  });

  test('they are written down with what was typed', () {
    final w = Written(method: 'GET', url: '', checks: [...all, const Check.json('a..', CheckHow.equal, ' x ')]);
    final j = jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>, back = Written.fromJson(j);
    expect(back.same(w), isTrue);
    expect((back.checks.last.at, back.checks.last.value), ('a..', ' x '));
    expect(Written.fromJson({...j, 'checks': <Object>[]}).same(w), isFalse);
    expect(Written.fromJson({...j}..remove('checks')).checks, isEmpty);
    expect(
      Written.fromJson({
        ...j,
        'checks': [
          ['later', 'a', 'b', 'c'],
          1,
        ],
      }).checks,
      isEmpty,
    );
    final r = Saved(url: 'https://a.test/', checks: all);
    expect(savedFromJson(jsonDecode(jsonEncode(savedToJson(r))) as Map<String, dynamic>).same(r), isTrue);
  });
}
