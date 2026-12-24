import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapira/ui/sheet.dart';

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
    await tester.tap(find.text('Edit as text'));
    await tester.pumpAndSettle();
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
    await tester.tap(tip('Close').last);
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
    await tester.tap(tip('Close').last);
    await settle(tester);
    await tester.tap(tip('Take off this list. The file stays.').last);
    await settle(tester);
    expect(s.prefs.httpFiles, [shop.path]);
    s.prefs.saveNow();
  });

  testWidgets('an environment gives the variables their values', (tester) async {
    own().writeAsStringSync('### Who\nGET {{host}}/me\nAuthorization: Bearer {{token}}\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(tip('Edit environments'));
    await tester.pumpAndSettle();
    Finder hinted(String hint) =>
        find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint, skipOffstage: false);
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.enterText(hinted('Name'), 'host');
    await tester.enterText(hinted('Value'), 'http://localhost:3000');
    await tap(find.text('Add a variable'));
    await tester.enterText(hinted('Name').last, 'token');
    await tester.enterText(hinted('Value').last, 'dev-token');
    await tap(tip('Kept in the file that can be shared. Click to keep it private.').last);

    // Another one starts with the same names.
    await tap(tip('Add an environment'));
    await tester.enterText(hinted('Value').first, 'https://api.test');
    await tester.enterText(hinted('Value').last, 'live-token');
    await tap(find.text('Save'));
    expect(find.text('An environment has no name.'), findsOneWidget);
    await tester.enterText(
      find
          .descendant(
            of: find.ancestor(of: find.text('Name'), matching: find.byType(Field)),
            matching: find.byType(TextField),
          )
          .first,
      'prod',
    );
    await tap(find.text('Save'));
    expect(find.text('Edit environments'), findsNothing);
    expect(File('${home.path}/http-client.env.json').readAsStringSync(), isNot(contains('token')));
    expect(File('${home.path}/http-client.private.env.json').readAsStringSync(), contains('live-token'));
    expect(s.prefs.environment.value, 'prod', reason: 'the first ones are put to use');

    await tester.tap(find.text('Who'));
    await tester.pumpAndSettle();
    expect(find.text('https://api.test/me'), findsOneWidget);
    await tester.tap(find.text('prod').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'dev'));
    await tester.pumpAndSettle();
    expect(find.text('http://localhost:3000/me'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(s.fake.sent.single['url'], 'http://localhost:3000/me');
    expect(s.fake.sent.single['headers'], 'Authorization: Bearer dev-token');

    // Removing the one in use leaves none.
    await tap(tip('Close').last);
    await tap(tip('Edit environments'));
    await tap(find.text('Remove this environment'));
    await tap(find.text('Save'));
    expect(s.prefs.environment.value, isEmpty);
    await tester.tap(tip('Send').last);
    await settle(tester);
    expect(find.textContaining('No value for: host, token.'), findsOneWidget);
    s.prefs.saveNow();
  });

  testWidgets('values of the answer become variables', (tester) async {
    own().writeAsStringSync('### Login\nPOST https://a.test/login\n\n### Who\nGET https://a.test/{{who}}/{{n}}\n');
    final private = File('${home.path}/http-client.private.env.json');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Variables from the response'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take a value from the response'));
    await tester.pumpAndSettle();
    Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
    await tester.enterText(hinted('token'), 'who');
    await tester.enterText(hinted('data.token'), 'user[*]');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.textContaining('is not the path of a single value'), findsOneWidget);
    await tester.enterText(hinted('data.token'), 'user.name');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(own().readAsStringSync(), contains('client.global.set("who", response.body.user.name);'));
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(find.text('Saved: who (All environments)'), findsOneWidget);
    expect(private.readAsStringSync(), contains('"who": "Ada"'));

    // By hand, and from then on by itself.
    await tester.tap(find.textContaining('42', findRichText: true).last, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save as a variable…'));
    await tester.pumpAndSettle();
    expect(find.text('Do this each time “Login” is sent'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'n');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await settle(tester);
    expect(private.readAsStringSync(), contains('"n": "42"'));
    expect(own().readAsStringSync(), contains('client.global.set("n", response.body.count);'));
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(find.text('Variables from the response 2'), findsOneWidget, reason: 'the window knows what was added');
    expect(find.text('Saved: who, n (All environments)'), findsOneWidget);
    await tester.tap(tip('Close').last);
    await settle(tester);
    await tester.tap(tip('Send').last);
    await settle(tester);
    expect(s.fake.sent.last['url'], 'https://a.test/Ada/42');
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
      await tester.tap(find.byIcon(CupertinoIcons.slider_horizontal_3).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(CupertinoIcons.xmark).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(CupertinoIcons.paperplane).first, warnIfMissed: false);
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      s.select(1);
    }
  });
}
