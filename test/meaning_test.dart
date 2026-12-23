import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/meaning.dart';

List<String> diff(String a, String b) => [
  for (final c in compareJson(Json.parse(a), Json.parse(b)))
    '${c.path}: ${c.isOrder ? 'order' : '${c.left} | ${c.right}'}',
];

void main() {
  test('what means the same is no difference', () {
    expect(diff('{"a": 1, "b": [1, 2]}', '{\n"b":[1.0,2e0],"a":10e-1}'), isEmpty);
    expect(diff(r'"A\/é"', '"A/é"'), isEmpty);
    expect(diff('[0, -0.0, 100]', '[0.00, 0, 1e2]'), isEmpty);
    expect(diff('{"a": {"x": 1, "y": 2}}', '{"a": {"y": 2, "x": 1}}'), isEmpty);
  });

  test('small differences are not lost', () {
    expect(diff('{"id": 12345678901234567890}', '{"id": 12345678901234567891}'), [
      'id: 12345678901234567890 | 12345678901234567891',
    ]);
    expect(diff('0.1', '0.10000000000000000001'), hasLength(1));
    expect(diff('{"a": null}', '{}'), ['a: null | null'], reason: 'null is not the same as nothing');
    expect(compareJson(Json.parse('{"a": null}'), Json.parse('{}')).single.right, isNull);
    expect(diff('1', '"1"'), [': 1 | "1"']);
    expect(diff('{"a": []}', '{"a": {}}'), ['a: [] | {}']);
    expect(diff('{"a b": 1, "c.d": {"e": 1}}', '{"a b": 2, "c.d": {"e": 2}}'), ['["a b"]: 1 | 2', '["c.d"].e: 1 | 2']);
  });

  test('items of a list find each other', () {
    expect(
      diff(
        '{"items": [{"id": 1, "n": "a"}, {"id": 2, "n": "b"}, {"id": 3, "n": "c"}]}',
        '{"items": [{"id": 9, "n": "z"}, {"id": 1, "n": "a"}, {"id": 3, "n": "C"}]}',
      ),
      [
        'items[id=2]: {"id": 2, "n": "b"} | null',
        'items[id=3].n: "c" | "C"',
        'items[id=9]: null | {"id": 9, "n": "z"}',
      ],
    );
    expect(diff('[{"id": 1}, {"id": 2, "x": 1}]', '[{"id": 2, "x": 2}, {"id": 1}]'), ['[id=2].x: 1 | 2', ': order']);
    expect(diff('[1, 2, 3, 4]', '[1, 9, 2, 3]'), ['[1]: null | 9', '[3]: 4 | null']);
    expect(diff('[3, 1, 2]', '[1, 2, 3]'), [': order']);
    expect(diff('[1, {"a": 1}]', '[0, 1, {"a": 2}]'), ['[0]: null | 0', '[1→2].a: 1 | 2']);
    // An ID that comes twice, or that none have in common, tells nothing.
    expect(diff('[{"id": 1, "a": 1}, {"id": 1, "a": 2}]', '[{"id": 1, "a": 1}, {"id": 1, "a": 3}]'), ['[1].a: 2 | 3']);
    expect(diff('[{"id": 1, "a": 1}]', '[{"id": 2, "a": 1}]'), ['[0].id: 1 | 2']);
  });

  test('what has no certain meaning is left to the lines', () {
    for (final text in ['', '{', '{"a": 1, "a": 2}', 'text', '${'[' * 600}${']' * 600}']) {
      expect(Json.parse(text), isNull);
    }
  });

  test('a place can be ignored in all items', () {
    final c = compareJson(
      Json.parse('{"a": [{"id": 1, "t": {"x": 1}}]}'),
      Json.parse('{"a": [{"id": 1, "t": {"x": 2}}]}'),
    ).single;
    expect(c.kind, 'a[].t.x');
    expect(
      [
        for (final s in ['a[].t.x', 'a[].t', 'a', 'a[].t.', 'a[].', 'b', '', 'a[].t.xy']) c.under(s),
      ],
      [
        true, true, true, false, false, false, false, false, //
      ],
    );
  });

  test('parameters are compared by name', () {
    final a = queryAsJson('b=2&a=1&tag=x&tag=y&flag&q=a+b%20c'),
        b = queryAsJson('a=1&b=3&tag=y&tag=x&flag=&q=a%20b+c&%zz=1');
    expect(
      [for (final c in compareJson(a, b, '?')) '${c.path} ${c.left} ${c.right}'],
      ['?b "2" "3"', '?tag null null', '?%zz null "1"'],
    );
  });
}
