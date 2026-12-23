import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/condition.dart';
import 'package:tapira/engine/models.dart';
import 'package:tapira/engine/prefs.dart';

void main() {
  final groups = Groups(hosts: [Group('api.a.test', 1), Group('b.test:8080', 1)], apps: [Group('Google Chrome', 1)]);

  test('values are suggested for the field', () {
    List<String> at(FilterField f, String typed) => suggest(f, typed, groups: groups, recent: ['old one', 'Token']);
    expect(at(FilterField.host, ''), ['api.a.test', 'b.test:8080']);
    expect(at(FilterField.host, 'B.'), ['b.test:8080']);
    expect(at(FilterField.host, 'b.test:8080'), isEmpty);
    expect(at(FilterField.app, 'chr'), ['Google Chrome']);
    expect(at(FilterField.status, '4'), ['4xx']);
    expect(at(FilterField.summary, 'tok'), ['Token']);
    expect(at(FilterField.responseBody, ''), ['old one', 'Token']);
  });

  test('another field keeps what still makes sense', () {
    final c = Condition(field: FilterField.url, op: Op.matches, value: 'a+');
    final host = c.about(FilterField.host);
    expect((host.id, host.op, host.value), (c.id, Op.matches, 'a+'));
    final size = c.about(FilterField.size);
    expect((size.op, size.value, size.counts), (Op.equals, '', false));
    final state = size.about(FilterField.state);
    expect((state.op, state.value, state.counts), (Op.equals, 'error', true));
    expect(state.copyWith(on: false).counts, isFalse);
  });

  test('the engine gets the operator and its opposite apart', () {
    expect(
      jsonEncode([
        Condition(field: FilterField.responseBody, op: Op.likeNot, value: ' a* ', matchCase: true),
        Condition(field: FilterField.size, op: Op.atLeast, value: ' 10k ', matchCase: true),
      ]),
      '[{"field":"resp_body","op":"like","not":true,"value":" a* ","case":true},'
      '{"field":"size","op":"ge","not":false,"value":"10k","case":false}]',
    );
  });

  test('preferences survive, and a broken file does no harm', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/ui.json';
    final p = Prefs(path)..sidebar = 300;
    expect(p.appearance.value, 'dark');
    p.appearance.value = 'light';
    for (final q in ['a', 'b', ' a ', '', 'c', 'd', 'e', 'f', 'g']) {
      p.remember(q);
    }
    p.saveNow();
    expect(Prefs(path).appearance.value, 'light');
    expect((Prefs(path).sidebar, Prefs(path).recent.length), (300.0, 6));
    expect(p.recent, ['g', 'f', 'e', 'd', 'c', 'a']);
    File(path).writeAsStringSync('{"sidebar": "wide"');
    expect(Prefs(path).sidebar, 204);
  });
}
