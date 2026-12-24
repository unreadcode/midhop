import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/written.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/drafts.dart';
import 'package:midhop/ui/favorites.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));
  File file(String name) => File('${home.path}/$name');
  Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
  final dialog = find.byType(AlertDialog);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pumpAndSettle();
    }
  }

  Future<FakeSession> start(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    final s = FakeSession([record(1, 200)], home: home.path);
    addTearDown(s.prefs.saveNow);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    return s;
  }

  Future<void> page(WidgetTester tester) async {
    await tester.tap(tip('API requests'));
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await settle(tester);
  }

  testWidgets('nothing is made before it was chosen', (tester) async {
    final s = await start(tester), drafts = Drafts.of(s);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect((dialog.evaluate().length, drafts.list.length, drafts.shown), (1, 0, false));
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);
    expect((drafts.list.length, drafts.shown), (0, false));
    await page(tester);
    expect((drafts.list.length, drafts.shown), (0, true));
    expect(find.byType(ComposePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a WebSocket is one before it has an address', (tester) async {
    file('Shop.http').writeAsStringSync('');
    final s = await start(tester);
    await page(tester);
    await newRequest(tester, name: ' Live\u00a0 feed ', kind: 'WebSocket', group: 'Shop');
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);
    expect(find.descendant(of: find.byType(ComposePage), matching: find.text('Body')), findsNothing);
    expect(tip('Method'), findsNothing);

    // The name and the group were chosen, so it does not ask again.
    await tester.enterText(hinted('wss://'), 'wss://a.test/live');
    await tester.pumpAndSettle();
    await save(tester);
    expect(dialog, findsNothing);
    expect(file('Shop.http').readAsStringSync(), '### Live feed\nWEBSOCKET wss://a.test/live\n');
    expect(Drafts.of(s).current!.saved?.name, 'Live feed');

    // An address of the other kind counts more.
    await tester.enterText(hinted('wss://'), 'https://a.test/');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Send'), findsOneWidget);
    expect(tip('Method'), findsOneWidget);
  });

  testWidgets('what was chosen is still known after a restart', (tester) async {
    await start(tester);
    await page(tester);
    await newRequest(tester, name: 'Mine', kind: 'WebSocket');
    await tester.pump(const Duration(seconds: 1));
    await start(tester);
    await page(tester);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);
    await tester.enterText(hinted('wss://'), 'wss://a.test/');
    await tester.pumpAndSettle();
    await save(tester);
    expect(dialog, findsNothing);
    expect(file('favorites.http').readAsStringSync(), '### Mine\nWEBSOCKET wss://a.test/\n');
  });

  testWidgets('a name is not needed', (tester) async {
    await start(tester);
    await page(tester);
    await tester.tap(tip('New request').first);
    await settle(tester);
    expect(dialog, findsNothing, reason: 'first the menu');
    expect(
      [for (final e in find.byType(MenuItemButton).evaluate()) ((e.widget as MenuItemButton).child! as Text).data],
      ['HTTP', 'GraphQL', 'WebSocket'],
    );
    await tester.tap(find.widgetWithText(MenuItemButton, 'HTTP'));
    await settle(tester);
    expect(find.descendant(of: dialog, matching: find.text('New HTTP request')), findsOneWidget);
    await newRequest(tester, method: 'PUT', asked: true);
    await tester.enterText(hinted('https://'), 'https://a.test/x');
    await tester.pumpAndSettle();
    await save(tester);
    expect(dialog, findsNothing);
    expect(file('favorites.http').readAsStringSync(), '###\nPUT https://a.test/x\n');
  });

  testWidgets('a group that cannot be written, or was closed, is asked for again', (tester) async {
    final shop = file('Shop.http')..writeAsStringSync('');
    final other = Directory('${home.path}/other')..createSync();
    final outside = File('${other.path}/mine.http')..writeAsStringSync('');
    final s = await start(tester);
    s.prefs.httpFiles = [outside.path];
    await page(tester);
    Future<void> make(String group, String name) async {
      await newRequest(tester, name: name, group: group);
      await tester.enterText(hinted('https://').last, 'https://a.test/$name');
      await tester.pumpAndSettle();
    }

    await make('mine.http', 'one');
    s.prefs.httpFiles = [];
    await tester.runAsync(libraryOf(s).load);
    await settle(tester);
    await save(tester);
    expect(dialog, findsOneWidget);
    expect(outside.readAsStringSync(), '');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);

    if (Platform.isWindows) return;
    await make('Shop', 'two');
    Process.runSync('chmod', ['444', shop.path]);
    await tester.tap(find.widgetWithText(TextButton, 'Save').last);
    await settle(tester);
    expect(dialog, findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'Save').last);
    await settle(tester);
    expect(dialog, findsOneWidget);
  });

  testWidgets('a file from elsewhere is still the group after a restart', (tester) async {
    final other = Directory('${home.path}/other')..createSync();
    final outside = File('${other.path}/mine.http')..writeAsStringSync('');
    var s = await start(tester);
    s.prefs.httpFiles = [outside.path];
    Drafts.of(s).open(
      RequestDraft(
        group: outside.path,
        placed: true,
        written: const Written(name: 'Mine', method: 'GET', url: 'https://a.test/'),
      ),
    );
    await settle(tester);
    s.prefs
      ..save()
      ..saveNow();
    await tester.pump(const Duration(seconds: 1));
    s = await start(tester);
    expect(Drafts.of(s).current!.group, outside.path);
  });
}
