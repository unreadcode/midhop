import 'dart:convert';
import 'dart:io' hide Cookie;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/cookies.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/run.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/cookies.dart';
import 'package:midhop/ui/drafts.dart';
import 'package:midhop/ui/environments.dart';
import 'package:midhop/ui/kept_menu.dart';

import 'fakes.dart';

/// Has no answer until it is told to.
class _Late extends FakeClient {
  bool answered = false;

  @override
  Future<Detail> record(int id) async => answered
      ? super.record(id)
      : Detail.fromJson({
          'id': id,
          'kind': 'http',
          'url': 'https://a.test/',
          'done': false,
          'duration_us': 0,
          'req': {'size': 0, 'stored': 0},
          'resp': {'size': 0, 'stored': 0},
        });
}

class _LateSession extends FakeSession {
  _LateSession({super.home}) : super([]);
  EngineClient? late = _Late();

  @override
  EngineClient? get client => late;
}

void main() {
  final now = DateTime.utc(2026, 12, 23, 12);

  CookieJar jarOf(List<(String, String)> answers) {
    final jar = CookieJar();
    for (final (url, set) in answers) {
      jar.take('HTTP/1.1 200 OK\r\nSet-Cookie: $set\r\n', url, now);
    }
    return jar;
  }

  test('a path can be written in several ways', () {
    for (final path in ['/%7Eme', '/a%2fb', '/é', '/a%20b', '/a%']) {
      final jar = jarOf([('https://a.test/x', 'a=1; Path=$path')]);
      expect(jar.header('https://a.test$path/y', now), 'a=1', reason: path);
      expect(jar.header('https://a.test/y', now), '', reason: path);
    }
  });

  test('a path with dots covers nothing', () {
    for (final path in ['/app/..', '/app/%2e%2E', '/app/../admin', '/./']) {
      final jar = jarOf([('https://a.test/x', 'a=1; Path=$path')]);
      for (final at in ['', '/other', '/app', '/admin/x']) {
        expect(jar.header('https://a.test$at', now), '', reason: '$path $at');
      }
    }
  });

  test('a host may have a name in another script', () {
    for (final host in ['münchen.de', '例子.测试', 'xn--mnchen-3ya.de']) {
      final jar = jarOf([('https://$host/x', 'a=1; Path=/')]);
      expect(jar.header('https://$host/y', now), 'a=1', reason: host);
      expect(jar.header('https://other.de/y', now), '', reason: host);
    }
  });

  test('a cookie goes to the addresses it is for', () {
    const login = 'https://www.a.test/v1/login';
    for (final (set, url, goes) in [
      ('a=1', 'https://www.a.test/v1', true),
      ('a=1', 'https://www.a.test/v1/x?y=1', true),
      ('a=1', 'https://WWW.A.test/v1/x', true),
      ('a=1', 'https://www.a.test/v10', false),
      ('a=1', 'https://www.a.test/', false),
      ('a=1; Path=/', 'https://www.a.test', true),
      ('a=1; Path=/', 'http://www.a.test:8080/', true),
      ('a=1; Path=/', 'https://a.test/', false),
      ('a=1; Path=/', 'https://x.www.a.test/', false),
      ('a=1; Path=/; Domain=.A.test', 'https://a.test/', true),
      ('a=1; Path=/; Domain=a.test', 'https://x.y.a.test/', true),
      ('a=1; Path=/; Domain=a.test', 'https://nota.test/', false),
      ('a=1; Path=/; Secure', 'http://www.a.test/', false),
      ('a=1; Path=/; Secure', 'wss://www.a.test/', true),
      ('a=1; Path=/', 'ws://www.a.test/', true),
      ('a=1; Path=/', '{{host}}/x', false),
    ]) {
      expect(jarOf([(login, set)]).header(url, now), goes ? 'a=1' : '', reason: '$set to $url');
    }
  });

  test('what browsers refuse is not taken', () {
    for (final (url, set, taken) in [
      ('https://a.test/', 'a=1; Domain=test', false),
      ('https://a.test/', 'a=1; Domain=b.test', false),
      ('https://a.test/', 'a=1; Domain=www.a.test', false),
      ('http://localhost:3000/', 'a=1; Domain=localhost; Secure', true),
      ('http://127.0.0.1/', 'a=1; Domain=127.0.0.1', true),
      ('http://127.0.0.1/', 'a=1; Domain=0.0.1', false),
      ('http://a.test/', 'a=1; Secure', false),
      ('https://a.test/x/y', '__Host-a=1; Secure', false),
      ('https://a.test/x/y', '__Host-a=1; Secure; Path=/', true),
      ('https://a.test/', '__Secure-a=1', false),
      ('https://a.test/', '=__Host-a=1', false),
      ('https://a.test/', 'a=${'x' * 4096}', false),
      ('https://a.test/', 'a=1; SameSite=None', true),
      ('https://a.test/', 'a=1\u0001', false),
      ('https://a.test/', '=', false),
      ('not an address', 'a=1', false),
    ]) {
      expect(jarOf([(url, set)]).at(now), hasLength(taken ? 1 : 0), reason: '$set from $url');
    }
  });

  test('a cookie ends, and is replaced or deleted by one like it', () {
    const url = 'https://a.test/';
    var jar = jarOf([(url, 'a=1; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT'), (url, 'b=1; Max-Age=+5')]);
    expect(jar.header(url, now), 'a=1; b=1');
    expect(jar.header(url, now.add(const Duration(seconds: 60))), 'b=1');
    jar = jarOf([(url, 'a=1'), (url, 'b=1'), (url, 'a=2'), (url, 'a=3; Path=/x')]);
    expect(jar.header('https://a.test/x/y', now), 'a=3; a=2; b=1', reason: 'the longer path first, then by age');
    expect(jar.take('Set-Cookie: a=; Max-Age=0\r\n', url, now), isTrue);
    expect(jar.header('https://a.test/x/y', now), 'a=3; b=1');
    expect(jar.take('Set-Cookie: b=1\r\n', url, now), isFalse, reason: 'nothing new');
    jar = jarOf([(url, 'a=1; Secure'), ('http://a.test/', 'a=2')]);
    expect(jar.header(url, now), 'a=1', reason: 'one that came by HTTPS is safe from the others');
    expect(jarOf([(url, 'plain')]).header(url, now), 'plain');
  });

  test('dates as servers write them', () {
    for (final (text, year) in [
      ('Wed, 21 Oct 2037 07:28:00 GMT', 2037),
      ('Wednesday, 21-Oct-37 07:28:00 GMT', 2037),
      ('Wed Oct 21 07:28:00 2037', 2037),
      ('21 october 2037 7:28:0', 2037),
      ('Wed, 21-Oct-95 07:28:00 GMT', 1995),
      ('Wed, 30 Feb 2037 07:28:00 GMT', null),
      ('Wed, 21 Oct 2037 24:28:00 GMT', null),
      ('soon', null),
    ]) {
      final all = jarOf([('https://a.test/', 'a=1; Expires=$text')]).at(now);
      expect(all.length, year == 1995 ? 0 : 1, reason: text);
      if (year != 1995) expect(all.single.until, year == null ? null : DateTime.utc(year, 10, 21, 7, 28), reason: text);
    }
  });

  test('there is an end to how many are kept', () {
    final jar = jarOf([for (var i = 0; i < 200; i++) ('https://a.test/', 'c$i=1'), ('https://b.test/', 'x=1')]);
    expect(jar.at(now), hasLength(181));
    expect(jar.at(now).first.name, 'c20');
  });

  group('kept', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
    tearDown(() => home.deleteSync(recursive: true));
    File file([String more = '']) => File('${home.path}/cookies.json$more');

    Future<Detail> answer(String set) => (FakeClient()..moreAnswered = 'set-cookie: $set\r\n').record(1);

    test('between runs, for each environment', () async {
      const url = 'https://a.test/';
      file('.new').writeAsStringSync('left over'); // readable by others
      final c = Cookies(file().path);
      expect(c.take(await answer('sid=dev; HttpOnly'), url, 'dev'), isTrue);
      c
        ..take(await answer('sid=none; Max-Age=600'), url, '')
        ..saveNow();
      if (!Platform.isWindows) expect(file().statSync().mode & 0x1ff, 0x180);
      expect(file('.new').existsSync(), isFalse);
      final again = Cookies(file().path);
      expect(
        [
          for (final e in ['dev', '', 'live']) again.header(url, e),
        ],
        ['sid=dev', 'sid=none', ''],
      );
      expect(again.add('Accept: */*', url, 'dev'), 'Accept: */*\nCookie: sid=dev');
      expect(again.add('', url, 'dev'), 'Cookie: sid=dev');
      expect(again.add('cookie: own=1', url, 'dev'), 'cookie: own=1');
      again.renamed({'dev': 'test', 'other': null});
      expect((again.header(url, 'dev'), again.header(url, 'test')), ('', 'sid=dev'));
      again
        ..renamed({'test': null})
        ..clear('')
        ..saveNow();
      expect(file().existsSync(), isFalse);
    });

    test('a file that cannot be read does no harm', () {
      for (final text in [
        '{',
        '[]',
        '{"environments":{"":[{"name":1}]}}',
        '{"environments":{"":[{"name":"a","value":"1\\nX: 2","host":"a.test","path":"/","subdomains":false,"secure":false}]}}',
      ]) {
        file().writeAsStringSync(text);
        expect(Cookies(file().path).header('https://a.test/', ''), '');
        expect(file('.bad').readAsStringSync(), text);
      }
    });

    testWidgets('they go along with a renamed environment', (tester) async {
      File('${home.path}/http-client.env.json').writeAsStringSync('{"dev": {"a": "1"}, "live": {"a": "2"}}');
      final s = FakeSession([], home: home.path), cookies = Cookies.of(s);
      s.prefs.environment.value = 'dev';
      final set = await (FakeClient()..moreAnswered = 'set-cookie: sid=1\r\n').record(1);
      cookies.take(set, 'https://a.test/', 'dev');
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tester.tap(tip('API requests'));
      await tester.pumpAndSettle();
      await tester.tap(tip('Edit environments'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'dev').last, 'test');
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Save')));
      await tester.pumpAndSettle();
      expect(s.prefs.environment.value, 'test');
      expect((cookies.list('dev').length, cookies.list('test').length), (0, 1));
      cookies.saveNow();
      s.prefs.saveNow();
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.pumpAndSettle();
    }

    for (final gone in [false, true]) {
      final what = gone ? 'removed' : 'renamed';
      testWidgets('an environment $what in the file of a project leaves the cookies of others', (tester) async {
        final project = Directory('${home.path}/project')..createSync();
        File('${home.path}/http-client.env.json').writeAsStringSync('{"dev": {"a": "1"}, "live": {"a": "2"}}');
        File('${home.path}/favorites.http').writeAsStringSync('### x\nGET https://a.test/\n');
        final api = File('${project.path}/api.http')..writeAsStringSync('### y\nGET https://b.test/\n');
        File('${project.path}/http-client.env.json').writeAsStringSync('{"dev": {"b": "1"}, "own": {"b": "2"}}');
        final s = FakeSession([], home: home.path), cookies = Cookies.of(s);
        s.prefs.httpFiles = [api.path];
        const url = 'https://a.test/';
        for (final e in ['dev', 'live', 'own']) {
          cookies.take(await answer('sid=$e'), url, e);
        }
        await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
        await tester.tap(tip('API requests'));
        await settle(tester);
        showEnvironments(tester.element(find.byType(Scaffold).first), s, api.path).ignore();
        await settle(tester);
        final box = find.byType(Dialog);
        for (final (name, next) in [('dev', 'live'), ('own', 'mine')]) {
          final row = find.descendant(of: box, matching: find.text(name));
          if (row.evaluate().isNotEmpty) await tester.tap(row.first);
          await tester.pumpAndSettle();
          if (gone) {
            await tester.tap(find.descendant(of: box, matching: find.byTooltip('Remove this environment')));
          } else {
            final field = find.byWidgetPredicate((w) => w is TextField && w.controller?.text == name);
            await tester.enterText(field.last, next);
          }
          await tester.pumpAndSettle();
        }
        await tester.tap(find.descendant(of: box, matching: find.text('Save')));
        await settle(tester);
        expect((cookies.header(url, 'dev'), cookies.header(url, 'live')), ('sid=dev', 'sid=live'));
        expect((cookies.header(url, 'own'), cookies.header(url, 'mine')), ('', gone ? '' : 'sid=own'));
        cookies.saveNow();
        s.prefs.saveNow();
      });
    }

    File write(String path, String text) => File('${home.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    /// Gives the environment [name] another one, or removes it.
    Future<void> edit(WidgetTester tester, FakeSession s, String path, String name, String? next) async {
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tester.tap(tip('API requests'));
      await settle(tester);
      showEnvironments(tester.element(find.byType(Scaffold).first), s, path).ignore();
      await settle(tester);
      final box = find.byType(Dialog);
      await tester.tap(find.descendant(of: box, matching: find.text(name)).first);
      await tester.pumpAndSettle();
      if (next == null) {
        await tester.tap(find.descendant(of: box, matching: find.byTooltip('Remove this environment')));
      } else {
        final field = find.byWidgetPredicate((w) => w is TextField && w.controller?.text == name);
        await tester.enterText(field.last, next);
      }
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: box, matching: find.text('Save')));
      await settle(tester);
      Cookies.of(s).saveNow();
      s.prefs.saveNow();
    }

    testWidgets('they join those of an environment that has the new name', (tester) async {
      write('http-client.env.json', '{"live": {"a": "1"}}');
      write('favorites.http', '### x\nGET https://a.test/\n');
      final api = write('project/api.http', '### y\nGET https://b.test/\n');
      write('project/http-client.env.json', '{"own": {"b": "1"}}');
      final s = FakeSession([], home: home.path), cookies = Cookies.of(s);
      s.prefs.httpFiles = [api.path];
      cookies.take(await answer('sid=live'), 'https://a.test/', 'live');
      for (final set in ['sid=own', 'more=1']) {
        cookies.take(await answer(set), 'https://a.test/', 'own');
      }
      cookies.take(await answer('sid=b'), 'https://b.test/', 'own');
      await edit(tester, s, api.path, 'own', 'live');
      // One that is there already stays as it is.
      expect(cookies.header('https://a.test/', 'live'), 'sid=live; more=1');
      expect(cookies.header('https://b.test/', 'live'), 'sid=b');
      expect(cookies.list('own'), isEmpty);
    });

    for (final (what, next) in [('renamed', 'test'), ('removed', null)]) {
      testWidgets('an environment $what in the private file of two folders', (tester) async {
        const url = 'https://a.test/';
        Directory('${home.path}/repo/.git').createSync(recursive: true);
        final a = write('repo/a/a.http', '### y\nGET https://b.test/\n');
        final b = write('repo/b/b.http', '### y\nGET https://b.test/\n');
        write('repo/a/http-client.env.json', '{"owna": {"b": "1"}}');
        write('repo/b/http-client.env.json', '{"ownb": {"b": "1"}}');
        write('repo/http-client.private.env.json', '{"dev": {"t": "1"}}');
        final s = FakeSession([], home: home.path), cookies = Cookies.of(s);
        s.prefs.httpFiles = [a.path, b.path];
        cookies.take(await answer('sid=dev'), url, 'dev');
        await edit(tester, s, a.path, 'dev', next);
        expect((cookies.header(url, 'dev'), cookies.header(url, 'test')), ('', next == null ? '' : 'sid=dev'));
      });
    }

    testWidgets('an environment removed from one private file, and still in another', (tester) async {
      const url = 'https://a.test/';
      Directory('${home.path}/repo/.git').createSync(recursive: true);
      final a = write('repo/a.http', '### y\nGET https://b.test/\n');
      final b = write('repo/deep/b.http', '### y\nGET https://b.test/\n');
      write('repo/http-client.env.json', '{"dev": {"b": "1"}}');
      write('repo/http-client.private.env.json', '{"mine": {"b": "1"}}');
      write('repo/deep/http-client.private.env.json', '{"mine": {"b": "1"}}');
      final s = FakeSession([], home: home.path), cookies = Cookies.of(s);
      s.prefs.httpFiles = [a.path, b.path];
      cookies.take(await answer('sid=mine'), url, 'mine');
      await edit(tester, s, b.path, 'mine', null);
      expect(cookies.header(url, 'mine'), 'sid=mine');
    });

    testWidgets('a copy tells of values and cookies', (tester) async {
      write('http-client.env.json', '{"dev": {"token": "s3cret"}}');
      final file = write('Shop.http', '### Mine\nGET https://a.test/x\nAuthorization: Bearer {{token}}\n');
      final s = FakeSession([], home: home.path);
      s.prefs.environment.value = 'dev';
      Cookies.of(s).take(await answer('sid=1; Path=/'), 'https://a.test/', 'dev');
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final source = HttpSource.read(file.path);
      final items = keptCopies(
        tester.element(find.byType(Scaffold).first),
        s,
        source,
        source.file.requests.single,
        (run) => run(),
      );
      final curl = (items.whereType<SubmenuButton>().single.menuChildren.first as MenuItemButton).onPressed!;
      await tester.runAsync(() async => curl());
      await settle(tester);
      expect(find.textContaining(RegExp('cookies.*values of the variables')), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      Cookies.of(s).saveNow();
      s.prefs.saveNow();
    });

    testWidgets('the window offers the environments there are now', (tester) async {
      File('${home.path}/http-client.env.json').writeAsStringSync('{"dev": {"a": "1"}}');
      File('${home.path}/favorites.http').writeAsStringSync('### x\nGET https://a.test/\n');
      final s = FakeSession([], home: home.path);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tester.tap(tip('API requests'));
      await settle(tester);
      await tester.tap(tip('Cookies'));
      await settle(tester);
      Environments.near('${home.path}/favorites.http').save([
        Environment(Environments.shared, [], was: Environments.shared),
        Environment('test', [EnvironmentValue('a', '1')], was: 'dev'),
        Environment('live', [EnvironmentValue('a', '2')]),
      ]);
      await settle(tester);
      final choice = find.descendant(of: find.byType(CookieSheet), matching: find.byType(EnvironmentChoice));
      expect(tester.widget<EnvironmentChoice>(choice).names.toList(), ['test', 'live']);
      s.prefs.saveNow();
    });

    for (final restart in [false, true]) {
      testWidgets('a captured request carries them once it is kept${restart ? ', also later' : ''}', (tester) async {
        Future<FakeSession> open() async {
          final s = FakeSession([record(1, 200)], home: home.path);
          await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
          await settle(tester);
          return s;
        }

        Future<void> tap(Finder f) async {
          await tester.tap(f);
          await settle(tester);
        }

        var s = await open();
        compose(s, from: await s.fake.record(1));
        await settle(tester);
        await tap(find.widgetWithText(TextButton, 'Save'));
        await tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Save')));
        expect(Drafts.of(s).current!.source, isNotNull);
        if (restart) {
          Drafts.of(s).saveNow();
          await tester.pumpWidget(const SizedBox());
          s = await open();
          Drafts.of(s).showPage();
          await settle(tester);
        }
        s.fake.moreAnswered = 'set-cookie: sid=1; Path=/\r\n';
        final send = find.widgetWithText(FilledButton, 'Send');
        await tap(send);
        await tap(send);
        expect(s.fake.sent.last['headers'], contains('Cookie: sid=1'));
        Cookies.of(s).saveNow();
        s.prefs.saveNow();
      });
    }

    testWidgets('a copy has those that go along', (tester) async {
      final file = File('${home.path}/Shop.http')..writeAsStringSync('### Mine\nGET https://a.test/x\n');
      final s = FakeSession([], home: home.path);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      final copied = <String>[], messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      Future<void> copy() async {
        final source = HttpSource.read(file.path);
        final items = keptCopies(
          tester.element(find.byType(Scaffold).first),
          s,
          source,
          source.file.requests.single,
          (run) => run(),
        );
        final curl = (items.whereType<SubmenuButton>().single.menuChildren.first as MenuItemButton).onPressed!;
        await tester.runAsync(() async => curl());
        await settle(tester);
      }

      await copy();
      expect(copied.last, isNot(contains('ookie')));
      expect(find.text('Copied'), findsOneWidget);
      Cookies.of(s).take(await answer('sid=1; Path=/'), 'https://a.test/', '');
      await copy();
      expect(copied.last, contains('Cookie: sid=1'));
      expect(find.text('Copied with cookies'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      Cookies.of(s).saveNow();
      s.prefs.saveNow();
    });

    testWidgets('a run logs in first', (tester) async {
      final path = '${home.path}/a.http';
      File(path).writeAsStringSync(
        '### in\nGET https://a.test/login\n\n### list\nGET https://a.test/list\n\n'
        '### own\nGET https://a.test/own\nCookie: mine=1\n\n### other\nGET https://b.test/\n',
      );
      final s = FakeSession([], home: home.path)..fake.moreAnswered = 'set-cookie: sid=1\r\n';
      await tester.runAsync(() async {
        final run = GroupRun(s, path);
        await run.start();
        run.dispose();
      });
      expect([for (final r in s.fake.sent) r['headers']], ['', 'Cookie: sid=1', 'Cookie: mine=1', '']);
      Cookies.of(s).saveNow();
    });

    testWidgets('an answer that is late goes to the environment it was asked in', (tester) async {
      final s = _LateSession(home: home.path), late = s.late! as _Late;
      late.moreAnswered = 'set-cookie: sid=1\r\n';
      final cookies = Cookies.of(s);
      await tester.runAsync(() async {
        final path = '${home.path}/a.http';
        File(path).writeAsStringSync('### in\nGET https://a.test/\n');
        s.prefs.environment.value = 'dev';
        final run = GroupRun(s, path, patience: const Duration(milliseconds: 30));
        await run.start();
        expect(run.items.single.problem, isA<TookTooLong>());
        s.prefs.environment.value = 'live';
        late.answered = true;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect((cookies.header('https://a.test/', 'dev'), cookies.header('https://a.test/', 'live')), ('sid=1', ''));

        // The IDs of another engine mean other requests.
        late.answered = false;
        final end = cookies.follow(s, late, 1, 'https://b.test/', 'dev');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        s.late = _Late();
        late.answered = true;
        await end;
        expect(cookies.header('https://b.test/', 'dev'), '');
        run.dispose();
      });
      cookies.saveNow();
    });

    testWidgets('requests from the page carry them, captured ones do not', (tester) async {
      final s = FakeSession([record(1, 200)], home: home.path);
      s.fake.moreAnswered = 'set-cookie: sid=1; Path=/\r\n';
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pumpAndSettle();
        }
      }

      Future<Object?> send(String button) async {
        await tester.tap(find.widgetWithText(FilledButton, button));
        await settle();
        return s.fake.sent.last['headers'];
      }

      final address = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'https://');
      await tester.tap(tip('API requests'));
      await settle();
      await newRequest(tester);
      await tester.enterText(address, 'https://a.test/login');
      await tester.pumpAndSettle();
      expect(await send('Send'), '');
      await tester.tap(find.text('Headers').first);
      await tester.pumpAndSettle();
      expect(find.text('Cookie: sid=1'), findsOneWidget);
      expect(await send('Send'), 'Cookie: sid=1');
      final box = find.descendant(
        of: find.ancestor(of: find.text('Cookie: sid=1'), matching: find.byType(Row)).first,
        matching: find.byType(Checkbox),
      );
      await tester.tap(box);
      await tester.pumpAndSettle();
      expect(await send('Send'), '');
      await tester.tap(box);
      await tester.pumpAndSettle();

      s.prefs.environment.value = 'live';
      await tester.pumpAndSettle();
      expect(find.text('Cookie: sid=1'), findsNothing);
      s.prefs.environment.value = '';
      await tester.enterText(address, 'wss://a.test/live');
      await tester.pumpAndSettle();
      expect(await send('Connect'), 'Cookie: sid=1');

      await tester.tap(tip('Cookies'));
      await settle();
      final sheet = find.byType(CookieSheet);
      Finder within(Finder f) => find.descendant(of: sheet, matching: f);
      expect(within(find.text('a.test')), findsOneWidget);
      expect(within(find.text('sid')), findsOneWidget);
      await tester.tap(within(tip('Remove')));
      await tester.pumpAndSettle();
      expect(within(find.text('a.test')), findsNothing);
      expect(Cookies.of(s).list(''), isEmpty);
      await tester.tap(within(tip('Close')));
      await settle();

      // A captured one is sent as it was, and its answer belongs to its program.
      const captured = 'https://api.example.com/v1/items/1';
      Cookies.of(s).take(await s.fake.record(1), captured, '');
      s.fake.moreAnswered = 'set-cookie: theirs=1; Path=/\r\n';
      compose(s, from: await s.fake.record(1));
      await settle();
      await tester.tap(find.text('Headers 2').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Cookie: '), findsNothing);
      final count = s.fake.sent.length;
      expect(await send('Send'), isNot(contains('Cookie')));
      expect(s.fake.sent, hasLength(count + 1));
      expect(Cookies.of(s).header(captured, ''), 'sid=1');
      Cookies.of(s).clear('');
      await tester.pump(const Duration(seconds: 1));
      expect(jsonEncode([for (final f in home.listSync()) f.path]), isNot(contains('cookies.json')));
      expect(tester.takeException(), isNull);
    });
  });
}
