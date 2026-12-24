import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/condition.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/stats.dart';
import 'package:midhop/ui/stats.dart';

import 'fakes.dart';

Stat _stat(String name, int count, {String path = '', int failed = 0, int timed = 1, int ms = 0, int received = 0}) =>
    Stat(
      name: name,
      path: path,
      count: count,
      failed: failed,
      received: received,
      timed: timed,
      median: Duration(milliseconds: ms),
      p95: Duration(milliseconds: ms * 2),
      time: Duration(milliseconds: ms * 3),
    );

void main() {
  final sheet = find.byType(StatsSheet);
  Finder within(Finder f) => find.descendant(of: sheet, matching: f);

  Future<FakeSession> open(WidgetTester tester, Stats Function(StatsBy) figures, {Locale? locale}) async {
    final s = FakeSession([record(1, 200)]);
    s.fake.figures = figures;
    await pump(tester, s, locale ?? const Locale('en'), Brightness.light, const Size(1280, 800));
    unawaited(showStats(tester.element(find.byType(Scaffold).first), s));
    await tester.pumpAndSettle();
    return s;
  }

  /// The names from top to bottom.
  List<String> order(WidgetTester tester, List<String> names) => [...names]
    ..sort((a, b) => tester.getTopLeft(within(find.text(a))).dy.compareTo(tester.getTopLeft(within(find.text(b))).dy));

  testWidgets('the menu of a request opens the statistics', (tester) async {
    final s = FakeSession([record(1, 200), record(2, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    expect(s.fake.counted, isEmpty, reason: 'nothing is counted while the window is closed');
    await tester.tap(find.textContaining('/v1/items/1').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Statistics…'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(s.fake.counted, [(const Filter(), StatsBy.host)]);
    await tester.tap(tip('Close'));
    await tester.pumpAndSettle();
    s
      ..tick += 1
      ..hold([]);
    await tester.pump(const Duration(seconds: 3));
    expect(s.fake.counted, hasLength(1), reason: 'nor after it was closed');
  });

  testWidgets('columns are sorted by a click', (tester) async {
    await open(
      tester,
      (by) => Stats(by, _stat('', 10, failed: 3, ms: 70), [
        _stat('b.test', 6, ms: 20, received: 1500),
        _stat('a.test', 3, failed: 3, ms: 900),
        _stat('c.test', 1, timed: 0),
      ], rest: 7),
    );
    const names = ['a.test', 'b.test', 'c.test'];
    expect(order(tester, names), ['b.test', 'a.test', 'c.test']);
    expect(within(find.text('Total')), findsOneWidget);
    expect(within(find.text('210 ms')), findsOneWidget);
    expect(within(find.text('1.5 kB')), findsOneWidget);
    expect(within(find.text('–')), findsNWidgets(3), reason: 'no time is not 0 ms');
    expect(within(find.text('7 more with fewer requests are not listed')), findsOneWidget);
    Future<List<String>> by(String title) async {
      await tester.tap(within(find.text(title)));
      await tester.pumpAndSettle();
      return order(tester, names);
    }

    expect(await by('Median'), ['a.test', 'b.test', 'c.test']);
    expect(await by('Median'), ['b.test', 'a.test', 'c.test'], reason: 'one without a time is never the fastest');
    expect(await by('Failed'), ['a.test', 'b.test', 'c.test']);
    expect(await by('Requests'), ['b.test', 'a.test', 'c.test']);
    expect(await by('Requests'), ['c.test', 'a.test', 'b.test']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a click on a group filters the list, and another one takes that back', (tester) async {
    final s = await open(
      tester,
      (by) => Stats(by, _stat('', 9), switch (by) {
        StatsBy.host => [_stat('a.test', 9)],
        StatsBy.path => [_stat('a.test', 5, path: '/v1'), _stat('a.test', 4)],
        StatsBy.app => [_stat('Mail', 5), _stat('', 4)],
        StatsBy.type => [_stat('image/png', 9)],
      }),
    );
    s.setFilter(const Filter(only: 'error', after: 3, sort: '-time'));
    Future<void> tap(String text) async {
      await tester.tap(within(find.text(text)));
      await tester.pumpAndSettle();
    }

    await tap('a.test');
    expect(s.filter, const Filter(only: 'error', after: 3, sort: '-time', host: 'a.test'));
    expect(s.fake.counted.last.$1, s.filter.copyWith(sort: ''), reason: 'the window follows the filter');
    await tap('a.test');
    expect(s.filter.host, '');

    await tap('Path');
    expect(s.fake.counted.last.$2, StatsBy.path);
    await tap('a.test/v1');
    expect((s.filter.host, s.filter.path), ('a.test', '/v1'));
    await tap('a.test/v1');
    expect((s.filter.host, s.filter.path), ('', ''));
    await tap('a.test/');
    expect(s.filter.host, '', reason: 'the root alone cannot be asked for');

    await tap('App');
    await tap('Mail');
    expect(s.filter.app, 'Mail');
    final before = s.filter;
    await tester.tap(within(find.text('–')).first);
    await tester.pumpAndSettle();
    expect(s.filter, before);
    await tap('Mail');

    await tap('Content type');
    s.addCondition(Condition(value: 'x'));
    final type = Condition(field: FilterField.type, op: Op.equals, value: 'image/png');
    await tap('image/png');
    expect(s.filter.where, [Condition(value: 'x'), type]);
    await tap('image/png');
    expect(s.filter.where, [Condition(value: 'x')]);
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('zh'), Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')]) {
    testWidgets('it fits in $locale', (tester) async {
      await open(
        tester,
        locale: locale,
        (by) => Stats(
          by,
          _stat('', 1234567, ms: 99999999),
          [_stat('a.test', 1, path: '/${'long/' * 100}')],
          rest: 100000,
          searching: true,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('changes are followed at most once a second', (tester) async {
    final s = FakeSession([record(1, 200)]), asked = s.fake.counted;
    final feed = StatsFeed(s);
    addTearDown(feed.dispose);
    await tester.pump();
    expect(asked, hasLength(1));
    void change() => s
      ..tick += 1
      ..hold([]);
    for (var i = 0; i < 9; i++) {
      change();
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(asked, hasLength(1));
    await tester.pump(const Duration(milliseconds: 200));
    expect(asked, hasLength(2));
    s.hold([]);
    await tester.pump(const Duration(seconds: 3));
    expect(asked, hasLength(2), reason: 'nothing has changed');

    // Clearing the list shows at once, even while an answer is on its way.
    final wait = Completer<void>();
    s.fake
      ..slow = wait.future
      ..figures = (by) => Stats(by, Stat(count: asked.length), const []);
    change();
    await tester.pump(const Duration(seconds: 1));
    expect(asked, hasLength(3));
    s.count = 5;
    s.clear();
    feed.group(StatsBy.app);
    s.fake.slow = null;
    wait.complete();
    await tester.pump();
    expect(asked.skip(3), [(const Filter(after: 5), StatsBy.app)]);
    expect((feed.stats!.by, feed.stats!.total.count), (StatsBy.app, 4));
  });

  testWidgets('a lost engine and a refusal break nothing', (tester) async {
    final s = _Losing();
    s.fake.figures = (by) => Stats(by, const Stat(count: 1), const []);
    final feed = StatsFeed(s);
    await tester.pump();
    expect(feed.stats!.total.count, 1);

    s.fake.gone = true;
    s
      ..tick += 1
      ..hold([]);
    await tester.pump(const Duration(seconds: 1));
    expect((feed.stats!.total.count, feed.error), (1, ''));
    s.engine = null;
    s.hold([]);
    await tester.pump(const Duration(seconds: 3));
    expect(feed.stats, isNull, reason: 'the next engine may have other requests');

    s.fake.gone = false;
    s.engine = s.fake;
    s.hold([]);
    await tester.pump();
    expect(feed.stats!.total.count, 1);

    s.fake.figures = (_) => throw EngineError(400, 'missing )');
    s.setFilter(
      Filter(
        where: [Condition(value: '(', op: Op.matches)],
      ),
    );
    await tester.pump();
    expect((feed.stats!.total.count, feed.error), (1, 'missing )'));
    s.fake.figures = (by) => Stats(by, const Stat(count: 2), const []);
    s.resetFilter();
    await tester.pump();
    expect((feed.stats!.total.count, feed.error), (2, ''));

    // The window is closed while an answer is on its way.
    final wait = Completer<void>();
    s.fake.slow = wait.future;
    s.setFilter(const Filter(host: 'a.test'));
    feed.dispose();
    wait.complete();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  test('the pace is that of the clock, not only of timers', () async {
    final s = FakeSession([]), feed = StatsFeed(s);
    await Future<void>.delayed(StatsFeed.pause + const Duration(milliseconds: 100));
    s
      ..tick += 1
      ..hold([]);
    expect(s.fake.counted, hasLength(2), reason: 'after a rest there is no need to wait');
    feed.dispose();
  });
}

/// Its engine can go and come back.
class _Losing extends FakeSession {
  _Losing() : super([]);

  late EngineClient? engine = fake;

  @override
  EngineClient? get client => engine;
}
