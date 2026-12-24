import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/draft_pages.dart';
import 'package:midhop/ui/drafts.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));
  File file(String name) => File('${home.path}/$name');
  Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
  Finder tab(String title) => find.descendant(of: find.byType(DraftPages), matching: find.text(title));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pumpAndSettle();
    }
  }

  /// Starts the app, as after a restart if it was open before.
  Future<FakeSession> start(WidgetTester tester, {bool page = true}) async {
    await tester.pumpWidget(const SizedBox());
    final s = FakeSession([for (var i = 1; i <= 5; i++) record(i, 200)], home: home.path);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    if (page) {
      await tester.tap(tip('API requests'));
      await settle(tester);
      if (find.byType(ComposePage).evaluate().isEmpty) await newRequest(tester);
    }
    return s;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets('what was written is there after a restart', (tester) async {
    file('favorites.http').writeAsStringSync('### Mine\nGET https://mine.test/\n');
    var s = await start(tester);
    await tester.enterText(hinted('https://'), 'https://a.test/half?x=1&y=2');
    await tester.pumpAndSettle();
    await tap(tester, tip('Send this one').first);
    Drafts.of(s).current!.rename('Half');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Body'));
    await tap(tester, find.descendant(of: find.byType(ComposePage), matching: find.text('JSON')));
    await tester.enterText(find.byType(TextField).last, '{"a":');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Mine'));
    await tester.enterText(hinted('https://'), 'https://mine.test/new');
    await tester.pumpAndSettle();
    expect(file('drafts.json').existsSync(), isFalse, reason: 'not with every key');
    await tester.pump(const Duration(seconds: 1));
    expect(file('drafts.json').existsSync(), isTrue);

    s = await start(tester, page: false);
    expect(find.byType(DraftPages), findsNothing, reason: 'it starts with what is captured');
    await tap(tester, tip('API requests'));
    await settle(tester);
    expect(find.text('https://mine.test/new'), findsOneWidget, reason: 'the tab that was in front');
    expect(tip('Not saved'), findsOneWidget);
    await tap(tester, find.widgetWithText(TextButton, 'Save'));
    await settle(tester);
    expect(file('favorites.http').readAsStringSync(), '### Mine\nGET https://mine.test/new\n');

    await tap(tester, tab('Half'));
    expect(find.text('{"a":'), findsOneWidget);
    expect(find.text('https://a.test/half?y=2'), findsOneWidget);
    await tap(tester, find.text('Query 1'));
    await tap(tester, tip('Send this one').first);
    expect(find.text('https://a.test/half?x=1&y=2'), findsOneWidget, reason: 'what is turned off is still there');
  });

  testWidgets('a closed tab can be opened again', (tester) async {
    await start(tester);
    await tester.enterText(hinted('https://'), 'https://a.test/one');
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyN);
    await newRequest(tester, asked: true);
    await tester.enterText(hinted('https://'), 'https://a.test/two');
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, tip('Close').first);
    await tap(tester, tip('Close').first);
    expect(find.byType(ComposePage), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(file('drafts.json').existsSync(), isFalse, reason: 'nothing of a closed one stays on the disk');

    await press(tester, LogicalKeyboardKey.keyT, shift: true);
    expect(find.text('https://a.test/two'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyT, shift: true);
    expect(find.text('https://a.test/one'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyT, shift: true);
    expect(tester.widgetList(find.byType(ComposePage, skipOffstage: false)), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('one whose file was changed elsewhere can be kept anew', (tester) async {
    file('Shop.http').writeAsStringSync('### Mine\nGET https://mine.test/\n');
    var s = await start(tester);
    await tap(tester, find.text('Mine'));
    await tester.enterText(hinted('https://'), 'https://mine.test/new');
    await tester.pump(const Duration(seconds: 1));
    file('Shop.http').writeAsStringSync('### Mine\nGET https://other.test/\n');
    s = await start(tester);
    final d = Drafts.of(s).current!;
    expect((d.saved, d.name, d.group), (null, 'Mine', file('Shop.http').path));
    expect(find.text('https://mine.test/new'), findsOneWidget);
    expect(file('Shop.http').readAsStringSync(), contains('other.test'));
  });

  testWidgets('a captured request goes on without its record', (tester) async {
    var s = await start(tester, page: false);
    s.select(2);
    await press(tester, LogicalKeyboardKey.keyE);
    await tester.pump(const Duration(seconds: 1));
    s = await start(tester);
    await tap(tester, find.widgetWithText(FilledButton, 'Send'));
    expect(s.fake.sent.single, {
      'method': 'POST',
      'url': 'https://api.example.com/v1/items/2?with=a-rather-long-query-string',
      'headers': 'accept: */*\nauthorization: Bearer abc\ncontent-type: application/x-www-form-urlencoded',
      'body': 'name=Ada+L&city=Z%C3%BCrich&x',
      'from': 0,
    });
  });

  testWidgets('a file that cannot be read does no harm', (tester) async {
    for (final text in ['{', '{"drafts":[{"written":{"url":1}}]}', '[]']) {
      file('drafts.json').writeAsStringSync(text);
      final s = await start(tester);
      expect(find.byType(ComposePage), findsOneWidget);
      expect(Drafts.of(s).list.length, 1);
      expect(file('drafts.json.bad').readAsStringSync(), text);
      await tester.pump(const Duration(seconds: 1)); // nothing is left to be written
    }
  });

  testWidgets('a body that is not text is missed, and the page says so', (tester) async {
    file('drafts.json').writeAsStringSync(
      jsonEncode({
        'current': 0,
        'drafts': [
          {
            'written': {'method': 'POST', 'url': 'https://a.test/up', 'captured': true, 'body_kept': true},
          },
        ],
      }),
    );
    await start(tester);
    expect(find.textContaining('was not kept when Midhop was closed'), findsOneWidget);
  });
}
