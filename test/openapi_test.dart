import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/environments.dart';
import 'package:tapira/engine/http_file.dart';
import 'package:tapira/engine/imported.dart';
import 'package:tapira/engine/library.dart';
import 'package:tapira/engine/openapi.dart';
import 'package:tapira/engine/request_parts.dart';
import 'package:tapira/engine/upload.dart';

import 'fakes.dart';

const _pets = r'''
openapi: 3.0.3
info: {title: Pet Store, version: 1.0.0}
servers:
  - url: https://{region}.pets.test/v1/
    variables:
      region: {default: eu}
tags:
  - name: Orders
  - name: Pets
  - name: Unused
security:
  - bearer: []
paths:
  /pets/{petId}:
    parameters:
      - {name: petId, in: path, required: true, schema: {type: integer}}
    get:
      tags: [Pets]
      summary: One pet
      parameters:
        - {name: fields, in: query, required: true, schema: {type: array, items: {type: string}}, example: [name, age]}
        - {name: page, in: query, schema: {type: integer}}
        - {name: lang, in: query, required: true, schema: {type: string}}
        - {$ref: '#/components/parameters/Trace'}
    put:
      tags: [Pets]
      operationId: changePet
      requestBody: {$ref: '#/components/requestBodies/Pet'}
  /pets/{petId}/photo:
    post:
      tags: [Pets]
      summary: Add a photo
      security: []
      requestBody:
        content:
          multipart/form-data:
            schema:
              type: object
              properties:
                title: {type: string, example: Sea}
                about: {type: object, properties: {n: {type: integer}}}
                photo: {type: string, format: binary}
  /orders:
    get:
      tags: [Orders]
      security: [{}, {key: []}]
    post:
      tags: [Orders]
      summary: Order
      servers: [{url: 'https://orders.test'}]
      security: [{user: []}]
      requestBody:
        content:
          application/x-www-form-urlencoded:
            schema: {type: object, properties: {pet: {type: integer, default: 3}, note: {type: string}}}
  /health:
    get: {security: [{odd: []}]}
    post:
      summary: Other file
      requestBody:
        content:
          application/json: {schema: {$ref: 'other.yaml#/Pet'}}
components:
  parameters:
    Trace: {name: X-Trace, in: header, required: true, schema: {type: string, format: uuid, default: t1}}
  requestBodies:
    Pet:
      content:
        application/json:
          schema: {$ref: '#/components/schemas/Pet'}
  schemas:
    Base:
      type: object
      properties:
        id: {type: integer, readOnly: true}
        name: {type: string, example: Rex}
    Pet:
      allOf:
        - $ref: '#/components/schemas/Base'
        - type: object
          properties:
            born: {type: string, format: date}
            kind: {type: string, enum: [dog, cat]}
            parent: {$ref: '#/components/schemas/Pet'}
            tags: {type: array, items: {type: string, example: big}}
            owner: {oneOf: [{type: object, properties: {email: {type: string, format: email}}}, {type: string}]}
  securitySchemes:
    bearer: {type: http, scheme: bearer}
    user: {type: http, scheme: basic}
    key: {type: apiKey, in: query, name: api key}
    odd: {type: mutualTLS}
''';

void main() {
  late Directory home;
  late Library lib;
  setUp(() {
    home = Directory.systemTemp.createTempSync('tapira');
    lib = Library('${home.path}/favorites.http', () => const []);
  });
  tearDown(() => home.deleteSync(recursive: true));

  test('version 3, in YAML', () async {
    final from = OpenApi.parse(_pets)!;
    final (paths, _) = await from.keepIn(lib);
    expect([for (final g in paths) Library.nameOf(g)], ['Pet Store / Orders', 'Pet Store / Pets', 'Pet Store']);
    expect(from.left, {
      LeftOut.auth: {'GET /health'},
      LeftOut.file: {'Add a photo'},
      LeftOut.reference: {'other.yaml#/Pet'},
    });
    final shared = Environments.near(lib.own).values(Environments.shared);
    expect(shared, {'baseUrl': 'https://eu.pets.test/v1'});

    final [orders, order] = lib.at(paths[0]).file.requests;
    expect((orders.name, orders.url), ('GET /orders', '{{baseUrl}}/orders?api+key={{api_key}}'));
    expect((order.url, order.body), ('https://orders.test/orders', 'pet=3&note='));
    expect(
      order.headers,
      'Authorization: Basic {{username}} {{password}}\nContent-Type: application/x-www-form-urlencoded',
    );

    final [get, put, photo] = lib.at(paths[1]).file.requests;
    expect(get.name, 'One pet');
    expect(get.url, '{{baseUrl}}/pets/{{petId}}?fields=name%2Cage&lang={{lang}}', reason: 'only what is required');
    expect(get.headers, 'X-Trace: t1\nAuthorization: Bearer {{token}}');
    expect((put.name, put.method), ('changePet', 'PUT'));
    final pet = jsonDecode(put.body) as Map<String, dynamic>;
    expect(pet.keys, ['name', 'born', 'kind', 'parent', 'tags', 'owner'], reason: 'the server gives the ID');
    expect((pet['name'], pet['born'], pet['kind']), ('Rex', '2026-01-01', 'dog'));
    expect(pet['tags'], ['big']);
    expect(pet['owner'], {'email': 'user@example.com'});
    expect((pet['parent'] as Map)['name'], 'Rex');
    expect(photo.headers, startsWith('Content-Type: multipart/form-data; boundary='));
    expect(
      [for (final p in multipartPairs(photo.body)!) (p.name, p.value)],
      [('title', 'Sea'), ('about', '{"n":0}'), ('photo', '')],
    );
    expect(headerOf(headerPairs(photo.headers), 'Authorization'), isEmpty);
  });

  test('version 2, in JSON', () async {
    final from = OpenApi.parse(
      jsonEncode({
        'swagger': '2.0',
        'info': {'title': 'Old'},
        'host': 'old.test',
        'basePath': '/api/',
        'schemes': ['http'],
        'consumes': ['application/json'],
        'securityDefinitions': {
          'b': {'type': 'basic'},
        },
        'definitions': {
          'A': {
            'type': 'object',
            'properties': {
              'n': {'type': 'integer', 'minimum': 5},
            },
          },
        },
        'paths': {
          'x-note': 1,
          '/a': {
            'post': {
              'security': [
                {'b': <Object>[]},
              ],
              'parameters': [
                {
                  'in': 'body',
                  'name': 'body',
                  'schema': {r'$ref': '#/definitions/A'},
                },
                {
                  'in': 'query',
                  'name': 'q',
                  'required': true,
                  'type': 'string',
                  'enum': ['x', 'y'],
                },
              ],
            },
          },
          '/up': {
            'post': {
              'consumes': ['multipart/form-data'],
              'parameters': [
                {'in': 'formData', 'name': 'f', 'type': 'file'},
                {'in': 'formData', 'name': 'n', 'type': 'integer'},
              ],
            },
          },
        },
      }),
    )!;
    final (paths, _) = await from.keepIn(lib);
    final [a, up] = lib.at(paths.single).file.requests;
    expect(from.variables, {'baseUrl': 'http://old.test/api'});
    expect(a.url, '{{baseUrl}}/a?q=x');
    expect(jsonDecode(a.body), {'n': 5});
    expect(a.headers, 'Authorization: Basic {{username}} {{password}}\nContent-Type: application/json');
    expect([for (final p in multipartPairs(up.body)!) (p.name, p.value)], [('f', ''), ('n', '0')]);
  });

  test('a server without a host does not borrow that of another', () async {
    await OpenApi.parse(_pets)!.keepIn(lib);
    final from = OpenApi.parse('openapi: 3.1.0\ninfo: {title: My API}\nservers: [{url: /v2}]\npaths: {/a: {get: {}}}')!;
    final (paths, _) = await from.keepIn(lib);
    final g = lib.at(paths.single);
    expect(from.left[LeftOut.variable], {'My_API_baseUrl'});
    await expectLater(
      g.ready(g.file.requests.single),
      throwsA(isA<MissingVariables>().having((e) => e.names, 'names', ['My_API_baseUrl'])),
    );
  });

  test('odd documents', () {
    for (final text in ['', '{', '- a', 'a: [', 'openapi: 4.0.0', '{"swagger":"1.2"}', 'just text', '{"info":{}}']) {
      expect(OpenApi.parse(text), isNull, reason: text);
    }
    for (final paths in [
      '[]',
      '{/a: 1}',
      '{/a: {get: 1}}',
      '{/a: {get: {parameters: {a: 1}, tags: x, security: 3}}}',
      r"{/a: {$ref: '#/paths/~1a'}}",
      r"{/a: {post: {requestBody: {content: {application/json: {schema: {$ref: '#/no'}}}}}}}",
      '{/a: {post: {requestBody: {content: {application/xml: {schema: {type: object}}}}}}}',
      '{/a: {post: {requestBody: {content: {text/plain: {example: "### x"}}}}}}',
    ]) {
      expect(OpenApi.parse('openapi: 3.0.0\npaths: $paths'), isNotNull, reason: paths);
    }
    // Everything refers to everything.
    final many = [
      for (var i = 0; i < 40; i++)
        '    S$i: {type: object, properties: {${[for (var j = 0; j < 40; j++) "p$j: {\$ref: '#/components/schemas/S$j'}"].join(', ')}}}',
    ].join('\n');
    final watch = Stopwatch()..start();
    OpenApi.parse(
      'openapi: 3.0.0\npaths: {/a: {post: {requestBody: {content: {application/json: {schema: '
      "{\$ref: '#/components/schemas/S0'}}}}}}}\ncomponents:\n  schemas:\n$many",
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  testWidgets('from the pane, also a large one', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final file = File('${home.path}/pets.yaml')..writeAsStringSync('$_pets\n# ${'x' * (1 << 19)}\n');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('tapira/window'),
      (call) async => call.method == 'pickFile' ? file.path : null,
    );
    await pump(
      tester,
      FakeSession([record(1, 200)], home: home.path),
      const Locale('en'),
      Brightness.dark,
      const Size(1280, 800),
    );
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    await tester.tap(tip('Open a .http file, Postman collection or OpenAPI document…'));
    for (var i = 0; i < 200 && find.textContaining('Not brought along').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
    expect(find.text('7 requests added · Not brought along'), findsOneWidget);
    expect(find.text('Pet Store / Pets'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
