import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/timeline.dart';
import 'package:midhop/ui/timeline_bar.dart';

import 'fakes.dart';

const _t = 1798035448000;

void main() {
  Summary at(int ms, int wait, int all, {String kind = 'http', bool done = true}) =>
      record(ms + 1, 200, start: _t + ms, firstByte: wait * 1000, duration: all * 1000, kind: kind, done: done);
  void expectBar(Bar? b, double start, double answer, double end) {
    expect(b!.start, closeTo(start, .001));
    expect(b.answer, closeTo(answer, .001));
    expect(b.end, closeTo(end, .001));
  }

  test('requests share one axis, whatever their order', () {
    final a = at(0, 100, 200), b = at(300, 500, 700), t = Timeline.of([b, a]);
    expectBar(t.bar(a), 0, .1, .2);
    expectBar(t.bar(b), .3, .8, 1);
    expect(t.pauses, isEmpty);
    expect(Timeline.of([b, a]), t);
    expect(Timeline.of([a]), isNot(t));
  });

  test('long pauses are shortened', () {
    final a = at(0, 0, 480), b = at(3600000, 240, 480), t = Timeline.of([a, b]);
    expectBar(t.bar(a), 0, .48, .48);
    expectBar(t.bar(b), .52, .76, 1);
    expect(t.pauses.single, closeTo(.5, .001));
    // Many of them leave room for the requests.
    final many = [for (var i = 0; i < 40; i++) at(i * 60000, 10, 20)];
    final bar = Timeline.of(many).bar(many.last)!;
    expect(bar.end - bar.start, closeTo(.6 / 40, .001));
  });

  test('open connections do not stretch the axis', () {
    final a = at(1000, 50, 100), b = at(0, 10, 9000000, kind: 'websocket'), t = Timeline.of([a, b]);
    expectBar(t.bar(a), 0, .5, 1);
    expect(t.bar(b)!.end, 1);
    expectBar(Timeline.of([b]).bar(b), 0, 0, 1);
    final running = at(1000, 50, 60, done: false);
    expectBar(Timeline.of([a, running]).bar(running), 0, .5, 1);
  });

  test('a new connection has its place, also before the request', () {
    Summary with_(int from, int at) => record(
      1,
      200,
      start: _t + from,
      firstByte: 60000,
      duration: 100000,
      setup: {'at_us': at * 1000, 'dns_us': 10000, 'connect_us': 20000, 'tls_us': 10000},
    );
    void expectSetup(Summary r, List<double> places) {
      final bar = Timeline.of([r]).bar(r)!;
      for (final (i, place) in places.indexed) {
        expect(bar.setup[i], closeTo(place, .001));
      }
    }

    final within = with_(0, 10);
    expectBar(Timeline.of([within]).bar(within), 0, .6, 1);
    expectSetup(within, [.1, .2, .4, .5]);
    expect(within.setup!.waited(within.firstByte).inMilliseconds, 20);

    final before = with_(0, -100);
    expectBar(Timeline.of([before]).bar(before), .5, .8, 1);
    expectSetup(before, [0, .05, .15, .2]);
    expect(before.setup!.waited(before.firstByte).inMilliseconds, 60);

    // Long before: the pause between is shortened like any other.
    expect(Timeline.of([with_(0, -60000)]).pauses, hasLength(1));
    expect(Timeline.of([within]).bar(at(0, 1, 2))!.setup, isEmpty);
  });

  test('odd records do no harm', () {
    final none = record(1, 200), event = at(0, 0, 0, kind: 'event'), zero = at(5, 0, 0);
    expect(Timeline.of([]).bar(none), isNull);
    final t = Timeline.of([none, event, zero]);
    expect((t.bar(none), t.bar(event)), (null, null));
    final b = t.bar(zero)!;
    expect([b.start, b.answer, b.end].every((x) => x >= 0 && x <= 1), isTrue);
  });

  testWidgets('the detail lists the steps', (tester) async {
    final s = FakeSession([record(1, 200), record(2, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 1800));
    s.select(1, open: true);
    await tester.pumpAndSettle();
    for (final text in ['Connecting', '62 ms', 'Connect', '12 ms', '20 ms', '30 ms', '18 ms']) {
      expect(find.textContaining(text), findsWidgets, reason: text);
    }
    s.select(2);
    await tester.pumpAndSettle();
    expect(find.text('Used an open connection'), findsOneWidget);
    expect(find.textContaining('80 ms'), findsOneWidget);
  });

  testWidgets('wide lists show the bars of the rows on screen', (tester) async {
    final rows = [for (var i = 0; i < 90; i++) record(i + 1, 200, start: _t + i * 100)];
    final s = FakeSession(rows);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
    await tester.pumpAndSettle();
    expect(find.text('Timeline'), findsOneWidget);
    BarPainter bar(int id) =>
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byWidgetPredicate((w) => w is TimelineBar && w.record.id == id),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as BarPainter;
    final last = bar(90).axis.value.bar(rows.last)!;
    expect(last.end, 1);
    expect(last.start, greaterThan(.8));
    expect(bar(90).axis.value.bar(rows[70])!.start, greaterThan(0));

    // Scrolling fits the axis to what is there then.
    await tester.drag(find.byType(ListView).last, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(bar(1).axis.value.bar(rows.first)!.start, 0);
    expect(bar(1).axis.value.bar(rows.first)!.end, greaterThan(.05));

    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1000, 800));
    await tester.pumpAndSettle();
    expect(find.text('Timeline'), findsNothing);
    expect(find.byType(TimelineBar), findsNothing);
  });
}
