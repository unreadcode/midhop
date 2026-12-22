import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shunt/engine/models.dart';
import 'package:shunt/engine/session.dart';
import 'package:shunt/ui/palette.dart';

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
    await tester.tap(find.byTooltip('Clear list'));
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
    await tester.tap(find.byTooltip('Clear filter'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.filter.isActive, isFalse);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
