import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/check.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/run.dart';
import 'package:midhop/engine/take.dart';
import 'package:midhop/ui/checks.dart';
import 'package:midhop/ui/detail.dart';
import 'package:midhop/ui/run_group.dart';

import 'fakes.dart';

/// Its engine can be replaced by a new one, whose records have the same numbers.
class _Restarted extends FakeSession {
  _Restarted({super.home}) : super([]);
  FakeClient? next;

  @override
  EngineClient? get client => next ?? fake;
  @override
  EngineClient get connected => next ?? fake;

  void again() {
    next = FakeClient();
    tick++;
    notifyListeners();
  }
}

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.pumpAndSettle();
  }

  Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
  Finder told(String start) => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(start));

  const ok = Check.status(CheckHow.equal, '200'), refused = Check.status(CheckHow.equal, '403');
  const ada = Check.json('user.name', CheckHow.equal, 'Ada'), bob = Check.json('user.name', CheckHow.equal, 'Bob');

  Future<RunItem> run(FakeSession s, Saved r) async {
    final path = '${home.path}/a.http';
    File(path).writeAsStringSync(HttpFile.parse('').add(r));
    final run = GroupRun(s, path);
    await run.start();
    final item = run.items.single;
    run.dispose();
    return item;
  }

  testWidgets('a run goes by the checks if there are some', (tester) async {
    final s = FakeSession([record(1, 200)], home: home.path);
    const r = Saved(url: 'https://a.test/');
    await tester.runAsync(() async {
      expect((await run(s, r)).state, RunState.passed);
      expect((await run(s, r.checking(const [ok, ada]))).state, RunState.passed);
      final bad = await run(s, r.checking(const [ok, bob, refused]));
      expect(bad.state, RunState.failed);
      expect([for (final c in bad.broken) c.check], const [bob, refused]);
      expect([for (final c in bad.broken) c.found], ['Ada', '200']);
      final missing = await run(s, r.checking(const [ok]).taking(const [Take('x', 'none')]));
      expect(missing.state, RunState.failed, reason: 'a value to take is missing all the same');
      expect(missing.broken, isEmpty);

      s.fake.asks = true; // answers 403
      expect((await run(s, r)).state, RunState.failed);
      expect((await run(s, r.checking(const [refused, ada]))).state, RunState.passed);
      expect((await run(s, r.checking(const [ok]))).state, RunState.failed);
      expect((await run(s, const Saved(url: 'https://refused.test/', checks: [refused]))).state, RunState.failed);
    });
  });

  testWidgets('a check excuses only the kind of error that it is about', (tester) async {
    final s = FakeSession([record(1, 200)], home: home.path);
    const r = Saved(url: 'https://a.test/'), there = Check.json('user.name', CheckHow.exists);
    await tester.runAsync(() async {
      s.fake.asks = true; // answers 403
      expect((await run(s, r.checking(const [there]))).state, RunState.failed, reason: 'nobody asked for a 403');
      s.fake
        ..asks = false
        ..answers = faultId;
      final hidden = await run(s, r.checking(const [ok, there]));
      expect(hidden.broken, isEmpty);
      expect(hidden.state, RunState.failed, reason: 'GraphQL reports errors with a 200');
      s.fake.answers = webCallId;
      expect((await run(s, r.checking(const [ok]))).state, RunState.failed, reason: 'and so does gRPC');
    });
  });

  testWidgets('the window tells which checks do not hold', (tester) async {
    final path = '${home.path}/Shop.http';
    File(
      path,
    ).writeAsStringSync(HttpFile.parse('').add(const Saved(name: 'Mine', url: 'https://a.test/', checks: [ok, bob])));
    final s = FakeSession([record(1, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 800));
    showRun(tester.element(find.byType(Scaffold).first), s, path).ignore();
    await settle(tester);
    final sheet = find.byType(RunSheet);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Run')));
    await settle(tester);
    expect(find.descendant(of: sheet, matching: find.text('1 failed')), findsOneWidget);
    const text = 'Does not hold: user.name equals Bob. Found: Ada';
    expect(told(text), findsOneWidget);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Mine')));
    await settle(tester);
    expect(find.descendant(of: sheet, matching: find.text(text)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the response stays in sight however much does not hold', (tester) async {
    final path = '${home.path}/Shop.http';
    File(path).writeAsStringSync(
      HttpFile.parse('').add(
        Saved(
          name: 'Mine',
          url: 'https://a.test/',
          checks: [
            Check.json('user.name', CheckHow.equal, 'x' * 3600),
            for (var i = 0; i < 30; i++) Check.json('data.field$i', CheckHow.exists),
          ],
        ),
      ),
    );
    final s = FakeSession([record(1, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 800));
    showRun(tester.element(find.byType(Scaffold).first), s, path).ignore();
    await settle(tester);
    final sheet = find.byType(RunSheet);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Run')));
    await settle(tester);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Mine')));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(DetailPane)).height, greaterThan(200));
  });

  testWidgets('the records of another engine are not compared', (tester) async {
    File(
      '${home.path}/Shop.http',
    ).writeAsStringSync(HttpFile.parse('').add(const Saved(name: 'Mine', url: 'https://mine.test/a', checks: [ok])));
    final s = _Restarted(home: home.path)..fake.pending = true;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 800));
    await tester.tap(tip('API requests'));
    await settle(tester);
    await tester.tap(find.text('Mine'));
    await settle(tester);
    // It never settles while the answer is on its way.
    Future<void> wait() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await wait();
    s.again();
    await wait();
    expect(s.next!.sent, isEmpty);
    expect(find.text('Checks 1/1'), findsNothing);
    s.prefs.saveNow();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('changes can be saved again and again after sending', (tester) async {
    final file = File('${home.path}/Shop.http')
      ..writeAsStringSync(
        HttpFile.parse(
          '',
        ).add(const Saved(name: 'Mine', url: 'https://mine.test/', takes: [Take('name', 'user.name')])),
      );
    Saved kept() => HttpFile.parse(file.readAsStringSync()).requests.single;
    final s = FakeSession([record(1, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 800));
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await settle(tester);
    }

    final save = find.widgetWithText(TextButton, 'Save'), send = find.widgetWithText(FilledButton, 'Send');
    await tap(tip('API requests'));
    await tap(find.text('Mine'));
    await tap(send);
    await tap(find.textContaining('Variables from the response').first);
    await tap(find.byTooltip('Remove this value'));
    await tap(find.text('Checks'));
    await tap(find.text('Add a check'));
    await tap(save);
    expect(kept().checks, const [ok]);
    expect(kept().takes, isEmpty);
    Environments.near(file.path).put('', {'name': 'by hand'});
    await tap(send);
    expect(tester.widget<TextButton>(save).onPressed, isNull, reason: 'nothing was typed');
    expect(
      Environments.near(file.path).values(Environments.shared)['name'],
      'by hand',
      reason: 'a value that is not taken any more',
    );
    await tester.enterText(find.descendant(of: find.byType(ChecksView), matching: find.byType(TextField)), '403');
    await settle(tester);
    await tap(save);
    expect(find.textContaining('changed meanwhile'), findsNothing);
    expect(kept().checks, const [refused]);
    expect(kept().takes, isEmpty);
  });

  for (final (locale, size) in [
    (const Locale('en'), const Size(960, 600)),
    (const Locale('zh'), const Size(1280, 800)),
  ]) {
    testWidgets('checks are written, kept and compared in $locale', (tester) async {
      final english = locale.languageCode == 'en';
      final file = File('${home.path}/Shop.http')
        ..writeAsStringSync('### Mine\nGET https://mine.test/\n\n> {% client.log("mine") %}\n');
      Future<FakeSession> start() async {
        await tester.pumpWidget(const SizedBox());
        final s = FakeSession([record(1, 200)], home: home.path);
        await pump(tester, s, locale, Brightness.dark, size);
        await tester.tap(tip(english ? 'API requests' : 'API 管理'));
        await settle(tester);
        return s;
      }

      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      final view = find.byType(ChecksView);
      Finder within(Finder f) => find.descendant(of: view, matching: f);
      Finder part([String count = '']) => find.text('${english ? 'Checks' : '检查'}$count');
      final add = find.text(english ? 'Add a check' : '添加检查');
      final save = find.widgetWithText(TextButton, english ? 'Save' : '保存');
      final send = find.widgetWithText(FilledButton, english ? 'Send' : '发送');

      var s = await start();
      expect(part(), findsNothing, reason: 'only for one that is kept');
      await tap(find.text('Mine'));
      await settle(tester);
      await tap(part());
      await tap(add);
      expect(tester.widget<TextField>(hinted('200')).controller!.text, '200');
      await tap(add);
      await tap(within(find.text(english ? 'Status code' : '状态码')).last);
      await tap(find.text('JSON').last);
      expect(hinted('data.id'), findsOneWidget);
      await tester.enterText(hinted('data.id'), 'user.');
      await tester.pumpAndSettle();
      await tap(save);
      await settle(tester);
      expect(find.textContaining('“user.”'), findsOneWidget);
      expect(file.readAsStringSync(), isNot(contains('client.test')));
      await tester.pump(const Duration(seconds: 1));

      s = await start();
      await tap(part(' 2'));
      expect(find.text('user.'), findsOneWidget, reason: 'what was typed is there after a restart');
      await tester.enterText(hinted('data.id'), r'$.user.name');
      await tester.pumpAndSettle();
      await tap(within(find.text(english ? 'is there' : '存在')));
      await tap(find.text(english ? 'equals' : '等于').last);
      await tester.enterText(find.descendant(of: view, matching: find.byType(TextField)).last, 'Bob');
      await tester.pumpAndSettle();
      await tap(send);
      await settle(tester);
      expect(s.fake.sent, hasLength(1));
      expect(part(' 1/2'), findsOneWidget);
      expect(told(english ? 'Holds: 200' : '符合：200'), findsOneWidget);
      final wrong = told(
        english ? r'Does not hold: $.user.name equals Bob. Found: Ada' : r'不符合：$.user.name 等于 Bob。实际：Ada',
      );
      expect(wrong, findsOneWidget);
      await tester.enterText(find.descendant(of: view, matching: find.byType(TextField)).last, 'Ada');
      await tester.pumpAndSettle();
      expect(wrong, findsNothing, reason: 'nobody compared the new value yet');
      expect(part(' 2'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      s = await start(); // every record has the same number here
      await tap(part(' 2'));
      await tap(send);
      await settle(tester);
      expect(part(' 2/2'), findsOneWidget);

      await tap(save);
      await settle(tester);
      final kept = HttpFile.parse(file.readAsStringSync()).requests.single;
      expect(kept.checks, const [ok, ada]);
      expect(file.readAsStringSync(), contains('client.log("mine")'));
      expect(tester.widget<TextButton>(save).onPressed, isNull, reason: 'nothing is left to keep');

      await tap(within(tip(english ? 'Remove' : '移除')).first);
      await tap(save);
      await settle(tester);
      expect(HttpFile.parse(file.readAsStringSync()).requests.single.checks, const [ada]);
      expect(tester.takeException(), isNull);
    });
  }
}
