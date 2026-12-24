import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/copy_as.dart';
import 'package:midhop/engine/graphql.dart';
import 'package:midhop/engine/graphql_request.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/imported.dart';
import 'package:midhop/engine/postman_export.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/drafts.dart';

import 'fakes.dart';

void main() {
  test('the variables of a query are told from it', () {
    for (final (query, variables) in [
      ('query A(\$n: Int) {\n  a(n: \$n)\n}', '{"n": 1}'),
      ('{ a }', '{}'),
      ('{ a }', ''),
      ('', '{"n": 1}'),
      ('', ''),
      ('{}', ''),
      ('{ a { b } }', '{\n  "a": {\n\n    "b": "}{"\n  }\n}'),
      // Blocks of an operation or of its arguments are none.
      ('query (\$a: In = {a: 1} \$b: In = {} \$c: [In] = [{} {}]) { a }', '{"a": 1}'),
      ('{ a(s: "{ \\"") b(t: """\n\n{"x": 1}\n""") } # { "\n', '{"a": "#"}'),
      ('fragment query on X { a }\nquery { ...query }', '{"a": 1}'),
      // While it is written.
      ('query {\n  a {', '{"n": 1}'),
      ('query {\n  a(id: {{id}})\n}', '{ {{name}}: 1 }'),
      ('{ a }', '{{all}}'),
    ]) {
      final text = joinGraphQL(query, variables);
      expect(splitGraphQL(text), (query.trimRight(), variables), reason: text);
      final r = Saved(name: 'Q', method: 'GRAPHQL', url: 'https://a.test/', body: text);
      expect(HttpFile.parse(HttpFile.parse('').add(r)).requests.single.same(r), isTrue, reason: text);
    }
    // The page of JetBrains does not tell whether there is an empty line.
    expect(splitGraphQL('query { a } { "n": 1 }'), ('query { a }', '{ "n": 1 }'));
    expect(misreadGraphQL('{ a }', 'n: 1'), isTrue);
    expect(misreadGraphQL('{ a }\r\n', '{\r\n"n": 1}\r\n'), isFalse);
  });

  test('what only a query with variables of the file has', () {
    for (final (query, variables) in [
      ('query A { ...F }\n{{frag}}', ''),
      ('query A { ...F }\n{{frag}}', '{"n": 1}'),
      ('{{query}}', '{"n": 1}'),
      ('{{query}}', '{{all}}'),
      ('query A', '{"n": 1}'),
      ('query A { a },', '{"n": 1}'),
      ('{{head}} {\n  {{fields}}\n}', ''),
      ('< ./q.graphql', '{"n": 1}'),
      ('{ a(t: """\n\n{"x": 1}""") }', ''),
    ]) {
      expect(splitGraphQL(joinGraphQL(query, variables)), (query, variables), reason: query);
    }
    expect(() => checkGraphQL('{ a }\n\n{{frag}}', ''), throwsA(isA<NotStorable>()));
    expect(() => checkGraphQL('{ a }', 'n: 1'), throwsA(isA<BadVariables>()));
  });

  test('laid out, a query says the same', () {
    String format(String s) => formatGraphQL(s, exact: true).replaceAll(RegExp(r'\s+'), ' ');
    expect(format('{user(id:{{id}} name:"x"){a}}'), '{ user(id: {{id}} name: "x") { a } }');
    expect(format('{user(ids:[{{a}} {{b}}]){a}}'), '{ user(ids: [{{a}} {{b}}]) { a } }');
    expect(format(r'query Q($a:{{T}} $b:Int){a}'), r'query Q($a: {{T}} $b: Int) { a }');
    expect(format('{user_{{x}}(n:1{{y}}){a_{{z}}b}}'), '{ user_{{x}}(n: 1{{y}}) { a_{{z}}b } }');
    const text = 'mutation {\n  save(t: """\n  one  \n  two\n  """)\n}';
    expect(formatGraphQL(text, exact: true), text);
    expect(graphqlFromJson(jsonEncode({'query': text}))!.query, text);
    expect(formatGraphQL('< ./q.graphql', exact: true), '< ./q.graphql');
  });

  test('a file as long as a string', () {
    final long = 'x' * 9000000;
    for (final quote in ['"', '"""']) {
      final query = 'mutation Up { up(data: $quote$long$quote) }';
      expect(splitGraphQL('$query\n\n{"n": 1}'), (query, '{"n": 1}'));
      expect(operationOf(query), 'Up');
      expect(graphqlToSend('', query, '').body.length, greaterThan(long.length));
      expect(operationOf('{ a(b: $quote$long) }'), '');
    }
    final watch = Stopwatch()..start();
    final many = '{ ${'a(b: "c") { d } ' * 60000}}';
    expect(splitGraphQL('$many\n\n{"n": 1}').$2, '{"n": 1}');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('JSON with names in place of values is read, too', () {
    final read = graphqlFromJson('{"query":"query A{a(s:\\"{{s}}\\")}","variables":{"n":{{id}},"s":"{{t}}"}}')!;
    expect(read.query, 'query A {\n  a(s: "{{s}}")\n}');
    expect(read.variables, '{\n  "n": {{id}},\n  "s": "{{t}}"\n}');
    final all = graphqlFromJson('{"query":"{a}","variables":{{all}}}')!;
    expect((all.query, all.variables), ('{\n  a\n}', '{{all}}'));
    expect(graphqlFromJson('{"query":{{q}}}'), isNull);
    expect(indentWithNames('{"a":{{b}},"c":[1{{d}}]}'), '{\n  "a": {{b}},\n  "c": [\n    1{{d}}\n  ]\n}');
  });

  test('the name of a query', () {
    expect(
      operationOf('# query X {\nquery Users(\$a: In = {a: 1}) { query { mutation } } fragment F on U { a }'),
      'Users',
    );
    expect(operationOf('mutation { a }'), '');
    expect(operationOf('{ query }'), '');
    expect(operationOf('query A { a } query B { b }'), '', reason: 'the server cannot know which');
    expect(operationOf('subscription S @live { a }'), 'S');
  });

  group('sent', () {
    Future<Ready> ready(String text, {Map<String, String> chosen = const {}}) {
      final file = HttpFile.parse(text);
      return file.ready(file.requests.single, '/', chosen: chosen);
    }

    test('as JSON, with the values of its variables', () async {
      final r = await ready(
        '@id = 12345678901234567890\n\nGRAPHQL https://a.test/graphql\nX: 1\n\n'
        'query User(\$id: ID!) {\n  user(id: \$id, as: "{{who}}") { "{{no}}" }\n}\n\n{"id": {{id}}, "s": "{{no}}"}\n',
        chosen: {'who': 'ada'},
      );
      expect((r.method, r.headers), ('POST', 'X: 1\nContent-Type: application/json'));
      expect(r.body, contains('"variables":{"id": 12345678901234567890, "s": "{{no}}"}'));
      final json = jsonDecode(r.body) as Map<String, dynamic>;
      expect(json['query'], 'query User(\$id: ID!) {\n  user(id: \$id, as: "ada") { "{{no}}" }\n}');
      expect(json['operationName'], 'User');
      expect(curlFrom(r), allOf(contains('Content-Type: application/json'), contains('operationName')));
    });

    test('with a type of its own, without what is not there', () async {
      final r = await ready('GRAPHQL https://a.test/\ncontent-type: application/graphql+json\n\n{ a }\n');
      expect((r.headers, r.body), ('content-type: application/graphql+json', '{"query":"{ a }"}'));
    });

    test('with values that would end a string', () async {
      final r = await ready(
        'GRAPHQL https://a.test/\n\n{ a(s: "{{v}}", t: """{{b}}""") }\n\n{"n": "{{v}}"}\n',
        chosen: {'v': 'say "hi"\nC:\\new', 'b': 'x"""y'},
      );
      final json = jsonDecode(r.body) as Map<String, dynamic>;
      expect(json['variables'], {'n': 'say "hi"\nC:\\new'});
      expect(json['query'], r'{ a(s: "say \"hi\"\nC:\\new", t: """x\"""y""") }');
      await expectLater(
        ready('GRAPHQL https://a.test/\n\n{ a }\n\n{"n": {{v}}, "m": "{{w}}"}\n', chosen: {'v': 'x', 'w': 'y'}),
        throwsA(isA<BadVariables>().having((e) => e.names, 'names', ['v'])),
      );
    });

    test('with the query from a file', () async {
      final dir = Directory.systemTemp.createTempSync('midhop');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/q.graphql').writeAsStringSync('query Q { a(s: "{{id}}") }\n');
      Future<Ready> read(String line) {
        final file = HttpFile.parse('@id = 7\n\nGRAPHQL https://a.test/\n\n$line\n\n{"n": {{id}}}\n');
        return file.ready(file.requests.single, dir.path);
      }

      expect(
        (await read('< ./q.graphql')).body,
        r'{"query":"query Q { a(s: \"{{id}}\") }","variables":{"n": 7},"operationName":"Q"}',
      );
      expect((await read('<@ ./q.graphql')).body, contains(r's: \"7\"'));
      await expectLater(read('< ./none.graphql'), throwsA(isA<FileSystemException>()));
      await expectLater(read('< ./{{no}}.graphql'), throwsA(isA<MissingVariables>()));
    });

    test('and not from another place', () {
      for (final more in ['', '\n\n{"n": 1}']) {
        final r = HttpFile.parse('### Q\nGRAPHQL https://a.test/\n\n< ./q.graphql$more\n').requests.single;
        expect(() => HttpFile.parse('').add(r), throwsA(isA<NotStorable>()), reason: more);
        final literal = Saved(name: '', method: 'GRAPHQL', url: 'https://a.test/', body: '< /q.graphql$more');
        expect(() => HttpFile.parse('').add(literal), throwsA(isA<NotStorable>()), reason: more);
      }
    });

    test('not with what a server cannot read', () async {
      Matcher missing(String name) => throwsA(isA<MissingVariables>().having((e) => e.names, 'names', [name]));
      await expectLater(ready('GRAPHQL https://a.test/\n\n{ a(id: {{id}}) }\n'), missing('id'));
      await expectLater(ready('GRAPHQL https://a.test/\n\n{ a }\n\n{"a": {{ n }}}\n'), missing('n'));
      await expectLater(ready('GRAPHQL https://a.test/\n\n{ a }\n\n{"a": 1,}\n'), throwsA(isA<BadVariables>()));
      expect(
        (await ready('GRAPHQL https://a.test/\n\n{ a }\n\n{{all}}\n', chosen: {'all': '{"a": 1}'})).body,
        '{"query":"{ a }","variables":{"a": 1}}',
      );
    });
  });

  test('a JSON body is taken apart, and put together again', () {
    final read = graphqlFromJson(
      '{"operationName":"A","variables":{"n":12345678901234567890,"l":[{"a":1.0}],"e":{}},'
      '"query":"query A(\$n:Int){a(n:\$n){b}}","extensions":{"variables": {"x":1}}}',
    )!;
    expect(read.query, 'query A(\$n: Int) {\n  a(n: \$n) {\n    b\n  }\n}');
    expect(
      read.variables,
      '{\n  "n": 12345678901234567890,\n  "l": [\n    {\n      "a": 1.0\n    }\n  ],\n  "e": {}\n}',
    );
    expect(read.left, ['extensions']);
    final again = graphqlFromJson(graphqlAsJson(read.query, read.variables))!;
    expect((again.query, again.variables, again.left.length), (read.query, read.variables, 0));
    expect(graphqlFromJson('{"query":"{a}","variables":null}')!.variables, '');
    expect(graphqlFromJson('{"query":"query A{a} query B{b}","operationName":"B"}')!.left, ['operationName']);
    for (final other in ['', '{"query": 1}', '[{"query":"{a}"}]', '{"query":"{a}"', '{"a":"\\"query\\""}']) {
      expect(graphqlFromJson(other), isNull, reason: other);
    }
  });

  test('Postman gets it as a query', () {
    final out = PostmanExport.of(
      'Shop',
      HttpFile.parse('### Q\nGRAPHQL https://a.test/\n\n{ a }\n\n{"n": {{n}}}\n'),
      directory: '/',
    );
    final item = ((jsonDecode(out.text) as Map)['item'] as List).single as Map;
    expect(item.containsKey('protocolProfileBehavior'), isFalse);
    expect((item['request'] as Map)['method'], 'POST');
    expect((item['request'] as Map)['body'], {
      'mode': 'graphql',
      'graphql': {'query': '{ a }', 'variables': '{"n": {{n}}}'},
    });
    expect(out.needed, {'n'});
    final named = PostmanExport.of(
      'Shop',
      HttpFile.parse('### Q\nGRAPHQL https://a.test/\n\n< ./q.graphql\n'),
      directory: '/',
    );
    expect(named.left, {
      LeftOut.body: {'Q'},
    });
  });

  group('page', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
    tearDown(() => home.deleteSync(recursive: true));
    File file(String name) => File('${home.path}/$name');
    final page = find.byType(ComposePage);
    Finder hinted(String hint) =>
        find.byWidgetPredicate((w) => w is TextField && (w.decoration?.hintText ?? '').startsWith(hint)).hitTestable();
    final query = hinted('query {'), variables = hinted('Variables');
    String text(WidgetTester tester, Finder f) => tester.widget<TextField>(f).controller!.text;

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> tap(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      await settle(tester);
    }

    Future<void> kind(WidgetTester tester, String name) =>
        tap(tester, find.descendant(of: page, matching: find.text(name)).last);
    Future<void> save(WidgetTester tester) async {
      await settle(tester);
      await tap(tester, find.widgetWithText(TextButton, 'Save'));
    }

    Future<FakeSession> start(WidgetTester tester, {Size size = const Size(1280, 800)}) async {
      await tester.pumpWidget(const SizedBox());
      final s = FakeSession([record(1, 200)], home: home.path);
      addTearDown(s.prefs.saveNow);
      await pump(tester, s, const Locale('en'), Brightness.dark, size);
      await tap(tester, tip('API requests'));
      return s;
    }

    testWidgets('a new one is written, sent and kept', (tester) async {
      file('http-client.env.json').writeAsStringSync(r'{"$shared": {"id": "7"}}');
      var s = await start(tester);
      await newRequest(tester, kind: 'GraphQL');
      expect(find.descendant(of: page, matching: find.text('GraphQL')), findsNWidgets(2));
      await tester.enterText(hinted('https://'), 'https://a.test/graphql');
      await tester.enterText(query, 'query User(\$id: ID) {\n  user(id: \$id) { name }\n}');
      await tester.enterText(variables, '{"id": {{id}}}');
      await settle(tester);
      expect((Drafts.of(s).current!.method, Drafts.of(s).current!.title), ('GQL', 'User'));
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      final sent = s.fake.sent.single;
      expect((sent['method'], sent['headers']), ('POST', 'Content-Type: application/json'));
      expect(jsonDecode(sent['body']! as String), {
        'query': 'query User(\$id: ID) {\n  user(id: \$id) { name }\n}',
        'variables': {'id': 7},
        'operationName': 'User',
      });

      // All of it is there after a restart.
      await tester.pump(const Duration(seconds: 1));
      s = await start(tester);
      expect(text(tester, variables), '{"id": {{id}}}');
      await save(tester);
      expect(find.byType(AlertDialog), findsNothing);
      const kept =
          '###\nGRAPHQL https://a.test/graphql\n\nquery User(\$id: ID) {\n  user(id: \$id) { name }\n}\n\n{"id": {{id}}}\n';
      expect(file('favorites.http').readAsStringSync(), kept);
      expect(Drafts.of(s).current!.changed, isFalse);
      expect(find.text('GQL'), findsNWidgets(2), reason: 'in the list and on the tab');

      await tester.enterText(variables, 'id: 1');
      await save(tester);
      expect(find.text('The variables must be a JSON object'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.sent, isEmpty);
      expect(file('favorites.http').readAsStringSync(), kept);
    });

    testWidgets('a file stays as it was written until something changes', (tester) async {
      const odd = '### Q\nGRAPHQL https://a.test/\n\nquery { a } { "n": 1 }\n';
      file('favorites.http').writeAsStringSync(odd);
      final s = await start(tester);
      await tap(tester, find.text('Q'));
      expect((text(tester, query), text(tester, variables)), ('query { a }', '{ "n": 1 }'));
      expect(Drafts.of(s).current!.changed, isFalse);
      await tester.enterText(variables, '');
      await settle(tester);
      expect(Drafts.of(s).current!.changed, isTrue);
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), '### Q\nGRAPHQL https://a.test/\n\nquery { a }\n');
    });

    testWidgets('JSON becomes a query, and JSON again', (tester) async {
      const json = '{"query":"query A{a{b}}","variables":{"n":1},"extensions":{"x":1}}';
      const text1 = '### Q\nPOST https://a.test/\nContent-Type: application/json\n\n$json\n';
      file('favorites.http').writeAsStringSync(text1);
      final s = await start(tester);
      await tap(tester, find.text('Q'));
      await kind(tester, 'GraphQL');
      expect((text(tester, query), text(tester, variables)), ('query A {\n  a {\n    b\n  }\n}', '{\n  "n": 1\n}'));
      expect(find.text('Not taken along: extensions'), findsOneWidget);
      await kind(tester, 'JSON');
      expect(Drafts.of(s).current!.changed, isFalse, reason: 'nothing happened to it');
      await kind(tester, 'GraphQL');
      await tester.enterText(variables, '');
      await save(tester);
      expect(
        file('favorites.http').readAsStringSync(),
        '### Q\nGRAPHQL https://a.test/\nContent-Type: application/json\n\nquery A {\n  a {\n    b\n  }\n}\n',
      );
      await kind(tester, 'JSON');
      await save(tester);
      final back = HttpFile.parse(file('favorites.http').readAsStringSync()).requests.single;
      expect((back.method, back.headers), ('POST', 'Content-Type: application/json'));
      expect(jsonDecode(back.body), {'query': 'query A {\n  a {\n    b\n  }\n}', 'operationName': 'A'});
    });

    testWidgets('it is laid out, and there is room for it in the smallest window', (tester) async {
      final s = await start(tester, size: const Size(960, 480));
      await newRequest(tester, name: 'Q', kind: 'GraphQL');
      await tester.enterText(query, '{user(id:{{id}}){name}}');
      await tester.enterText(variables, '{"a":1}');
      await tap(tester, find.widgetWithText(TextButton, 'Format'));
      expect(
        (text(tester, query), text(tester, variables)),
        ('{\n  user(id: {{id}}) {\n    name\n  }\n}', '{\n  "a": 1\n}'),
      );
      // A command from a browser becomes one, too.
      await tester.enterText(
        hinted('https://'),
        "curl 'https://a.test/g' -H 'Content-Type: application/json' --data-raw '{\"query\":\"{b}\"}'",
      );
      await settle(tester);
      expect((text(tester, query), text(tester, variables)), ('{\n  b\n}', ''));
      expect(Drafts.of(s).current!.method, 'GQL');
      expect(tester.takeException(), isNull);
    });

    testWidgets('what was no query is there again', (tester) async {
      const text1 = '### Q\nPUT https://a.test/\nContent-Type: application/json\nX-A: 1\n\n{"name":"Ada"}\n';
      file('favorites.http').writeAsStringSync(text1);
      final s = await start(tester);
      await tap(tester, find.text('Q'));
      await kind(tester, 'GraphQL');
      await tester.enterText(query, '{ a }');
      await kind(tester, 'JSON');
      expect(find.widgetWithText(TextField, '{"name":"Ada"}'), findsOneWidget);
      expect(Drafts.of(s).current!.changed, isFalse);
      await kind(tester, 'GraphQL');
      expect(text(tester, query), '{ a }');
    });

    testWidgets('a look at JSON as a query changes nothing', (tester) async {
      const text1 =
          '### Q\nPOST https://a.test/\nContent-Type: application/json\nX-A: 1\n\n{"query":"{a}","variables":{"n":{{id}}}}\n';
      file('favorites.http').writeAsStringSync(text1);
      final s = await start(tester);
      await tap(tester, find.text('Q'));
      await kind(tester, 'GraphQL');
      expect(text(tester, variables), '{\n  "n": {{id}}\n}');
      await kind(tester, 'JSON');
      expect(Drafts.of(s).current!.changed, isFalse);
      // What is edited here is not replaced by what was read before.
      final body = find.descendant(of: page, matching: find.byType(TextField)).last;
      await tester.enterText(body, '{"query":"{b}",}');
      await kind(tester, 'GraphQL');
      expect(find.text('This is not valid JSON'), findsOneWidget);
      await kind(tester, 'JSON');
      expect(text(tester, find.descendant(of: page, matching: find.byType(TextField)).last), '{"query":"{b}",}');
    });

    testWidgets('an edited query outlives a look at every other kind', (tester) async {
      const json = '{"query":"query A{a}","variables":{"n":1},"extensions":{"x":1}}';
      file('favorites.http').writeAsStringSync('### Q\nPOST https://a.test/\n\n$json\n');
      await start(tester);
      await tap(tester, find.text('Q'));
      final body = find.descendant(of: page, matching: find.byType(TextField)).last;
      for (final (i, way) in [
        ['Form'],
        ['Form', 'JSON'],
        ['Multipart', 'JSON'],
        ['File', 'JSON'],
        ['File', 'GraphQL', 'JSON'],
        ['Text', 'JSON'],
      ].indexed) {
        await kind(tester, 'GraphQL');
        await tester.enterText(query, 'query B { b$i }');
        await tester.enterText(variables, '{"m": $i}');
        await settle(tester);
        for (final to in way) {
          await kind(tester, to);
        }
        if (way.last == 'JSON') {
          expect((jsonDecode(text(tester, body)) as Map)['query'], 'query B { b$i }', reason: '$way');
        }
        await kind(tester, 'GraphQL');
        expect((text(tester, query), text(tester, variables)), ('query B { b$i }', '{"m": $i}'), reason: '$way');
      }
    });

    testWidgets('what is said of a query goes away with it', (tester) async {
      file('favorites.http').writeAsStringSync(
        '### Q\nPOST https://a.test/\nContent-Type: application/json\n\n{"query":"{a}","extensions":{"x":1}}\n',
      );
      final s = await start(tester);
      await tap(tester, find.text('Q'));
      await kind(tester, 'GraphQL');
      expect(find.text('Not taken along: extensions'), findsOneWidget);
      await kind(tester, 'JSON');
      expect(find.textContaining('Not taken'), findsNothing);
      expect(Drafts.of(s).current!.changed, isFalse);
    });

    testWidgets('a query from a file is not the file of a body after a restart', (tester) async {
      file('favorites.http').writeAsStringSync('### Q\nGRAPHQL https://a.test/\n\n< ./q.graphql\n');
      await start(tester);
      await tap(tester, find.text('Q'));
      await tester.pump(const Duration(seconds: 1));
      await start(tester);
      expect(text(tester, query), '< ./q.graphql');
      await kind(tester, 'File');
      expect(find.widgetWithText(TextField, './q.graphql').hitTestable(), findsNothing);
    });

    testWidgets('without a body for a while, it is there after a restart', (tester) async {
      await start(tester);
      await newRequest(tester, kind: 'GraphQL');
      await tester.enterText(query, '{ a }');
      await tester.enterText(variables, '{"n": 1}');
      await settle(tester);
      await kind(tester, 'None');
      await tester.pump(const Duration(seconds: 1));
      await start(tester);
      await kind(tester, 'Body');
      await kind(tester, 'GraphQL');
      expect((text(tester, query), text(tester, variables)), ('{ a }', '{"n": 1}'));
    });

    testWidgets('a captured body that reads like the query is not sent instead', (tester) async {
      await tester.pumpWidget(const SizedBox());
      final s = FakeSession([record(1, 200)], home: home.path);
      addTearDown(s.prefs.saveNow);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      // Not a query, but the text is what counts.
      const body = 'name=Ada+L&city=Z%C3%BCrich&x';
      final d = await s.fake.record(2);
      Drafts.of(s).open(RequestDraft(from: d, body: await s.fake.body(2, response: false, limit: 99)));
      await settle(tester);
      await kind(tester, 'Body');
      expect(s.fake.sent, isEmpty);
      await kind(tester, 'GraphQL');
      await tester.enterText(query, body);
      await settle(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.sent.single['from'] ?? 0, 0);
      expect(s.fake.sent.single['body'], '{"query":"$body"}');
    });

    testWidgets('the menu is there for the keyboard', (tester) async {
      file('Shop.http').writeAsStringSync('### Q\nGET https://a.test/\n');
      await start(tester);
      for (final at in [0, 1, 2]) {
        final button = tip('New request').at(at);
        Focus.of(tester.element(find.descendant(of: button, matching: find.byType(Icon)))).requestFocus();
        await tester.pumpAndSettle();
        for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.enter]) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }
        expect(find.text('New GraphQL request'), findsOneWidget, reason: 'button $at');
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();
      }
    });
  });
}
