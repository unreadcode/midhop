import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/environments.dart';
import 'package:tapira/engine/http_file.dart';
import 'package:tapira/engine/take.dart';
import 'package:tapira/ui/drafts.dart';
import 'package:tapira/ui/library_pane.dart';

import 'fakes.dart';

/// What open tabs do when their requests change elsewhere.
void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('tapira'));
  tearDown(() => home.deleteSync(recursive: true));

  File file([String name = 'favorites']) => File('${home.path}/$name.http');
  List<Saved> kept([String name = 'favorites']) => HttpFile.parse(file(name).readAsStringSync()).requests;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, Finder f, String text) async {
    await tester.enterText(f, text);
    await settle(tester);
  }

  Finder row(String name) => find.descendant(of: find.byType(LibraryPane), matching: find.text(name));
  Finder save() => find.widgetWithText(TextButton, 'Save').hitTestable();
  Finder url() => find
      .byWidgetPredicate((w) => w is TextField && (w.controller?.text.startsWith('https://a.test') ?? false))
      .hitTestable();

  Future<FakeSession> open(WidgetTester tester, String text, String name) async {
    file().writeAsStringSync(text);
    final s = FakeSession([record(1, 200)], home: home.path);
    addTearDown(s.prefs.saveNow);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    await tester.tap(tip('API requests'));
    await settle(tester);
    await tap(tester, row(name).first);
    return s;
  }

  /// Sends the request, and keeps a value of the answer each time.
  Future<void> keepAlways(WidgetTester tester, String name) async {
    await tap(tester, find.widgetWithText(FilledButton, 'Send'));
    await tester.tap(find.textContaining('42', findRichText: true).last, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save as a variable…'));
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), name);
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
  }

  Future<void> menu(WidgetTester tester, Finder row, String item) async {
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(MenuItemButton, item));
  }

  Future<void> rename(WidgetTester tester, Finder row, String name) async {
    await menu(tester, row, 'Rename');
    final dialog = find.byType(AlertDialog);
    await tester.enterText(find.descendant(of: dialog, matching: find.byType(TextField)), name);
    await tap(tester, find.descendant(of: dialog, matching: find.byType(FilledButton)));
  }

  const login = '### Login\nPOST https://a.test/login\n\n### Who\nGET https://a.test/who\n';

  testWidgets('a value that is kept each time does not come between a tab and its request', (tester) async {
    final s = await open(tester, login, 'Login'), drafts = Drafts.of(s);
    await keepAlways(tester, 'n');
    expect(kept().first.takes, const [Take('n', 'count')]);
    expect(drafts.current!.saved!.same(kept().first), isTrue);
    expect(drafts.current!.changed, isFalse);

    // The same tab is meant, not a second one.
    await tap(tester, row('Login').first);
    expect(drafts.list, hasLength(1));
    await rename(tester, row('Login').first, 'Sign in');
    expect(drafts.current!.name, 'Sign in');

    drafts.close(drafts.current!);
    await settle(tester);
    drafts.reopen();
    await settle(tester);
    await type(tester, url(), 'https://a.test/login?x');
    await tap(tester, save());
    expect(kept(), hasLength(2));
    expect((kept().first.name, kept().first.url), ('Sign in', 'https://a.test/login?x'));
    expect(kept().first.takes, const [Take('n', 'count')]);
  });

  testWidgets('what was typed stays when a value is kept each time', (tester) async {
    await open(tester, login, 'Login');
    await tap(tester, find.widgetWithText(FilledButton, 'Send'));
    await type(tester, url(), 'https://a.test/typed');
    await tester.tap(find.textContaining('42', findRichText: true).last, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save as a variable…'));
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(kept().first.url, 'https://a.test/login');
    await tap(tester, save());
    expect(kept().first.url, 'https://a.test/typed');
    expect(kept().first.takes, hasLength(1));
  });

  testWidgets('a value under a name that was taken stays', (tester) async {
    final s = await open(
      tester,
      '### Login\nPOST https://a.test/login\n\n> {% client.global.set("n", response.body.user.name); %}\n',
      'Login',
    );
    await keepAlways(tester, 'n');
    await tap(tester, find.widgetWithText(FilledButton, 'Send'));
    expect(Environments.near(file().path).values(Environments.shared)['n'], '42');
    expect(Drafts.of(s).current!.changed, isFalse);
    expect(kept().single.takes, const [Take('n', 'count')]);
  });

  testWidgets('an older tab does not undo what a later one saved', (tester) async {
    final s = await open(tester, login, 'Login'), drafts = Drafts.of(s);
    await keepAlways(tester, 'n');
    await tap(tester, row('Login').first);
    await type(tester, url(), 'https://a.test/v2/login');
    await tap(tester, save());
    drafts.show(drafts.list.first);
    await settle(tester);
    await tap(tester, find.text('Checks').hitTestable());
    await tap(tester, find.text('Add a check').hitTestable());
    await tap(tester, save());
    expect(kept().first.url, 'https://a.test/v2/login');
  });

  testWidgets('a tab does not undo what was changed elsewhere', (tester) async {
    await open(tester, login, 'Login');
    await tap(tester, find.widgetWithText(FilledButton, 'Send'));
    file().writeAsStringSync(login.replaceFirst('/login', '/v2/login'));
    await type(tester, url(), 'https://a.test/mine');
    await tap(tester, save());
    expect(kept().first.url, 'https://a.test/v2/login');
    expect(url(), findsOneWidget);
    expect(find.textContaining('changed meanwhile'), findsWidgets);
  });

  group('of equal requests, only the one that is meant goes on:', () {
    const twins = '### Me\nGET https://a.test/me\n\n### Me\nGET https://a.test/me\n';
    List<String> all([String name = 'favorites']) => [for (final r in kept(name)) '${r.name} ${r.url}'];

    testWidgets('renamed', (tester) async {
      await open(tester, twins, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await rename(tester, row('Me').last, 'Second');
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me?first', 'Second https://a.test/me']);
    });

    testWidgets('with a value that is kept each time', (tester) async {
      final s = await open(tester, twins, 'Me');
      await tap(tester, row('Me').last);
      await keepAlways(tester, 'n');
      expect([for (final r in kept()) r.takes.length], [0, 1]);
      expect(Drafts.of(s).current!.changed, isFalse);
      expect([for (final d in Drafts.of(s).list) d.saved!.takes.length], [0, 1]);
    });

    testWidgets('moved', (tester) async {
      file('Shop').writeAsStringSync('');
      await open(tester, twins, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await tester.tap(row('Me').last, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to'));
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(MenuItemButton, 'Shop'));
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me?first']);
      expect(all('Shop'), ['Me https://a.test/me']);
    });

    testWidgets('deleted', (tester) async {
      await open(tester, twins, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await menu(tester, row('Me').last, 'Delete');
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me?first']);
    });

    testWidgets('opened', (tester) async {
      final s = await open(tester, twins, 'Me');
      await tap(tester, row('Me').last);
      expect(Drafts.of(s).list, hasLength(2));
    });
  });
}
