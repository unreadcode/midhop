import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shunt/engine/models.dart';
import 'package:shunt/engine/session.dart';
import 'package:shunt/ui/palette.dart';
import 'package:shunt/ui/record_list.dart';

import 'fakes.dart';

void main() {
  const locales = [Locale('en'), Locale('zh'), Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')];

  for (final locale in locales) {
    testWidgets('fits the smallest window in $locale', (tester) async {
      final s = FakeSession([
        record(1, 200),
        record(2, 404),
        record(3, 0, error: 'refused'),
        record(4, 200, done: false),
      ]);
      for (final b in Brightness.values) {
        await pump(tester, s, locale, b, const Size(960, 480));
        expect(find.textContaining('/v1/items/'), findsNWidgets(4));
      }
      s.select(1); // the detail opens; without an engine it stays empty
      await tester.pump();
      expect(tester.takeException(), isNull);
      final empty = FakeSession([]);
      await pump(tester, empty, locale, Brightness.light, const Size(960, 480));
      empty
        ..phase = Phase.stopped
        ..reason = StopReason.missing
        ..select(null);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('arrow keys move the selection', (tester) async {
    final s = FakeSession([for (var i = 1; i <= 100; i++) record(i, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.tap(find.textContaining('/v1/items/99?'));
    await tester.pump();
    expect(s.selected, 99, reason: 'the list follows the newest request');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    expect(s.selected, 97);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(s.selected, 98);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(s.selected, isNull);
  });

  testWidgets('typing filters the list, and the filter can be reset', (tester) async {
    final s = FakeSession([]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.enterText(find.byType(TextField), 'users');
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.filter.query, 'users');
    await tester.tap(find.text('Show all requests'));
    await tester.pump();
    expect(s.filter.isActive, isFalse);
    expect(find.text('users'), findsNothing);
  });

  test('the selected segment stands out from its trough', () {
    for (final p in [Palette.light, Palette.dark]) {
      expect(p.raised.computeLuminance(), greaterThan(p.line.computeLuminance()));
      expect((p.ink.computeLuminance() - p.raised.computeLuminance()).abs(), greaterThan(.4));
    }
  });

  testWidgets('the list can be cleared while the filter hides everything', (tester) async {
    final s = FakeSession([])..count = 5;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.tap(tip('Clear list'));
    await tester.pump();
    expect(s.filter.after, 5);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, CupertinoIcons.trash)).onPressed, isNull);
  });

  testWidgets('a host in the sidebar narrows the list', (tester) async {
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.tap(find.text('api.example.com'));
    await tester.pump();
    expect(s.filter.host, 'api.example.com');
    // Clearing the list removes the host, but not the way back.
    s
      ..groups = const Groups()
      ..clear();
    await tester.pump();
    expect(find.text('api.example.com'), findsOneWidget);
    await tester.tap(find.text('All requests'));
    expect(s.filter.host, isEmpty);
  });

  testWidgets('an app in the sidebar adds to the host, and a second click undoes it', (tester) async {
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.tap(find.text('api.example.com'));
    await tester.pump();
    await tester.tap(find.text('Safari'));
    await tester.pump();
    expect((s.filter.host, s.filter.app), ('api.example.com', 'Safari'));
    await tester.tap(find.text('Safari'));
    expect((s.filter.host, s.filter.app), ('api.example.com', ''));
  });

  testWidgets('command-F goes to the filter, and its button empties it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(960, 480));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'users');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(tip('Clear filter'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.filter.isActive, isFalse);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<FakeSession> list(WidgetTester tester, int rows) async {
    final s = FakeSession([for (var i = 1; i <= rows; i++) record(i, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.pumpAndSettle();
    return s;
  }

  Finder row(int id) => find.textContaining('/v1/items/$id?').first;
  Future<void> hold(WidgetTester tester, LogicalKeyboardKey key, Future<void> Function() work) async {
    await tester.sendKeyDownEvent(key);
    await work();
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('several requests are chosen with Shift, Ctrl and the arrow keys', (tester) async {
    final s = await list(tester, 100);
    await tester.tap(row(90));
    await tester.pumpAndSettle();
    await hold(tester, LogicalKeyboardKey.shift, () => tester.tap(row(93)));
    expect(s.picked, {90, 91, 92, 93});
    expect(s.selected, 90, reason: 'the detail stays');
    await hold(tester, LogicalKeyboardKey.control, () => tester.tap(row(91)));
    expect(s.picked, {90, 92, 93});
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(s.picked, {90});

    await hold(tester, LogicalKeyboardKey.shift, () async {
      for (final key in ['down', 'down', 'up']) {
        await tester.sendKeyEvent(key == 'up' ? LogicalKeyboardKey.arrowUp : LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
    });
    expect(s.picked, {90, 91});
    await hold(tester, LogicalKeyboardKey.control, () => tester.sendKeyEvent(LogicalKeyboardKey.keyA));
    expect(s.picked.length, 100);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(s.selected, 1);
    expect(s.picked, {1});
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(s.selected, 100);
  });

  testWidgets('the keys act on the chosen requests', (tester) async {
    final s = await list(tester, 10);
    await tester.tap(row(2));
    await hold(tester, LogicalKeyboardKey.control, () => tester.tap(row(1)));
    Future<void> press(LogicalKeyboardKey key) =>
        hold(tester, LogicalKeyboardKey.control, () => tester.sendKeyEvent(key));
    await press(LogicalKeyboardKey.keyD);
    expect(s.fake.marks.single.$1, [2, 1]);
    expect(s.fake.marks.single.$2, isTrue);
    await press(LogicalKeyboardKey.keyR);
    expect(s.fake.sent.length, 2);
    await press(LogicalKeyboardKey.keyP);
    expect(s.fake.recording, isFalse);
    await press(LogicalKeyboardKey.slash);
    expect(find.byType(Dialog), findsOneWidget);
    await press(LogicalKeyboardKey.keyK);
    expect(s.filter.after, 0, reason: 'a dialog has the keyboard to itself');
  });

  testWidgets('the menu of a request filters, copies and adds rules', (tester) async {
    final s = await list(tester, 10);
    Future<void> choose(List<String> items) async {
      await tester.tap(row(3), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      for (final i in items) {
        await tester.tap(find.text(i).last);
        await tester.pumpAndSettle();
      }
    }

    await choose(['Hide api.example.com']);
    expect(s.filter.query, '-host:=api.example.com');
    expect(s.selected, isNull, reason: 'the menu opens no detail');
    expect(find.text('-host:=api.example.com'), findsOneWidget);
    await choose(['Show only Safari']);
    expect(s.filter.app, 'Safari');
    await choose(['New rule', 'Block']);
    expect(find.text('https://api.example.com/v1/items/3'), findsWidgets);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.kept.single.kind, RuleKind.block);
  });

  testWidgets('the filter opens after a menu was dismissed', (tester) async {
    await list(tester, 10);
    await tester.tap(row(3), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('New rule'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(600, 600));
    await tester.pumpAndSettle();
    expect(find.text('New rule'), findsNothing);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text('body:'), findsOneWidget);
  });

  testWidgets('a click on a heading sorts', (tester) async {
    final s = await list(tester, 10);
    for (final want in ['-time', 'time', '']) {
      await tester.tap(find.text('Time'));
      await tester.pumpAndSettle();
      expect(s.filter.sort, want);
    }
    await tester.tap(find.text('Status'));
    await tester.pump();
    expect(s.filter.sort, 'status');
  });

  testWidgets('the filter offers conditions', (tester) async {
    final s = await list(tester, 10);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text('body:'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'ho');
    await tester.pump();
    await tester.tap(find.text('host:'));
    await tester.pump();
    await tester.tap(find.text('host:=api.example.com'));
    await tester.pump();
    expect(find.text('host:=api.example.com '), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(s.filter.query.trim(), 'host:=api.example.com');
    expect(s.prefs.recent, ['host:=api.example.com']);
    // The list has the keys now.
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
  });

  testWidgets('two requests are compared', (tester) async {
    final s = await list(tester, 10);
    await tester.tap(row(1));
    await hold(tester, LogicalKeyboardKey.control, () => tester.tap(row(2)));
    expect(s.picked, {1, 2});
    await tester.runAsync(() async {
      await tester.tap(find.text('Compare'));
      for (var i = 0; i < 100 && find.byType(Dialog).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Request ('), findsOneWidget);
    await tester.tap(find.textContaining('Request ('));
    await tester.pumpAndSettle();
    expect(find.textContaining('POST https://api.example.com/v1/items/2'), findsOneWidget);
  });

  testWidgets('a slow range does not replace a newer choice', (tester) async {
    final s = await list(tester, 100);
    final wait = Completer<void>();
    s.fake.slow = wait.future;
    await hold(tester, LogicalKeyboardKey.control, () => tester.sendKeyEvent(LogicalKeyboardKey.keyA));
    await tester.tap(row(97));
    wait.complete();
    await tester.pumpAndSettle();
    expect(s.picked, {97});
  });

  testWidgets('a filter leaves no hidden request chosen', (tester) async {
    final s = await list(tester, 10);
    await tester.tap(row(2));
    await hold(tester, LogicalKeyboardKey.shift, () => tester.tap(row(4)));
    s.setFilter(s.filter.copyWith(sort: 'time'));
    expect(s.picked, {2, 3, 4});
    s.setFilter(s.filter.copyWith(query: 'x'));
    expect(s.picked, {2});
  });

  testWidgets('a range starts at the row and grows at its end', (tester) async {
    final s = await list(tester, 100);
    await tester.tap(row(85));
    await hold(tester, LogicalKeyboardKey.shift, () async {
      await tester.tap(row(90));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    });
    expect(s.picked, {85, 86, 87, 88, 89, 90, 91});
  });

  testWidgets('sorting shows the top, and clearing follows again', (tester) async {
    final s = await list(tester, 100);
    ScrollPosition at() => tester
        .state<ScrollableState>(find.descendant(of: find.byType(RecordList), matching: find.byType(Scrollable)).first)
        .position;
    expect(at().pixels, at().maxScrollExtent);
    await tester.tap(find.text('Size'));
    await tester.pumpAndSettle();
    expect(at().pixels, 0);
    s.setFilter(const Filter());
    await tester.pumpAndSettle();
    expect(at().pixels, at().maxScrollExtent);
  });

  testWidgets('panes fit whatever widths were kept', (tester) async {
    final s = FakeSession([record(1, 200)])
      ..prefs.sidebar = 400
      ..prefs.detail = .8;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(960, 600));
    await tester.pumpAndSettle();
    s.select(1, index: 0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(RecordList), findsOneWidget);
  });

  testWidgets('unfinished input is not a filter, and the arrow keys return to the list', (tester) async {
    final s = await list(tester, 10);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'deng',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(s.filter.query, '');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'deng', selection: TextSelection.collapsed(offset: 4)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(s.filter.query, 'deng');
    await tester.tap(find.text('Safari'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
  });
}
