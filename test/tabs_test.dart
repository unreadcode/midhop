import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/run.dart';
import 'package:midhop/engine/take.dart';
import 'package:midhop/ui/drafts.dart';
import 'package:midhop/ui/library_pane.dart';
import 'package:midhop/ui/take_value.dart';

import 'fakes.dart';

/// What open tabs do when their requests change elsewhere.
void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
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

  Future<FakeSession> restart(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    final s = FakeSession([record(1, 200)], home: home.path);
    addTearDown(s.prefs.saveNow);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    await tester.tap(tip('API requests'));
    await settle(tester);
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

  Future<void> menu(WidgetTester tester, Finder row, String item, [String? then]) async {
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tap(tester, then == null ? find.widgetWithText(MenuItemButton, item) : find.text(item).last);
    if (then != null) await tap(tester, find.widgetWithText(MenuItemButton, then));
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

    const more = '### Other\nGET https://a.test/other\n\n$twins';

    testWidgets('after one above them was deleted', (tester) async {
      await open(tester, more, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await menu(tester, row('Other'), 'Delete');
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      await rename(tester, row('Me').last, 'Second');
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me?first', 'Second https://a.test/me']);
    });

    testWidgets('after one above them was copied', (tester) async {
      final s = await open(tester, more, 'Me'), me = Drafts.of(s).current!;
      await type(tester, url(), 'https://a.test/me?first');
      await menu(tester, row('Other'), 'Duplicate');
      await menu(tester, row('Me').last, 'Delete');
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      Drafts.of(s).show(me);
      await settle(tester);
      await tap(tester, save());
      expect(all(), ['Other https://a.test/other', 'Other 2 https://a.test/other', 'Me https://a.test/me?first']);
    });

    testWidgets('after another one became equal', (tester) async {
      await open(tester, '### X\nGET https://a.test/me\n\n### Me\nGET https://a.test/me\n', 'Me');
      await type(tester, url(), 'https://a.test/me?second');
      await rename(tester, row('X'), 'Me');
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me', 'Me https://a.test/me?second']);
    });

    testWidgets('after the first of three was renamed', (tester) async {
      await open(tester, '$twins\n### Me\nGET https://a.test/me\n', 'Me');
      await tap(tester, row('Me').at(1));
      await type(tester, url(), 'https://a.test/me?second');
      await rename(tester, row('Me').first, 'First');
      await tap(tester, save());
      expect(all(), ['First https://a.test/me', 'Me https://a.test/me?second', 'Me https://a.test/me']);
    });

    testWidgets('after they changed places', (tester) async {
      final s = await open(tester, twins, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await tester.runAsync(() async {
        final run = GroupRun(s, file().path);
        followKept(s, (await run.move(0, 1))!);
        run.dispose();
      });
      await settle(tester);
      await tap(tester, save());
      expect(all(), ['Me https://a.test/me', 'Me https://a.test/me?first']);
    });

    testWidgets('after a restart', (tester) async {
      var s = await open(tester, twins, 'Me');
      await type(tester, url(), 'https://a.test/me?first');
      await tap(tester, row('Me').last);
      await type(tester, url(), 'https://a.test/me?second');
      Drafts.of(s).saveNow();
      s = await restart(tester);
      for (final d in [...Drafts.of(s).list]) {
        Drafts.of(s).show(d);
        await settle(tester);
        await tap(tester, save());
      }
      expect(all(), ['Me https://a.test/me?first', 'Me https://a.test/me?second']);
    });
  });

  group('a closed tab whose request was opened again', () {
    Future<Drafts> again(WidgetTester tester) async {
      final s = await open(tester, login, 'Login'), drafts = Drafts.of(s);
      await type(tester, url(), 'https://a.test/login?typed');
      drafts.close(drafts.current!);
      await settle(tester);
      await tap(tester, row('Login').first);
      expect(drafts.current!.changed, isFalse);
      return drafts;
    }

    testWidgets('comes back with what was typed', (tester) async {
      final drafts = await again(tester);
      drafts.reopen();
      await settle(tester);
      expect(drafts.list, hasLength(1));
      expect(url(), findsOneWidget);
      await tap(tester, save());
      expect(kept().first.url, 'https://a.test/login?typed');
    });

    testWidgets('stands for itself if both were changed', (tester) async {
      final drafts = await again(tester);
      await type(tester, url(), 'https://a.test/login?other');
      drafts.reopen();
      await settle(tester);
      expect(
        [for (final d in drafts.list) d.written!.url],
        ['https://a.test/login?other', 'https://a.test/login?typed'],
      );
      expect((drafts.current!.source, drafts.current!.group), (null, file().path));
    });
  });

  testWidgets('a closed tab does not undo what was saved after it', (tester) async {
    final s = await open(tester, login, 'Login'), drafts = Drafts.of(s);
    await type(tester, url(), 'https://a.test/login?typed');
    drafts.close(drafts.current!);
    await settle(tester);
    await tap(tester, row('Login').first);
    await type(tester, url(), 'https://a.test/v2/login');
    await tap(tester, save());
    drafts.reopen();
    await settle(tester);
    expect([for (final d in drafts.list) d.written!.url], ['https://a.test/v2/login', 'https://a.test/login?typed']);
    expect(drafts.current!.source, isNull);
    expect(kept().first.url, 'https://a.test/v2/login');
  });

  testWidgets('one that was closed without changes shows what is there now', (tester) async {
    final s = await open(tester, login, 'Login'), drafts = Drafts.of(s);
    drafts.close(drafts.current!);
    await settle(tester);
    await tester.runAsync(() async {
      final source = HttpSource.read(file().path), old = source.file.requests.first;
      followKept(s, await source.change(old: old, to: old.at('https://a.test/v2/login')));
    });
    drafts.reopen();
    await settle(tester);
    expect((drafts.current!.saved!.url, drafts.current!.changed), ('https://a.test/v2/login', false));
    expect(find.text('https://a.test/v2/login'), findsWidgets);
  });

  group('a value that is kept each time goes to the request that was sent, not to an equal one,', () {
    const twins = '### Me\nGET https://a.test/me\n\n### Me\nGET https://a.test/me\n';

    /// Sends the second one, and keeps a value of the answer after [then].
    Future<List<int>> takes(WidgetTester tester, String name, Future<void> Function(FakeSession) then) async {
      file('Shop').writeAsStringSync(twins);
      final s = await open(tester, login, 'Login');
      await tap(tester, row('Me').last);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      await then(s);
      unawaited(
        keepValue(tester.element(find.byType(LibraryPane)), s, id: s.sentFrom.keys.last, path: 'count', value: '42'),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(FilledButton, 'Save'));
      return [for (final r in kept(name)) r.takes.length];
    }

    testWidgets('after its tab was closed', (tester) async {
      expect(await takes(tester, 'Shop', (s) async => Drafts.of(s).close(Drafts.of(s).current!)), [0, 1]);
    });

    testWidgets('after its group was renamed', (tester) async {
      expect(await takes(tester, 'Store', (_) => rename(tester, row('Shop'), 'Store')), [0, 1]);
    });
  });

  testWidgets('a new request that is kept under its name is kept after a restart, too', (tester) async {
    var s = await open(tester, login, 'Login');
    Drafts.of(s).open(RequestDraft());
    await settle(tester);
    final address = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'https://').hitTestable();
    await type(tester, address, 'https://a.test/foo');
    Drafts.of(s).current!.rename('Foo');
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, save());
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(kept().last.name, 'Foo');
    await tester.pump(const Duration(seconds: 1));
    s = await restart(tester);
    expect(Drafts.of(s).current!.saved?.name, 'Foo');
  });

  testWidgets('a new request goes along when its group is renamed', (tester) async {
    file('Shop').writeAsStringSync('@host = https://shop.test\n');
    final s = await open(tester, login, 'Login');
    await menu(tester, row('Shop'), 'New request', 'HTTP');
    await newRequest(tester, asked: true);
    await type(
      tester,
      find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'https://').hitTestable(),
      '{{host}}/a',
    );
    await rename(tester, row('Shop'), 'Store');
    expect(Drafts.of(s).current!.group, file('Store').path);
    s.prefs.environment.value = 'other';
    await settle(tester);
    expect(find.text('https://shop.test/a'), findsOneWidget);
    await tap(tester, save());
    expect(kept('Store').single.url, '{{host}}/a');
  });
}
