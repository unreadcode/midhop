import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/imported.dart';
import 'package:midhop/engine/library.dart';
import 'package:midhop/engine/postman.dart';
import 'package:midhop/engine/upload.dart';

import 'fakes.dart';

const _schema = 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json';

Map<String, Object?> _item(String name, Map<String, Object?> request, [List<String>? test]) => {
  'name': name,
  'request': request,
  'response': const <Object>[],
  if (test != null)
    'event': [
      {
        'listen': 'test',
        'script': {'type': 'text/javascript', 'exec': test},
      },
    ],
};

Map<String, Object?> _field(String key, Object? value) => {'key': key, 'value': value, 'type': 'string'};

String _collection(List<Object> items, {Object? auth, List<Object> variables = const []}) => jsonEncode({
  'info': {'name': 'Shop', 'schema': _schema},
  'item': items,
  'auth': ?auth,
  'variable': variables,
});

final _shop = _collection(
  [
    _item(
      'Log in',
      {
        'method': 'POST',
        'auth': {'type': 'noauth'},
        'header': [
          {'key': 'X-Off', 'value': '1', 'disabled': true},
          _field('X-Id', r'{{$randomUUID}}'),
        ],
        'body': {
          'mode': 'raw',
          'raw': '{\r\n  "user": "{{user name}}"\r\n}',
          'options': {
            'raw': {'language': 'json'},
          },
        },
        'url': {
          'raw': '{{baseUrl}}/login',
          'host': ['{{baseUrl}}'],
          'path': ['login'],
        },
      },
      ['const j = pm.response.json();', 'pm.environment.set("token", j.data.token);', ''],
    ),
    {
      'name': 'Items',
      'item': [
        _item('One', {
          'method': 'GET',
          'header': <Object>[],
          'url': {
            'raw': '{{baseUrl}}/items/:id/:part?q=a b&lang=中&x=1',
            'query': [
              _field('q', 'a b'),
              _field('lang', '中'),
              {'key': 'x', 'value': '1', 'disabled': true},
            ],
            'variable': [_field('id', '7'), _field('part', '')],
          },
        }),
        {
          'name': 'Photos',
          'auth': {
            'type': 'apikey',
            'apikey': [_field('key', 'k'), _field('value', '{{key}}'), _field('in', 'query')],
          },
          'item': [
            _item(
              'Upload',
              {
                'method': 'POST',
                'header': <Object>[],
                'body': {
                  'mode': 'formdata',
                  'formdata': [
                    {'key': 'title', 'value': 'Sea', 'type': 'text'},
                    {'key': 'meta', 'value': '{}', 'type': 'text', 'contentType': 'application/json'},
                    {'key': 'photo', 'type': 'file', 'src': '/tmp/sea.png'},
                    {'key': 'other', 'type': 'file', 'src': 'near.txt'},
                  ],
                },
                'url': 'shop.test/photos',
              },
              ['pm.test("ok", () => pm.response.to.have.status(200));'],
            ),
          ],
        },
        {'name': 'Empty', 'item': <Object>[]},
      ],
    },
    _item('Form', {
      'method': 'PUT',
      'body': {
        'mode': 'urlencoded',
        'urlencoded': [_field('a b', 'c&d'), _field('v', '{{key}}')],
      },
      'url': 'https://shop.test/form',
    }),
    _item('Graph', {
      'method': 'POST',
      'auth': {
        'type': 'basic',
        'basic': [_field('username', 'ada'), _field('password', 'x:y')],
      },
      'body': {
        'mode': 'graphql',
        'graphql': {'query': 'query (\$id: ID) {\n  a(id: \$id)\n}', 'variables': '{"id": {{id}}}'},
      },
      'url': 'https://shop.test/graphql',
    }),
    _item('Signed', {
      'method': 'GET',
      'auth': {'type': 'awsv4', 'awsv4': <Object>[]},
      'url': r'https://shop.test/{{$randomCity}}',
    }),
    _item('Literal', {
      'method': 'POST',
      'body': {'mode': 'raw', 'raw': '< /etc/hosts'},
      'url': 'https://shop.test/',
    }),
  ],
  auth: {
    'type': 'bearer',
    'bearer': [_field('token', '{{token}}')],
  },
  variables: [
    _field('baseUrl', 'http://127.0.0.1:1'),
    _field('user name', 'ada'),
    _field('key', '1'),
    _field('later', ''),
  ],
);

void main() {
  late Directory home;
  late Library lib;
  setUp(() {
    home = Directory.systemTemp.createTempSync('midhop');
    lib = Library('${home.path}/favorites.http', () => const []);
  });
  tearDown(() => home.deleteSync(recursive: true));
  Environments env() => Environments.near(lib.own);

  test('a query that a file cannot hold is imported as JSON', () async {
    await lib.load();
    Object item(String name, String query) => {
      'name': name,
      'request': {
        'method': 'POST',
        'url': 'https://a.test/',
        'body': {
          'mode': 'graphql',
          'graphql': {'query': query, 'variables': '{"n": 1}'},
        },
      },
    };
    const query = '{ a }\n\n### fragments\nfragment F on X { b }';
    final from = Postman.parse(
      jsonEncode({
        'info': {'name': 'G', 'schema': 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json'},
        'item': [item('Odd', query), item('Plain', '{ a }')],
      }),
      directory: '/',
    );
    await from.keepIn(lib);
    final [odd, plain] = lib.groups.single.file.requests;
    expect((odd.method, plain.method), ('POST', 'GRAPHQL'));
    expect(jsonDecode(odd.body), {
      'query': query,
      'variables': {'n': 1},
    });
  });

  test('a collection becomes groups', () async {
    await lib.load();
    final from = Postman.parse('\ufeff$_shop', directory: '/exports');
    final (groups, environment) = await from.keepIn(lib);
    expect(environment, isEmpty);
    expect([for (final g in groups) Library.nameOf(g)], ['Shop', 'Shop / Items', 'Shop / Items / Photos']);
    expect(from.count, 6);
    expect(from.left, {
      LeftOut.request: {'Literal'},
      LeftOut.auth: {'Signed'},
      LeftOut.script: {'Upload'},
      LeftOut.file: {'Upload'},
      LeftOut.variable: {r'$randomCity'},
    });
    expect(env().values(Environments.shared), {'baseUrl': 'http://127.0.0.1:1', 'user_name': 'ada', 'key': '1'});

    final [login, form, graph, signed] = lib.at(groups[0]).file.requests;
    expect((login.name, login.method, login.url), ('Log in', 'POST', '{{baseUrl}}/login'));
    expect(login.headers, 'X-Id: {{\$guid}}\nContent-Type: application/json');
    expect(login.body, '{\n  "user": "{{user_name}}"\n}');
    expect((login.takes.single.name, login.takes.single.path), ('token', 'data.token'));
    expect(form.headers, 'Content-Type: application/x-www-form-urlencoded\nAuthorization: Bearer {{token}}');
    expect(form.body, 'a+b=c%26d&v={{key}}');
    expect(graph.headers, contains('Authorization: Basic ${base64.encode(utf8.encode('ada:x:y'))}'));
    expect((graph.method, graph.body), ('GRAPHQL', 'query (\$id: ID) {\n  a(id: \$id)\n}\n\n{"id": {{id}}}'));
    expect(signed.headers, isEmpty);

    final one = lib.at(groups[1]).file.requests.single;
    expect(one.url, '{{baseUrl}}/items/7/{{part}}?q=a%20b&lang=%E4%B8%AD');
    expect(one.headers, 'Authorization: Bearer {{token}}');
    await expectLater(
      lib.at(groups[1]).ready(one),
      throwsA(isA<MissingVariables>().having((e) => e.names, 'names', ['part', 'token'])),
    );

    final upload = await lib.at(groups[2]).ready(lib.at(groups[2]).file.requests.single);
    expect(upload.url, 'http://shop.test/photos?k=1');
    expect([for (final p in upload.pieces) p.file], ['', '/tmp/sea.png', '', '/exports/near.txt', '']);
    expect(upload.pieces.first.text, contains('name="meta"\r\nContent-Type: application/json\r\n\r\n{}\r\n'));
    expect(boundaryOf(upload.headers), isNotEmpty);
  });

  test('a second one leaves alone what is there', () async {
    await lib.load();
    env().put('', {'baseUrl': 'https://mine.test'});
    final ways = [for (var i = 0; i < 2; i++) (await Postman.parse(_shop).keepIn(lib)).$1];
    expect(Library.nameOf(ways[1].first), 'Shop 2');
    expect(env().values(Environments.shared)['baseUrl'], 'https://mine.test');
    final g = lib.at(ways[1].first);
    expect((await g.ready(g.file.requests.first)).url, 'http://127.0.0.1:1/login');
  });

  test('environments', () async {
    String export(String scope, List<Object> values) =>
        jsonEncode({'name': 'Dev', 'values': values, '_postman_variable_scope': scope});
    final values = [
      {'key': 'host', 'value': 'a.test', 'enabled': true},
      {'key': 'off', 'value': '1', 'enabled': false},
    ];
    expect((await Postman.parse(export('environment', values)).keepIn(lib)).$2, 'Dev');
    expect((await Postman.parse(export('environment', values)).keepIn(lib)).$2, 'Dev 2');
    expect(env().values('Dev'), {'host': 'a.test'});
    await Postman.parse(export('globals', values)).keepIn(lib);
    expect(env().values(Environments.shared), {'host': 'a.test'});
  });

  test('odd files', () async {
    for (final text in ['', '{', '[]', '{}', '{"info":{},"requests":[]}', '{"log":{"entries":[]}}']) {
      expect(() => Postman.parse(text), throwsA(isA<NotImportable>()), reason: text);
    }
    // Shapes that no version has must not end in an error of another kind.
    Postman.parse(
      _collection([
        'x',
        {'name': 1, 'request': 'https://a.test/'},
        {
          'name': 'odd',
          'event': [
            {'script': 'x'},
          ],
          'request': {
            'method': 7,
            'url': 3,
            'header': 'A: 1\nB: 2',
            'auth': {'type': 5},
            'body': {'mode': 'formdata', 'formdata': 'x'},
          },
        },
      ]),
    );
    final long = await Postman.parse(
      jsonEncode({
        'info': {'name': '名' * 300},
        'item': [
          {'name': 'a', 'request': 'https://a.test/'},
        ],
      }),
    ).keepIn(lib);
    expect(lib.at(long.$1.single).file.requests.single.url, 'https://a.test/');

    File('${home.path}/${Environments.privateName}').writeAsStringSync('{');
    final before = home.listSync().length;
    await expectLater(Postman.parse(_shop).keepIn(lib), throwsA(isA<BadEnvironments>()));
    expect(home.listSync().length, before);
  });

  testWidgets('from the pane', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final file = File('${home.path}/export.json')..writeAsStringSync(_shop);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('midhop/window'),
      (call) async => call.method == 'pickFile' ? file.path : null,
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    final s = FakeSession([record(1, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    await tester.tap(tip('API requests'));
    await settle();
    final open = tip('Open a .http file, Postman collection or OpenAPI document…');
    await tester.tap(open);
    await settle();
    expect(find.text('6 requests added · Not brought along'), findsOneWidget);
    await tester.tap(find.text('Close').last);
    await settle();
    expect(find.text('Shop / Items / Photos'), findsOneWidget);
    await tester.tap(find.text('Shop'));
    await settle();
    expect(find.text('Log in'), findsOneWidget);

    file.writeAsStringSync('{}');
    await tester.tap(open);
    await settle();
    expect(find.textContaining('neither a Postman collection'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
