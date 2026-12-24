import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/format.dart';
import 'package:midhop/engine/graphql.dart';

void main() {
  test('a query in one line is laid out', () {
    expect(
      formatGraphQL(
        r'query A($id:ID!,$n:[Int!]!=[1,2]@x,$o:In={a:1,b:{c:"}"}})@live{me:user(id:$id,by:{at:DESC}){id,name @skip(if:$no) ...F ...on User@include(if:true){on url}...{x}}posts}fragment F on User{id}',
      ),
      r'''
query A($id: ID!, $n: [Int!]! = [1, 2] @x, $o: In = {a: 1, b: {c: "}"}}) @live {
  me: user(id: $id, by: {at: DESC}) {
    id
    name @skip(if: $no)
    ...F
    ... on User @include(if: true) {
      on
      url
    }
    ... {
      x
    }
  }
  posts
}

fragment F on User {
  id
}''',
    );
    expect(formatGraphQL('{a(x:1 y:2){b}}'), '{\n  a(x: 1 y: 2) {\n    b\n  }\n}');
  });

  test('a query with lines stays as it is', () {
    expect(formatGraphQL('\n    query A {\n      a # why\n    }\n  '), 'query A {\n  a # why\n}');
    expect(formatGraphQL('query A {\r\n    a\r\n}'), 'query A {\n    a\n}');
  });

  test('variables follow the query', () {
    expect(
      readGraphQL(r'{"query":"query A{a}","variables":{"id":1}}'),
      'query A {\n  a\n}\n\n# variables\n{\n  "id": 1\n}',
    );
    expect(readGraphQL('[{"query":"{a}"},{"query":"{b}","variables":{}}]'), '{\n  a\n}\n\n{\n  b\n}');
    for (final other in [
      '{"query":"query cats"}',
      '{"query":{"match":1}}',
      '{"query":"cats"}',
      '{"query":"{',
      '[]',
      '["query"]',
      '{"a":"query"}',
    ]) {
      expect(readGraphQL(other), null, reason: other);
    }
  });

  test('files are named where they go', () {
    List<FormPart> form(String operations, String map) => [
      FormPart('operations', operations),
      FormPart('map', map),
      FormPart('0', '', file: 'a.png', size: 2048),
      FormPart('1', '', file: 'b.txt', size: 5),
    ];
    const one = r'{"query":"mutation A{a}","variables":{"f":null,"in":{"all":[null,null]},"n":1}}';
    expect(
      readUpload(form(one, '{"0":["variables.f","variables.in.all.1"],"1":["variables.in.all.0"]}')),
      'mutation A {\n  a\n}\n\n# variables\n{\n  "f": "<a.png, 2.0 kB>",\n  "in": {\n    "all": [\n'
      '      "<b.txt, 5 B>",\n      "<a.png, 2.0 kB>"\n    ]\n  },\n  "n": 1\n}',
    );
    expect(
      readUpload(form('[{"query":"{a}"},{"query":"mutation B{b}","variables":{"f":null}}]', '{"1":["1.variables.f"]}')),
      '{\n  a\n}\n\nmutation B {\n  b\n}\n\n# variables\n{\n  "f": "<b.txt, 5 B>"\n}',
    );
    // A map that leads nowhere changes nothing.
    final plain = readUpload(form(one, ''));
    expect(plain, contains('"f": null'));
    for (final map in [
      '[]',
      'null',
      '{"0":"variables.f"}',
      '{"0":[1,null,"","variables","variables.n","variables.n.x","variables.in.all.2","variables.in.all.-1","x.y"]}',
      '{"7":["variables.f"]}',
      '{"0":["variables.in.all.x"',
    ]) {
      expect(readUpload(form(one, map)), plain, reason: map);
    }
    for (final other in ['', '{', '{"query":"cats"}', '[]', '7']) {
      expect(readUpload(form(other, '{}')), null, reason: other);
    }
    expect(readUpload([FormPart('query', '{"query":"{a}"}')]), null);
  });

  test('parts put together are the line', () {
    for (final line in [
      r'  a: user(id: $id, n: -1.5, s: "x\"") @skip(if: true) { # no',
      '  "id": null,',
      '"""',
      'é "',
    ]) {
      expect(graphqlParts(line).map((p) => p.$2).join(), line);
    }
    expect(graphqlParts(r'query A($b: C)').first, (CodePart.word, 'query'));
    expect(graphqlParts('"id": 1').first, (CodePart.name, '"id"'));
    expect(graphqlParts('  user').last, (null, 'user'));
  });
}
