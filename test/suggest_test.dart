import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shunt/engine/models.dart';
import 'package:shunt/engine/prefs.dart';
import 'package:shunt/engine/suggest.dart';

void main() {
  final groups = Groups(hosts: [Group('api.a.test', 1), Group('b.test:8080', 1)], apps: [Group('Google Chrome', 1)]);
  List<String> at(String text, [int? cursor]) => [
    for (final s in suggest(text, cursor ?? text.length, groups: groups, recent: ['old one'])) s.text,
  ];

  test('suggestions follow the word at the cursor', () {
    expect(at('').first, 'old one');
    expect(at(''), contains('host:'));
    expect(at('users st'), ['status:']);
    expect(at('users -s'), ['-status:', '-size:']);
    expect(at('status:4'), ['status:4xx']);
    expect(at('status:4xx'), isEmpty);
    expect(at('users '), isEmpty);
    expect(at('users'), isEmpty);
    expect(at('host:'), ['host:=api.a.test', 'host:=b.test:8080']);
    expect(at('-HOST:=B.'), ['-host:=b.test:8080']);
    expect(at('app:"goo'), ['app:"=Google Chrome"']);
    expect(at('body:x'), isEmpty);
    expect(at('https://a'), isEmpty);
    expect(at('me users', 2), ['method:']);
  });

  test('quotes hold a word together', () {
    expect(wordStart('a "b c', 6), 2);
    expect(wordStart('a "b c" d', 9), 8);
    expect(wordEnd('host:example.com x', 8), 16);
    expect(wordEnd('a "b c" d', 4), 7);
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
    expect(Prefs(path).sidebar, 212);
  });
}
