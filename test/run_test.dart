import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/run.dart';
import 'package:midhop/ui/detail.dart';
import 'package:midhop/ui/run_group.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));

  test('a request changes its place, and nothing else does', () async {
    const text =
        '@a = 1\n\n###\n# only a note\n\n### one\n# about one\nGET https://a.test/1\n\n'
        '### two\nPOST https://a.test/2\n\nbody\n\n> {% client.global.set("x", response.body.x) %}\n\n### three\nGET https://a.test/3';
    final f = HttpFile.parse(text);
    List<String> names(String s) => [for (final r in HttpFile.parse(s).requests) r.name];
    final moved = f.reorder(0, 2);
    expect(names(moved), ['two', 'three', 'one']);
    expect(moved, startsWith('@a = 1\n\n###\n# only a note\n\n### two\n'));
    expect(moved, endsWith('### one\n# about one\nGET https://a.test/1\n'), reason: 'with its note');
    expect(HttpFile.parse(moved).requests.first.takes.single.name, 'x');
    expect(names(f.reorder(2, 0)), ['three', 'one', 'two']);
    final bare = HttpFile.parse('GET https://a.test/1\n\n### b\nGET https://a.test/2\n').reorder(0, 1);
    expect(bare, '### b\nGET https://a.test/2\n\n###\nGET https://a.test/1\n');

    final path = '${home.path}/a.http';
    File(path).writeAsStringSync(text);
    final s = await HttpSource.load(path);
    File(path).writeAsStringSync('$text\n\n### four\nGET https://a.test/4\n');
    await expectLater(s.reorder(0, 1), throwsA(isA<ChangedMeanwhile>()));
  });

  testWidgets('a group is run', (tester) async {
    final file = File('${home.path}/Shop.http')
      ..writeAsStringSync(
        '### Log in\nGET https://a.test/1\n\n### Bad\nGET https://refused.test/\n\n'
        '### Live\nWEBSOCKET wss://a.test/ws\n\n### Remove\nDELETE https://a.test/2\n',
      );
    final s = FakeSession([record(1, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.pumpAndSettle();
    }

    await tester.tap(tip('API requests'));
    await settle();
    await tester.tap(find.text('Shop'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Run all…'));
    await settle();
    final sheet = find.byType(RunSheet);
    Finder within(Finder f) => find.descendant(of: sheet, matching: f);
    expect(within(find.text('Run “Shop”')), findsOneWidget);
    expect(s.fake.sent, isEmpty, reason: 'nothing goes out on its own');

    await tester.tap(within(find.text('Run')));
    await settle();
    expect([for (final r in s.fake.sent) r['url']], ['https://a.test/1'], reason: 'it stops at the one that fails');
    expect(within(find.text('2 / 3')), findsOneWidget);
    expect(within(find.text('1 failed')), findsOneWidget);
    await tester.tap(within(find.text('Bad')));
    await tester.pumpAndSettle();
    expect(within(find.text('refused')), findsOneWidget);
    await tester.tap(within(find.text('Log in')));
    await settle();
    expect(within(find.byType(DetailPane)), findsOneWidget);
    await tester.tap(find.descendant(of: within(find.byType(DetailPane)), matching: tip('Close')));
    await settle();
    expect(within(find.byType(DetailPane)), findsNothing);

    s.fake.sent.clear();
    await tester.tap(within(find.text('Stop at the first failure')));
    await tester.pumpAndSettle();
    await tester.tap(within(find.byType(Checkbox)).first);
    await tester.pumpAndSettle();
    await tester.tap(within(find.text('Run')));
    await settle();
    expect([for (final r in s.fake.sent) r['method']], ['DELETE']);

    // By hand: up two places.
    final drag = await tester.startGesture(tester.getCenter(within(find.text('Remove'))));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await settle();
    expect(file.readAsStringSync(), startsWith('### Remove\n'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a call that failed counts although HTTP has 200', (tester) async {
    final path = '${home.path}/a.http';
    File(path).writeAsStringSync('### a\nPOST https://a.test/x.Y/Z\n');
    final s = FakeSession([record(1, 200)], home: home.path);
    s.fake.answers = webCallId;
    await tester.runAsync(() async {
      final run = GroupRun(s, path);
      await run.start();
      expect(run.items.single.state, RunState.failed);
      run.dispose();
    });
  });

  testWidgets('it can be stopped, and does not wait forever', (tester) async {
    final path = '${home.path}/a.http';
    File(path).writeAsStringSync('### a\nGET https://a.test/\n\n### b\nGET https://a.test/\n');
    final s = FakeSession([record(1, 200)], home: home.path);
    await tester.runAsync(() async {
      s.fake.pending = true;
      final run = GroupRun(s, path, patience: const Duration(milliseconds: 100))..setStopAtFailure(false);
      await run.start();
      expect([for (final i in run.items) i.problem], [isA<TookTooLong>(), isA<TookTooLong>()]);
      final again = GroupRun(s, path);
      final done = again.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      again.stop();
      await done;
      expect([for (final i in again.items) i.state], [RunState.waiting, RunState.waiting]);
      expect(again.running, isFalse);
      final left = GroupRun(s, path);
      final gone = left.start();
      left.dispose();
      await gone;
      run.dispose();
      again.dispose();
    });
  });
}
