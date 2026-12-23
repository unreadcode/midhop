import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('tapira'));
  tearDown(() => home.deleteSync(recursive: true));
  File own() => File('${home.path}/favorites.http');

  /// Lets files be read and written, which the clock of a test does not.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<FakeSession> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    Size size = const Size(1280, 800),
  }) async {
    final s = FakeSession([for (var i = 1; i <= 3; i++) record(i, 200)], home: home.path);
    await pump(tester, s, locale, Brightness.dark, size);
    return s;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Finder field(int i) => find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)).at(i);

  testWidgets('a captured request is kept, changed, sent and removed', (tester) async {
    final s = await open(tester);
    await tester.tap(tip('Favorites'));
    await settle(tester);
    expect(find.textContaining('Right-click a request'), findsOneWidget);
    await tester.tap(tip('Close'));
    await tester.pumpAndSettle();

    s.select(2);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyS);
    expect(find.text('POST /v1/items/2'), findsOneWidget, reason: 'a name to start from');
    await tester.enterText(field(0), 'New item');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Added to favorites'), findsOneWidget);
    expect(
      own().readAsStringSync(),
      '### New item\n'
      'POST https://api.example.com/v1/items/2?with=a-rather-long-query-string\n'
      'accept: */*\nauthorization: Bearer abc\ncontent-type: application/x-www-form-urlencoded\n'
      '\nname=Ada+L&city=Z%C3%BCrich&x\n',
    );

    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('New item'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed, isNull);
    await tester.enterText(find.byType(TextField).last, 'name=Bob');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(own().readAsStringSync(), contains('\n\nname=Bob\n'));
    await tester.enterText(find.byType(TextField).last, 'name=Eve');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(own().readAsStringSync(), contains('\n\nname=Eve\n'), reason: 'once more without opening it again');
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    await tester.tap(tip('Send').last);
    await settle(tester);
    expect(s.fake.sent.single['body'], 'name=Eve');
    expect(find.byType(Dialog), findsNothing);
    expect(s.selected, 1);

    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(tip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle(tester);
    expect(own().readAsStringSync().trim(), isEmpty);
  });

  testWidgets('files of others are shown, with their variables', (tester) async {
    final shop = File('${home.path}/shop.http')
      ..writeAsStringSync(
        '@host = https://shop.test\n\n### List\nGET {{host}}/items\n\n### Who\nGET {{host}}/{{user}}\n',
      );
    own().writeAsStringSync('### Mine\nGET https://mine.test/\n');
    final s = await open(tester);
    s.prefs.httpFiles = [shop.path, '${home.path}/gone.http'];
    await press(tester, LogicalKeyboardKey.keyB);
    expect(find.text('My favorites'), findsOneWidget);
    expect(find.text('shop.http'), findsOneWidget);
    expect(find.textContaining('No such file'), findsOneWidget);
    expect(
      tester.getCenter(tip('Take off this list. The file stays.').first).dx,
      closeTo(tester.getCenter(tip('Delete').first).dx, 2),
    );
    await tester.tap(find.descendant(of: find.widgetWithText(InkWell, 'Who'), matching: tip('Send')));
    await settle(tester);
    expect(find.textContaining('No value for: user.'), findsOneWidget);
    expect(s.fake.sent, isEmpty);

    await tester.enterText(field(0), 'list');
    await tester.pumpAndSettle();
    expect(find.text('Mine'), findsNothing);
    await tester.tap(find.text('List'));
    await tester.pumpAndSettle();
    expect(find.text('{{host}}/items'), findsWidgets, reason: 'one edits what is in the file');
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(s.fake.sent.single['url'], 'https://shop.test/items');
    expect(find.byType(Dialog), findsNothing);

    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(tip('Take off this list. The file stays.').last);
    await settle(tester);
    expect(s.prefs.httpFiles, [shop.path]);
    s.prefs.saveNow();
  });

  testWidgets('it fits into the smallest window in every language', (tester) async {
    own().writeAsStringSync('### ${'long ' * 40}\nGET https://a.test/${'x' * 300}\n');
    for (final locale in const [
      Locale('en'),
      Locale('zh'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    ]) {
      final s = await open(tester, locale: locale, size: const Size(960, 480));
      s.prefs.httpFiles = ['${home.path}/${'gone' * 20}.http'];
      await tester.tap(find.byIcon(CupertinoIcons.star));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(CupertinoIcons.paperplane).first, warnIfMissed: false);
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      s.select(1);
    }
  });
}
