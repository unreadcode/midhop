import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/format.dart';
import 'package:tapira/engine/graphql.dart';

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

  test('parts put together are the line', () {
    for (final line in [
      r'  a: user(id: $id, n: -1.5, s: "x\"") @skip(if: true) { # no',
      '  "id": null,',
      '"""',
      'é "',
    ]) {
      expect(graphqlParts(line).map((p) => p.$2).join(), line);
    }
    expect(graphqlParts(r'query A($b: C)').first, (JsonPart.name, 'query'));
    expect(graphqlParts('"id": 1').first, (JsonPart.name, '"id"'));
    expect(graphqlParts('  user').last, (null, 'user'));
  });
}
