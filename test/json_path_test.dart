import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/format.dart';
import 'package:tapira/engine/json_path.dart';

Lines read(String json) => Lines(indentJson(json)!, json: true);

void main() {
  final long = 'x' * 2500;
  final json = read(
    '{"data":{"items":[{"id":12345678901234567890,"name":"a\\"}","tags":["p","q"]},{"id":2,"name":"$long","tags":[]},{"id":3}],"a b":{"name":null},"empty":{}},"\$ref":1,"名":true}',
  );

  String? select(String path) {
    final text = JsonPath.parse(path)?.select(json)?.$1;
    return text?.replaceAll(RegExp(r'\n\s*'), '');
  }

  test('paths', () {
    for (final (path, want) in [
      ('data.items[0].id', '12345678901234567890'),
      (r'$.data.items[-1]', '{"id": 3}'),
      ('data.items[*].id', '[12345678901234567890,2,3]'),
      ('data.items[0].name', r'"a\"}"'),
      ('data.items[1].name', '"$long"'),
      ('data.items[1].tags', '[]'),
      ('data.items[*].tags[1]', '["q"]'),
      ('data["a b"].name', 'null'),
      ("data['a b'].name", 'null'),
      ('data.a b', '{"name": null}'),
      ('data.*.name', '[null]'),
      ('..name', '["a\\"}","$long",null]'),
      ('data..tags[*]', '["p","q"]'),
      ('..[0]', '[{"id": 12345678901234567890,"name": "a\\"}","tags": ["p","q"]},"p"]'),
      (r'$ref', '1'),
      ('名', 'true'),
      ('data.empty', '{}'),
      ('data.empty.x', null),
      ('data.items[9]', null),
      ('data.items[-9]', null),
      ('data.items.id', null),
      ('data[0]', null),
      ('nothing', null),
      ('data.', null),
      ('data[', null),
      ('data[x]', null),
      ('data...x', null),
      (r'data["\q"]', null),
    ]) {
      expect(select(path), want, reason: path);
    }
    expect(select(''), json.text.replaceAll(RegExp(r'\n\s*'), ''));
    expect(JsonPath.parse('..name')!.select(json)!.$2, 3);
  });

  test('of repeated keys the last one counts', () {
    String? one(String path, String json) => JsonPath.parse(path)!.select(read(json))?.$1;
    expect(one('a', '{"a":1,"a":2}'), '2');
    expect(one('a.b', '{"a":{"b":1},"a":{"b":2}}'), '2');
    expect(one('a.b', '{"a":{"b":1},"a":{}}'), isNull, reason: 'as in JavaScript');
    expect(one('..a', '{"a":1,"a":2}'), '[\n  1,\n  2\n]');
  });

  test('every line has a path that leads back to it', () {
    for (final json in [json, read('[1,[2,{"a":[{}]}],"b"]'), read('7')]) {
      for (var i = 0; i < json.length; i++) {
        final start = valueStart(json, i), path = pathOfLine(json, start);
        expect(JsonPath.parse(path)!.find(json), [start], reason: path);
        expect(jsonDecode(valueAt(json, start)), isA<Object?>());
      }
    }
    expect(pathOfLine(json, json.at(json.text.indexOf('"q"'))), 'data.items[0].tags[1]');
    expect(pathOfLine(json, json.at(json.text.indexOf('null'))), 'data["a b"].name');
    expect(pathOfLine(json, 0), r'$');
  });

  test('values to paste', () {
    expect(plainValue(r'"a\n\"b\""'), 'a\n"b"');
    expect(plainValue('12345678901234567890'), '12345678901234567890');
    expect(plainValue('{}'), '{}');
  });

  test('a long body is searched while typing', () {
    final big = read('{"a":[${[for (var i = 0; i < 100000; i++) '{"id":$i,"v":[1,2]}'].join(',')}]}');
    final clock = Stopwatch()..start();
    expect(JsonPath.parse('a[*].id')!.select(big)!.$2, 100000);
    final one = clock.elapsedMilliseconds;
    expect(JsonPath.parse('..id')!.select(big)!.$2, 100000);
    expect(pathOfLine(big, valueStart(big, big.length - 3)), 'a[99999]');
    printOnFailure('$one ms, ${clock.elapsedMilliseconds} ms');
    expect(clock.elapsedMilliseconds, lessThan(5000));
  });
}
