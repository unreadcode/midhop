import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/ui/draft_pages.dart';
import 'package:midhop/ui/drafts.dart';
import 'package:midhop/ui/library_pane.dart';
import 'package:midhop/ui/panel.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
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

  Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);

  Future<void> menu(WidgetTester tester, String on, String item, [String? then]) async {
    final row = find.descendant(of: find.byType(LibraryPane), matching: find.text(on));
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(MenuItemButton), matching: find.text(item)).evaluate().isEmpty
          ? find.text(item).last
          : find.descendant(of: find.byType(MenuItemButton), matching: find.text(item)),
    );
    await tester.pumpAndSettle();
    if (then == null) return;
    await tester.tap(find.widgetWithText(MenuItemButton, then));
    await tester.pumpAndSettle();
  }

  Finder field(int i) => find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)).at(i);

  testWidgets('a captured request is kept, changed, sent and removed', (tester) async {
    final s = await open(tester);
    s.select(2);
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.keyS);
    expect(find.text('POST /v1/items/2'), findsOneWidget, reason: 'a name to start from');
    await tester.enterText(field(0), 'New item');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Saved to API requests'), findsOneWidget);
    expect(
      own().readAsStringSync(),
      '### New item\n'
      'POST https://api.example.com/v1/items/2?with=a-rather-long-query-string\n'
      'accept: */*\nauthorization: Bearer abc\ncontent-type: application/x-www-form-urlencoded\n'
      '\nname=Ada+L&city=Z%C3%BCrich&x\n',
    );

    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('New item').first);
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
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(s.fake.sent.single['body'], 'name=Eve');
    expect(s.selected, 2, reason: 'the captured requests stay as they are');

    await menu(tester, 'New item', 'Delete');
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle(tester);
    expect(own().readAsStringSync().trim(), isEmpty);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, 'Save')).onPressed,
      isNotNull,
      reason: 'what is open can be kept again',
    );
  });

  testWidgets('files of others are shown, with their variables', (tester) async {
    final shop = File('${home.path}/shop/shop.http')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '@host = https://shop.test\n\n### List\nGET {{host}}/items\n\n### Who\nGET {{host}}/{{user}}\n',
      );
    own().writeAsStringSync('### Mine\nGET https://mine.test/\n');
    final s = await open(tester);
    s.prefs.httpFiles = [shop.path, '${home.path}/shop/gone.http'];
    await press(tester, LogicalKeyboardKey.keyB);
    expect(find.text('Mine'), findsOneWidget);
    expect(find.text('shop.http'), findsOneWidget);
    await tester.tap(find.text('Who'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(find.textContaining('No value for: user.'), findsWidgets);
    expect(s.fake.sent, isEmpty);

    await tester.enterText(hinted('Find by name or URL'), 'list');
    await tester.pumpAndSettle();
    expect(find.text('Mine'), findsNothing);
    await tester.tap(find.text('List'));
    await tester.pumpAndSettle();
    expect(find.text('{{host}}/items'), findsWidgets, reason: 'one edits what is in the file');
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(s.fake.sent.single['url'], 'https://shop.test/items');
    await tester.enterText(hinted('Find by name or URL'), '');
    await tester.pumpAndSettle();
    await menu(tester, 'gone.http', 'Take off this list. The file stays.');
    await settle(tester);
    expect(s.prefs.httpFiles, [shop.path]);
    s.prefs.saveNow();
  });

  testWidgets('requests are kept in groups', (tester) async {
    own().writeAsStringSync('### Mine\nGET https://mine.test/\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    Future<void> name(String text) async {
      await tester.enterText(field(0), text);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Save')));
      await settle(tester);
    }

    await tester.tap(tip('New group'));
    await tester.pumpAndSettle();
    await name('Users');
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(tip('New group'));
    await tester.pumpAndSettle();
    await name('Users');
    expect(find.text('There is a group named “Users”.'), findsOneWidget);
    await name('Shop');
    final users = File('${home.path}/Users.http'), shop = File('${home.path}/Shop.http');
    expect((users.existsSync(), shop.existsSync()), (true, true));

    // A new one goes to the group that it was started from.
    await menu(tester, 'Users', 'New request');
    await newRequest(tester, asked: true);
    await tester.enterText(hinted('https://'), 'https://a.test/me');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await settle(tester);
    await name('Me');
    expect(users.readAsStringSync(), '### Me\nGET https://a.test/me\n');

    await tester.tap(find.text('Mine'));
    await tester.pumpAndSettle();
    await menu(tester, 'Mine', 'Move to', 'Shop');
    await settle(tester);
    expect(shop.readAsStringSync(), contains('https://mine.test/'));
    expect(own().readAsStringSync(), isNot(contains('mine')));
    await menu(tester, 'Shop', 'Rename');
    await name('Store');
    expect(shop.existsSync(), isFalse);

    // What is open went along.
    await tester.enterText(hinted('https://').last, 'https://mine.test/2');
    await tester.pumpAndSettle();
    expect(tip('Not saved'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Save').last);
    await settle(tester);
    expect(File('${home.path}/Store.http').readAsStringSync(), contains('https://mine.test/2'));

    await menu(tester, 'Store', 'Delete');
    expect(find.text('“Store” and the request in it are deleted for good.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle(tester);
    expect(File('${home.path}/Store.http').existsSync(), isFalse);
    await tester.tap(find.text('Users'));
    await tester.pumpAndSettle();
    expect(find.text('Me'), findsOneWidget, reason: 'the tab only, the group is closed');
    s.prefs.saveNow();
  });

  testWidgets('a tab can be given a name', (tester) async {
    own().writeAsStringSync('### Mine\nGET https://mine.test/\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    Finder tab(String title) => find.descendant(of: find.byType(DraftPages), matching: find.text(title));
    Future<void> twice(String title) async {
      await tester.tap(tab(title));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(tab(title));
      await tester.pumpAndSettle();
    }

    // For which no group was chosen yet.
    Drafts.of(s).open(RequestDraft());
    await tester.pumpAndSettle();
    await tester.enterText(hinted('https://'), 'https://www.a.test');
    await tester.pumpAndSettle();
    await twice('www.a.test');
    expect(tester.widget<TextField>(hinted('Name').first).controller!.text, 'www.a.test');
    await tester.enterText(hinted('Name').first, 'Home');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tab('Home'), findsNothing);
    await twice('www.a.test');
    await tester.enterText(hinted('Name').first, ' Home ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tab('Home'), findsOneWidget);

    // It is the name to start from, and another one counts as well.
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await settle(tester);
    expect(tester.widget<TextField>(field(0)).controller!.text, 'Home');
    await tester.enterText(field(0), 'Start');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Save')));
    await settle(tester);
    expect(tab('Start'), findsOneWidget);

    // One that is kept gets it in the file at once. Clicking elsewhere is enough.
    await tester.tap(tab('Start'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(hinted('Name').first, 'Front page');
    await tester.tap(hinted('https://'));
    await settle(tester);
    expect(own().readAsStringSync(), '### Mine\nGET https://mine.test/\n\n### Front page\nGET https://www.a.test\n');
    expect(find.text('Front page'), findsNWidgets(2), reason: 'in the tab and in the list');
    expect(tip('Not saved'), findsNothing);
    s.prefs.saveNow();
  });

  testWidgets('an environment gives the variables their values', (tester) async {
    own().writeAsStringSync('### Who\nGET {{host}}/me\nAuthorization: Bearer {{token}}\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(tip('Edit environments'));
    await tester.pumpAndSettle();
    Finder hinted(String hint) => find.descendant(
      of: find.byType(Dialog),
      matching: find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint, skipOffstage: false),
      skipOffstage: false,
    );
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.enterText(hinted('Name').at(1), 'host');
    await tester.pumpAndSettle();
    await tester.enterText(hinted('Value').first, 'http://localhost:3000');
    await tester.pumpAndSettle();
    await tester.enterText(hinted('Name').last, 'token');
    await tester.pumpAndSettle();
    await tester.enterText(hinted('Value').at(1), 'dev-token');
    await tap(find.byIcon(CupertinoIcons.lock_open).last);

    // Another one starts with the same names.
    await tap(find.text('Add an environment'));
    await tester.enterText(hinted('Value').first, 'https://api.test');
    await tester.enterText(hinted('Value').at(1), 'live-token');
    await tap(find.widgetWithText(FilledButton, 'Save'));
    expect(find.text('An environment has no name.'), findsOneWidget);
    await tester.enterText(hinted('Name').first, 'prod');
    await tap(find.widgetWithText(FilledButton, 'Save'));
    expect(find.byType(Dialog), findsNothing);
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
    await tap(tip('Edit environments'));
    await tap(tip('Remove this environment'));
    await tap(find.widgetWithText(FilledButton, 'Save'));
    expect(s.prefs.environment.value, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(find.textContaining('No value for: host'), findsWidgets);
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
    await tester.tap(find.text('Who'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(s.fake.sent.last['url'], 'https://a.test/Ada/42');
    s.prefs.saveNow();
  });

  testWidgets('a value goes to the environment that the request was sent in', (tester) async {
    own().writeAsStringSync(
      '### Login\nPOST https://a.test/login\n\n> {% client.global.set("who", response.body.user.name) %}\n',
    );
    File('${home.path}/http-client.env.json').writeAsStringSync('{"dev": {"a": "1"}, "live": {"a": "2"}}');
    final s = await open(tester);
    s.prefs.environment.value = 'dev';
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    s.fake.slow = gate.future;
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    s.prefs.environment.value = 'live';
    gate.complete();
    await settle(tester);
    expect(s.fake.sent, hasLength(1));
    final kept = Environments.near(own().path);
    expect((kept.values('dev')['who'], kept.values('live')['who']), ('Ada', null));
    s.prefs.saveNow();
  });

  testWidgets('of two requests with one name, the one that is open is changed', (tester) async {
    own().writeAsStringSync('### Me\nGET https://a.test/me\nX-As: ada\n\n### Me\nGET https://a.test/me\nX-As: bob\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('Me').first);
    await settle(tester);
    await tester.tap(find.text('Checks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add a check'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    final d = Drafts.of(s).current!;
    expect((d.saved!.headers, d.changed), ('X-As: ada', false));
    expect([for (final r in HttpFile.parse(own().readAsStringSync()).requests) r.checks.length], [1, 0]);
    s.prefs.saveNow();
  });

  testWidgets('a WebSocket stays one when a variable stands for its server', (tester) async {
    final env = File('${home.path}/http-client.env.json')
      ..writeAsStringSync(r'{"$shared": {"baseUrl": "wss://a.test"}}');
    own().writeAsStringSync('### Live\nWEBSOCKET {{baseUrl}}/live\n');
    final s = await open(tester);
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('Live'));
    await settle(tester);
    final d = Drafts.of(s).current!;
    expect((d.method, d.changed), ('WS', false));
    await tester.enterText(hinted('wss://'), '{{baseUrl}}/live2');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(own().readAsStringSync(), contains('WEBSOCKET {{baseUrl}}/live2'));
    // What the variable stands for decides in the end.
    env.writeAsStringSync(r'{"$shared": {"baseUrl": "https://a.test"}}');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await settle(tester);
    expect((s.fake.sent.last['method'], s.fake.sent.last['url']), ('GET', 'https://a.test/live2'));
    s.prefs.saveNow();
  });

  testWidgets('both halves of the page have room at the smallest window', (tester) async {
    own().writeAsStringSync('### Mine\nGET https://a.test/x\n');
    // The letters of the font for tests are as wide as these.
    final s = await open(tester, locale: const Locale('zh'), size: const Size(960, 480));
    s.fake.text = '{"code":0,"data":{"items":[{"name":"Ada","n":1},{"name":"Bob","n":2}]}}';
    await press(tester, LogicalKeyboardKey.keyB);
    await tester.tap(find.text('Mine'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await settle(tester);
    await tester.tap(find.text('表格'));
    await settle(tester);
    await tester.tap(find.text('头信息').first);
    await tester.pumpAndSettle();
    final divider = find.byWidgetPredicate((w) => w is Gutter && w.axis == Axis.vertical).last;
    for (final by in [600.0, -900.0]) {
      await tester.drag(divider, Offset(0, by));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$by');
    }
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
      await tester.tap(find.byIcon(CupertinoIcons.chevron_left_slash_chevron_right));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(CupertinoIcons.slider_horizontal_3).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(CupertinoIcons.xmark).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(CupertinoIcons.folder_badge_plus));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      s.select(1);
    }
  });
}
