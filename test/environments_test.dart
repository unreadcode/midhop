import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/environments.dart';
import 'package:tapira/engine/http_file.dart';

void main() {
  late Directory home;
  setUp(() {
    home = Directory.systemTemp.createTempSync('tapira');
    Directory('${home.path}/api/deep').createSync(recursive: true);
    Directory('${home.path}/api/.git').createSync();
  });
  tearDown(() => home.deleteSync(recursive: true));
  File at(String path) => File('${home.path}/$path');
  final http = '${Directory.systemTemp.path}/x.http';

  const public = '''
{
  "\$shared": {"v": "v1", "who": "all"},
  "dev": {"host": "localhost:3000", "n": 1, "client": {"id": 7}, "token": ""},
  "prod": {"host": "api.test"}
}''';

  test('values come from the nearest files, the private ones first', () async {
    at('http-client.env.json').writeAsStringSync('{"outside": {}}');
    expect(Environments.near(at('api/deep/a.http').path).names, isEmpty, reason: 'beyond the repository');
    at('api/http-client.env.json').writeAsStringSync(public);
    at('api/deep/http-client.private.env.json').writeAsStringSync('{"dev": {"token": "s3cret"}, "mine": {}}');
    final e = Environments.near(at('api/deep/a.http').path);
    expect(e.names, ['dev', 'prod', 'mine']);
    expect(e.values('dev'), {'host': 'localhost:3000', 'n': '1', 'client.id': '7', 'token': 's3cret'});
    expect(e.values('none'), isEmpty);
  });

  test('requests get the values of the environment', () async {
    at('api/http-client.env.json').writeAsStringSync(public);
    final file = at('api/a.http')
      ..writeAsStringSync(
        '@host = in.file\n@who = file\n@base = https://{{host}}/{{v}}\n\n'
        'GET {{base}}/{{who}}\nX: {{\$shared who}} {{\$guid}}\n\n{{n}} {{unknown}}\n',
      );
    final s = await HttpSource.load(file.path), r = s.file.requests.single;
    final none = await s.ready(r), dev = await s.ready(r, 'dev'), prod = await s.ready(r, 'prod');
    expect((none.url, none.body), ('https://in.file/v1/file', '{{n}} {{unknown}}'));
    expect((dev.url, dev.body), ('https://localhost:3000/v1/file', '1 {{unknown}}'));
    expect(prod.url, 'https://api.test/v1/file');
    expect(prod.headers, matches(r'^X: all [0-9a-f-]{36}$'));
    expect(s.file.fill(r.headers, {}, shared: {'who': 'x'}, show: true), r'X: x {{$guid}}');
    await expectLater(s.ready(const Saved(url: '{{n}}'), 'prod'), throwsA(isA<MissingVariables>()));

    for (final bad in ['{"a": ', '[1]']) {
      at('api/http-client.private.env.json').writeAsStringSync(bad);
      await expectLater(s.ready(r), throwsA(isA<BadEnvironments>()));
      expect(Environments.near(file.path).names, isEmpty);
      expect(() => Environments.near(file.path).save([]), throwsA(isA<BadEnvironments>()));
    }
  });

  test('saving keeps what cannot be edited, and splits private values off', () {
    final file = at('api/http-client.env.json')..writeAsStringSync(public);
    final private = at('api/http-client.private.env.json');
    Environments now() => Environments.near(at('api/deep/a.http').path);
    now().save(now().toEdit());
    expect((file.readAsStringSync(), private.existsSync()), (public, false), reason: 'nothing changed');

    final [shared, dev, _] = now().toEdit();
    expect(dev.values.map((v) => (v.name, v.value)), [('host', 'localhost:3000'), ('n', '1'), ('token', '')]);
    now().save([
      shared,
      Environment('local', was: 'dev', [
        EnvironmentValue('host', 'localhost:4000'),
        dev.values[1],
        EnvironmentValue('token', 'abc', private: true),
        EnvironmentValue('new', 'ä'),
      ]),
      Environment('empty', []),
    ]);
    expect(file.readAsStringSync(), '''
{
  "\$shared": {
    "v": "v1",
    "who": "all"
  },
  "local": {
    "host": "localhost:4000",
    "n": 1,
    "client": {
      "id": 7
    },
    "new": "ä"
  },
  "empty": {}
}
''');
    expect(private.readAsStringSync(), '{\n  "local": {\n    "token": "abc"\n  }\n}\n');
  });

  test('nothing is overwritten or written wrongly', () {
    final file = at('api/http-client.env.json')..writeAsStringSync(public);
    final e = Environments.near(at('api/a.http').path), list = e.toEdit();
    file.writeAsStringSync('{}');
    expect(() => e.save([...list, Environment('x', [])]), throwsA(isA<ChangedMeanwhile>()));
    expect(file.readAsStringSync(), '{}');
    void refused(List<Environment> list, EnvironmentProblem p) => expect(
      () => Environments.near(at('api/a.http').path).save(list),
      throwsA(isA<EnvironmentError>().having((e) => e.problem, 'problem', p)),
    );
    EnvironmentValue v(String name, {bool private = false}) => EnvironmentValue(name, '', private: private);
    refused([Environment('', [])], EnvironmentProblem.noName);
    refused([Environment('a', []), Environment('a', [])], EnvironmentProblem.sameName);
    for (final name in ['', 'a b', r'$x', 'a}']) {
      refused([
        Environment('a', [v(name)]),
      ], EnvironmentProblem.badVariable);
    }
    refused([
      Environment('a', [v('b'), v('b')]),
    ], EnvironmentProblem.sameVariable);
    Environments.near(at('api/a.http').path).save([
      Environment('a', [v('b'), v('b', private: true)]),
    ]);
    expect(Environments.near(http).bad, isEmpty);
  });
}
