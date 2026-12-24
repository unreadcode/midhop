import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/check.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/environments.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/keep_many.dart';
import 'package:midhop/engine/library.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/ui/compose.dart' show savedOf;
import 'package:midhop/ui/keep_many.dart';

import 'fakes.dart';

/// An engine whose requests can be anything.
class _Client extends FakeClient {
  final details = <int, Map<String, dynamic>>{};
  final bodies = <int, List<int>>{};
  final asked = <int>[];

  /// Holds bodies back until it ends.
  Completer<void>? wait;
  int running = 0, mostRunning = 0;
  int? goneAt;

  void put(
    int id, {
    String kind = 'http',
    String method = 'GET',
    String url = 'https://a.test/x',
    String header = '',
    List<int> body = const [],
    String truncated = '',
    int second = 0,
  }) {
    details[id] = {
      'id': id,
      'kind': kind,
      'method': method,
      'url': url,
      'proto': 'HTTP/2.0',
      'done': true,
      'duration_us': 1,
      'start': DateTime.utc(2026, 1, 1, 0, 0, second == 0 ? id : second).toIso8601String(),
      'req_header': header,
      'req': {'size': body.length, 'stored': body.length, 'truncated': truncated},
      'resp': {'size': 0, 'stored': 0},
    };
    bodies[id] = body;
  }

  @override
  Future<Detail> record(int id) async {
    if (id == goneAt) throw const SocketException('gone');
    return Detail.fromJson(details[id] ?? (throw EngineError(404, 'no such record')));
  }

  @override
  Future<BodyData> body(int id, {required bool response, required int limit}) async {
    asked.add(id);
    running++;
    if (running > mostRunning) mostRunning = running;
    await wait?.future;
    running--;
    return BodyData(Uint8List.fromList(bodies[id]!), '');
  }
}

class _Session extends FakeSession {
  _Session({super.home}) : super([]);
  final many = _Client();

  @override
  EngineClient? get client => many;
}

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));
  File at(String name) => File('${home.path}/$name');

  group('what is kept', () {
    late _Session s;
    late Library library;
    setUp(() {
      s = _Session(home: home.path);
      library = Library(s.favorites, () => []);
    });

    Future<KeepMany> load(Iterable<int> ids) async {
      final all = KeepMany(s, ids, library, (d, b) {
        final r = savedOf(d, b);
        return r?.named('${r.method} ${Uri.parse(r.url).path}');
      });
      addTearDown(all.dispose);
      for (var i = 0; i < 500 && all.loading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(all.loading, isFalse);
      return all;
    }

    test('the oldest is first, whatever the order and the numbers', () async {
      s.many
        ..put(1, url: 'https://a.test/1', second: 30)
        ..put(2, url: 'https://a.test/2', second: 10)
        ..put(3, url: 'https://a.test/3', second: 20);
      final all = await load([3, 1, 2]);
      expect([for (final i in all.items) i.id], [2, 3, 1]);
      await all.save(path: s.favorites);
      expect(
        at('favorites.http').readAsStringSync(),
        '### GET /2\nGET https://a.test/2\n\n### GET /3\nGET https://a.test/3\n\n### GET /1\nGET https://a.test/1\n',
      );
    });

    test('repeats are there, but not chosen', () async {
      s.many
        ..put(1, header: 'accept: */*\r\nx-request-id: 1\r\n', second: 9)
        ..put(2, header: 'X-Request-Id: 2\r\nAccept: */*\r\n')
        ..put(3, header: 'accept: text/html\r\n')
        ..put(4, method: 'POST', header: 'accept: */*\r\n')
        ..put(5, method: 'POST', header: 'accept: */*\r\n', body: utf8.encode('a'))
        ..put(6, header: 'accept: */*\r\nauthorization: Bearer b\r\n')
        ..put(7, url: 'https://a.test/x?b', header: 'accept: */*\r\n');
      final all = await load([1, 2, 3, 4, 5, 6, 7]);
      expect(
        [for (final i in all.items) (i.id, i.on)],
        [(2, true), (3, true), (4, true), (5, true), (6, true), (7, true), (1, false)],
      );
      all.choose(all.items.last, on: true);
      expect(all.chosen, hasLength(7));
    });

    test('what cannot be kept says why', () async {
      s.many
        ..put(1, kind: 'event', method: 'TLS')
        ..put(2, body: [0, 1, 2, 255])
        ..put(3, body: utf8.encode('cut'), truncated: 'limit')
        ..put(4, body: List.filled(1000000, 65))
        ..put(5, body: utf8.encode('a\n### b'))
        ..put(6, body: utf8.encode('< ./secret.txt'))
        ..put(8, kind: 'websocket', url: 'https://a.test/ws');
      final all = await load([1, 2, 3, 4, 5, 6, 7, 8]);
      final why = {for (final i in all.items) i.id: i.unfit};
      expect(why, {
        7: Unfit.gone,
        1: Unfit.noRequest,
        2: Unfit.notText,
        3: Unfit.notAll,
        4: Unfit.notAll,
        5: Unfit.format,
        6: Unfit.format,
        8: null,
      });
      expect(s.many.asked, isNot(contains(3)), reason: 'there is no use in fetching it');
      expect(all.chosen.single.request!.url, 'wss://a.test/ws');
      expect(all.items.first.problem, 'no such record');
      all.choose(all.items.first, on: true);
      expect(all.items.first.on, isFalse);
    });

    test('a few at a time, up to a limit, and none after closing', () async {
      final wait = s.many.wait = Completer<void>();
      for (var i = 1; i <= 250; i++) {
        s.many.put(i, body: utf8.encode('$i'));
      }
      final all = KeepMany(s, [for (var i = 250; i > 0; i--) i], library, savedOf);
      expect((all.count, all.total), (250, KeepMany.most));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((s.many.mostRunning, all.loading), (4, true));
      all.dispose();
      wait.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(s.many.asked, hasLength(4));
    });

    test('a lost engine is told', () async {
      s.many
        ..put(1)
        ..goneAt = 2;
      final all = await load([1, 2]);
      expect(all.lost, isTrue);
    });

    test('a server becomes a variable, unless it means another one', () async {
      s.many
        ..put(1, url: 'https://a.test:8443/1')
        ..put(2, url: 'https://a.test:8443?q=1')
        ..put(3, url: 'http://a.test:8443/3');
      final all = await load([1, 2, 3]);
      const server = 'https://a.test:8443';
      expect(all.serverFor(null), isNull, reason: 'another scheme');
      all.choose(all.items.last, on: false);
      expect(all.serverFor(null), server);

      String shared() => Environments.near(s.favorites).values(Environments.shared)['baseUrl'] ?? '';
      await all.save(name: 'One', useServer: true);
      expect(at('One.http').readAsStringSync(), contains('GET {{baseUrl}}/1\n'));
      expect(at('One.http').readAsStringSync(), contains('GET {{baseUrl}}?q=1\n'));
      expect(shared(), server);
      final source = HttpSource.read(at('One.http').path);
      expect((await source.ready(source.file.requests.first)).url, '$server/1');

      Environments.near(s.favorites).put('', {'baseUrl': 'https://other.test'});
      final later = await load([1, 2]);
      expect(later.serverFor(at('One.http').path), isNull, reason: 'it is another one there');
      expect(later.serverFor(null), server);
      await later.save(name: 'Two', useServer: true);
      expect(at('Two.http').readAsStringSync(), startsWith('@baseUrl = $server\n\n### GET /1\nGET {{baseUrl}}/1\n'));
      expect(shared(), 'https://other.test');
      expect(later.serverFor(at('Two.http').path), server);

      final theirs = File('${home.path}/shop/shop.http')..createSync(recursive: true);
      expect(later.serverFor(theirs.path), isNull);
    });

    test('a variable that environments have is not taken for another server', () async {
      Environments.near(s.favorites).put('dev', {'baseUrl': 'https://api.dev.test'});
      s.many.put(1, url: 'https://payments.test/1', header: 'authorization: Bearer secret\r\n');
      final all = await load([1]);
      expect((all.serverFor(null), all.serverFor(s.favorites)), (null, null));
      Environments.near(s.favorites).put('live', {'baseUrl': 'https://payments.test'});
      expect((await load([1])).serverFor(null), 'https://payments.test');
    });

    test('a WebSocket gives no variable that requests could not use', () async {
      s.many
        ..put(1, kind: 'websocket', url: 'wss://a.test/live')
        ..put(2, kind: 'websocket', url: 'wss://a.test/chat');
      expect((await load([1, 2])).serverFor(null), isNull);
    });

    test('a body that was compressed is kept as text', () async {
      s.many.put(
        1,
        method: 'POST',
        header: 'content-type: application/json\r\ncontent-encoding: gzip\r\n',
        body: utf8.encode('{"plain":true}'),
      );
      expect((await load([1])).items.single.request!.headers, 'content-type: application/json');
    });

    test('a change goes to the request that was read, not to one of the same name', () async {
      s.many
        ..put(1, header: 'authorization: Bearer ada\r\n')
        ..put(2, header: 'authorization: Bearer bob\r\n');
      await (await load([1, 2])).save(path: s.favorites);
      final source = HttpSource.read(s.favorites), all = source.file.requests;
      expect({for (final r in all) r.name}, hasLength(1));
      for (final i in [0, 1]) {
        final Change(:after, :at) = await source.change(
          old: all[i],
          to: all[i].checking(const [Check.status(CheckHow.equal, '200')]),
        );
        expect((at, after.file.requests[at].headers), (i, all[i].headers));
      }
      final Change(:after, :at) = await source.change(to: all[0]);
      expect((at, after.file.requests.length), (2, 3));
    });

    test('a value that comes meanwhile is not used for another server', () async {
      s.many.put(1);
      final all = await load([1]);
      expect(all.serverFor(s.favorites), 'https://a.test');
      Environments.near(s.favorites).put('', {'baseUrl': 'https://other.test'});
      await expectLater(all.save(path: s.favorites, useServer: true), throwsA(isA<ChangedMeanwhile>()));
      expect(at('favorites.http').existsSync(), isFalse);
    });

    test('what others wrote meanwhile stays, and the change is one', () async {
      s.many
        ..put(1)
        ..put(2, url: 'https://a.test/2');
      at('favorites.http').writeAsStringSync('### Mine\r\nGET https://m.test/\r\n');
      final all = await load([1, 2]);
      at('favorites.http').writeAsStringSync('// note\r\n### Theirs\r\nGET https://t.test/\r\n\r\n\r\n');
      final before = HttpSource.saved.value;
      await all.save(path: s.favorites);
      expect(HttpSource.saved.value, before + 1);
      expect(
        at('favorites.http').readAsStringSync(),
        '// note\r\n### Theirs\r\nGET https://t.test/\r\n\r\n'
        '### GET /x\r\nGET https://a.test/x\r\n\r\n### GET /2\r\nGET https://a.test/2\r\n',
      );
    });

    test('nothing is half written', () async {
      s.many.put(1);
      final all = await load([1]);
      at('favorites.http').writeAsStringSync('### Mine\nGET https://m.test/\n');
      // The values cannot be written.
      Directory('${home.path}/http-client.private.env.json').createSync();
      final before = HttpSource.saved.value;
      await expectLater(all.save(path: s.favorites, useServer: true), throwsException);
      await expectLater(all.save(name: 'New', useServer: true), throwsException);
      expect(at('favorites.http').readAsStringSync(), '### Mine\nGET https://m.test/\n');
      expect(at('New.http').existsSync(), isFalse);
      expect(HttpSource.saved.value, before);

      final source = HttpSource.read(s.favorites);
      await expectLater(
        source.addAll([const Saved(url: 'https://a.test/'), const Saved(url: 'https://a.test/', body: '### x')]),
        throwsA(isA<NotStorable>()),
      );
      expect(at('favorites.http').readAsStringSync(), '### Mine\nGET https://m.test/\n');
    });

    test('a file or a group is as before if what comes then fails', () {
      final file = at('a.http')..writeAsStringSync('old');
      Never fail() => throw const FormatException();
      expect(() => writeOrRestore(file, 'new', fail), throwsFormatException);
      expect(file.readAsStringSync(), 'old');
      expect(() => writeOrRestore(at('b.http'), 'new', fail), throwsFormatException);
      expect(at('b.http').existsSync(), isFalse);
    });
  });

  /// Lets files be read and written, which the clock of a test does not.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<FakeSession> open(WidgetTester tester, {Locale locale = const Locale('en')}) async {
    final s = FakeSession([record(5, 0, kind: 'event'), record(2, 200), record(1, 200)], home: home.path);
    await pump(tester, s, locale, Brightness.dark, const Size(1280, 800));
    s
      ..select(5, index: 0)
      ..toggle(2, 1)
      ..toggle(1, 2);
    await tester.pumpAndSettle();
    return s;
  }

  Future<void> save(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Finder within(Finder f) => find.descendant(of: find.byType(KeepManySheet), matching: f);

  testWidgets('the chosen ones go into a new group', (tester) async {
    at('Users.http').writeAsStringSync('');
    await open(tester);
    await save(tester);
    expect(within(find.text('/v1/items/1')), findsOneWidget);
    expect(within(find.text('POST')), findsOneWidget);
    expect(within(find.text('2 / 3')), findsOneWidget);
    expect(find.byTooltip(RegExp('^Not a request\n')), findsOneWidget);
    expect(tester.widgetList<Checkbox>(within(find.byType(Checkbox))).where((c) => c.onChanged == null).length, 1);

    await tester.tap(within(find.text('No group')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'New group…'));
    await tester.pumpAndSettle();
    final button = within(find.widgetWithText(FilledButton, 'Save'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull, reason: 'it has no name yet');
    await tester.enterText(within(find.byType(TextField)), 'Users');
    await tester.pumpAndSettle();
    await tester.tap(button);
    await settle(tester);
    expect(find.text('There is a group named “Users”.'), findsOneWidget);
    expect(at('Users.http').readAsStringSync(), isEmpty);

    await tester.enterText(within(find.byType(TextField)), 'Items');
    await tester.tap(within(find.text('Use {{baseUrl}} for https://api.example.com')));
    await tester.pumpAndSettle();
    await tester.tap(button);
    await settle(tester);
    expect(find.byType(KeepManySheet), findsNothing);
    expect(find.text('Saved to API requests'), findsOneWidget);
    final kept = HttpSource.read(at('Items.http').path).file.requests;
    expect([for (final r in kept) r.name], ['GET /v1/items/1', 'POST /v1/items/2']);
    expect(kept.first.url, startsWith('{{baseUrl}}/v1/items/1?'));
    expect(kept.last.body, 'name=Ada+L&city=Z%C3%BCrich&x');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the menu offers it for several, and a choice can be taken back', (tester) async {
    final s = await open(tester);
    await tester.tapAt(tester.getCenter(find.textContaining('/v1/items/1').first), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(s.picked, hasLength(3));
    await tester.tap(find.widgetWithText(MenuItemButton, 'Save to API requests…'));
    await settle(tester);
    await tester.tap(within(find.text('/v1/items/1')));
    await tester.pumpAndSettle();
    expect(within(find.text('1 / 3')), findsOneWidget);
    await tester.tap(within(find.widgetWithText(FilledButton, 'Save')));
    await settle(tester);
    expect(HttpSource.read(at('favorites.http').path).file.requests.single.name, 'POST /v1/items/2');
  });

  testWidgets('it fits in Chinese, and cancelling writes nothing', (tester) async {
    await open(tester, locale: const Locale('zh'));
    await save(tester);
    expect(within(find.text('用 {{baseUrl}} 代替 https://api.example.com')), findsOneWidget);
    await tester.tap(within(find.text('取消')));
    await settle(tester);
    expect(find.byType(KeepManySheet), findsNothing);
    expect(at('favorites.http').existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });
}
