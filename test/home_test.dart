import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/condition.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/session.dart';
import 'package:midhop/ui/address_menu.dart';
import 'package:midhop/ui/list_head.dart';
import 'package:midhop/ui/method_tag.dart';
import 'package:midhop/ui/filter_form.dart';
import 'package:midhop/ui/palette.dart';
import 'package:midhop/ui/rail.dart';
import 'package:midhop/ui/record_list.dart';
import 'package:midhop/ui/sidebar.dart';

import 'package:midhop/ui/detail.dart';
import 'fakes.dart';

final filterField = find.descendant(of: find.byType(FilterForm), matching: find.byType(TextField));
final filterIcon = find.descendant(of: find.byType(ListHead), matching: find.byIcon(CupertinoIcons.search));
final sidebarField = find.descendant(of: find.byType(Sidebar), matching: find.byType(TextField));

/// Opens the filter form.
Future<void> form(WidgetTester tester) async {
  await tester.tap(filterIcon);
  await tester.pumpAndSettle();
}

/// Opens the panel with the sources.
Future<void> sources(WidgetTester tester) async {
  await tester.tap(find.byTooltip(RegExp(r'\nShow or hide sources$')));
  await tester.pumpAndSettle();
}

/// Finds an entry of that panel.
Finder source(String name) => find.descendant(of: find.byType(Sidebar), matching: find.text(name));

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
      s.select(1, open: true); // the detail opens; without an engine it stays empty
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

  testWidgets('a row names what a GraphQL request asks for', (tester) async {
    final s = FakeSession([
      record(1, 200, method: 'POST', op: 'mutation Login', url: 'https://api.example.com/graphql'),
      record(2, 200, op: 'query ${'Long' * 40}'),
    ]);
    for (final width in [1280.0, 620.0]) {
      await pump(tester, s, const Locale('en'), Brightness.light, Size(width, 480));
      expect(tester.takeException(), isNull);
      expect(find.text('mutation Login'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('graphql, mutation Login')), findsOneWidget);
    }
  });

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
    await form(tester);
    await tester.enterText(filterField, 'users');
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.filter.where, [Condition(value: 'users')]);
    await tester.tap(find.text('Show all requests'));
    await tester.pump();
    expect(s.filter.isActive, isFalse);
    expect(find.text('users'), findsNothing);
  });

  testWidgets('the list can be cleared while the filter hides everything', (tester) async {
    final s = FakeSession([])..count = 5;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await tester.tap(tip('Clear list'));
    await tester.pump();
    expect(s.filter.after, 5);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, CupertinoIcons.trash)).onPressed, isNull);
  });

  testWidgets('a gRPC call that failed is told from one that did not', (tester) async {
    final s = FakeSession([
      record(59, 200, type: 'application/grpc'),
      record(grpcId, 200, type: 'application/grpc', grpc: 5),
      record(webCallId, 200, type: 'application/grpc-web+proto', grpc: 7),
    ]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 760));
    expect(find.byTooltip('gRPC 5 NOT_FOUND'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^GET, gRPC 5 NOT_FOUND,')), findsOneWidget);
    await tester.tap(find.textContaining('/v1/items/$grpcId?'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('gRPC 5'), findsOneWidget);
    expect(find.text('5 NOT_FOUND'), findsOneWidget);
    expect(find.text('no such user'), findsOneWidget);

    expect(find.byTooltip('gRPC 7 PERMISSION_DENIED'), findsOneWidget);
    s.select(webCallId, open: true);
    await tester.pumpAndSettle();
    expect(find.text('gRPC 7'), findsOneWidget);
    expect(find.text('7 PERMISSION_DENIED'), findsOneWidget);
    expect(find.text('100% closed'), findsOneWidget);
  });

  testWidgets('errors of GraphQL are told although HTTP has 200', (tester) async {
    final s = FakeSession([
      record(60, 200, op: 'mutation Login', fault: 'failed', faultText: 'wrong password'),
      record(faultId, 200, op: 'query Feed', fault: 'partial', faultText: 'no such post'),
      record(62, 400, op: 'query Bad', fault: 'failed', faultText: 'syntax'),
    ]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 1000));
    Color? colour(Finder tooltip) =>
        tester.widget<Icon>(find.descendant(of: tooltip, matching: find.byType(Icon))).color;
    expect(colour(find.byTooltip('Failed\nwrong password')), Palette.dark.danger);
    expect(colour(find.byTooltip('Partly failed\nno such post')), Palette.dark.warning);
    expect(find.text('400'), findsOneWidget, reason: 'the status says it already');
    expect(find.bySemanticsLabel(RegExp('^GET, Partly failed,')), findsOneWidget);
    s.select(faultId, open: true);
    await tester.pumpAndSettle();
    for (final text in [
      'GraphQL 200',
      'Partly failed',
      'no such post',
      'user.posts[0]',
      'NOT_FOUND',
      '2 more errors',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
  });

  testWidgets('the list has all the room until a request is opened', (tester) async {
    final s = FakeSession([for (var i = 1; i <= 40; i++) record(i, 200, app: 'Safari')]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 760));
    final row = find.textContaining('/v1/items/35?'), list = find.byType(RecordList);
    final full = tester.getSize(list).width, at = tester.getTopLeft(row);
    expect(full, greaterThan(1200));
    expect(find.text('Safari'), findsWidgets);
    await tester.tap(row);
    await tester.pump();
    expect(find.byType(DetailPane), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(DetailPane), findsOneWidget);
    expect(tester.getSize(list).width, lessThan(full * .7));
    expect(tester.getTopLeft(find.descendant(of: list, matching: row)), at); // it stays under the pointer
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(DetailPane), findsNothing);
    expect(tester.getSize(list).width, full);
  });

  testWidgets('a source narrows the list, and a second click undoes it', (tester) async {
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    expect(find.byType(Sidebar), findsNothing);
    await sources(tester);
    await tester.tap(source('api.example.com'));
    await tester.pump();
    expect((s.filter.app, s.filter.host), ('', 'api.example.com'));
    // Clearing the list removes the host, but not the way back.
    final groups = s.groups;
    s
      ..groups = const Groups()
      ..clear();
    await tester.pump();
    expect(source('api.example.com'), findsOneWidget);
    await tester.tap(source('All requests'));
    expect((s.filter.app, s.filter.host), ('', ''));
    s.groups = groups;
    for (final app in ['Safari', '']) {
      s.setFilter(s.filter);
      await tester.pump();
      await tester.tap(source('Safari'));
      await tester.pump();
      expect((s.filter.app, s.filter.host), (app, ''));
    }
    await sources(tester);
    expect(find.byType(Sidebar), findsNothing);
    s.prefs.saveNow();
  });

  testWidgets('programs and hosts are two groups, and one of them is chosen', (tester) async {
    final s = FakeSession([record(1, 200)]);
    s.groups = Groups(
      total: 3,
      hosts: [Group('api.example.com', 2, alone: true), Group('b.test', 1)],
      apps: [
        Group('Safari', 2, hosts: [Group('api.example.com', 1), Group('b.test', 1)]),
      ],
    );
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    await sources(tester);
    expect(source('api.example.com'), findsOneWidget);
    expect(source('b.test'), findsOneWidget);
    await tester.tap(source('Safari'));
    await tester.pump();
    await tester.tap(source('api.example.com'));
    expect((s.filter.app, s.filter.host), ('', 'api.example.com'));
    s.prefs.saveNow();
  });

  testWidgets('long numbers keep their distance from the method', (tester) async {
    final s = FakeSession([
      for (final id in [7, 123456, 1234567]) record(id, 200),
    ])..count = 1234567;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    for (final id in ['123456', '1234567']) {
      final number = tester.getRect(find.text(id));
      final tag = tester.getRect(find.byType(MethodTag).first);
      final wide = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(id), matching: find.byType(RichText)),
      );
      expect(wide.didExceedMaxLines, isFalse);
      expect(tag.left - number.right, greaterThanOrEqualTo(0));
      expect(tag.left - number.left - wide.getMaxIntrinsicWidth(double.infinity), greaterThanOrEqualTo(8));
    }
    s.prefs.saveNow();
  });

  testWidgets('a jump builds few rows out of sight, and a row reads as one', (tester) async {
    final handle = tester.ensureSemantics();
    final s = FakeSession([for (var id = 1; id <= 200; id++) record(id, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 700));
    final list = find.descendant(of: find.byType(RecordList), matching: find.byType(ListView));
    final built = find.descendant(of: list, matching: find.byType(MethodTag, skipOffstage: false), skipOffstage: false);
    final pos = tester.widget<ListView>(list).controller!.position;
    pos.jumpTo(pos.maxScrollExtent / 2);
    await tester.pump();
    final most = tester.getSize(list).height / Sizes.row + 6;
    expect(built.evaluate().length, lessThanOrEqualTo(most));
    final row = find.semantics.byLabel(RegExp('GET, 200, '));
    expect(row, findsWidgets);
    tester.semantics.tap(row.first);
    await tester.pump();
    expect(s.selected, isNotNull);
    handle.dispose();
    s.prefs.saveNow();
  });

  testWidgets('chosen rows next to each other look like one block', (tester) async {
    final s = FakeSession([for (var id = 1; id <= 6; id++) record(id, 200)])
      ..selected = 1
      ..selectedIndex = 0
      ..picked = {1, 2, 3, 5};
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 700));
    BorderRadius corners(int id) {
      final box = find.ancestor(of: find.text('$id'), matching: find.byType(Container)).first;
      return (tester.widget<Container>(box).decoration! as BoxDecoration).borderRadius! as BorderRadius;
    }

    const r = Radius.circular(6);
    expect(Sizes.radius, const BorderRadius.all(r));
    expect(corners(1), const BorderRadius.vertical(top: r));
    expect(corners(2), BorderRadius.zero);
    expect(corners(3), const BorderRadius.vertical(bottom: r));
    expect(corners(5), Sizes.radius);
    // The row above changes with its neighbour.
    s.toggle(2, 1);
    await tester.pump();
    expect(corners(1), Sizes.radius);
    expect(corners(3), Sizes.radius);
    s.prefs.saveNow();
  });

  testWidgets('command-F goes to the filter, and its button empties it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(960, 480));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(tester.widget<TextField>(filterField).focusNode!.hasFocus, isTrue);
    await tester.enterText(filterField, 'users');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(tip('Remove this condition'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('users'), findsNothing);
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
    await form(tester);
    Future<void> choose(List<String> items) async {
      await tester.tap(row(3), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      for (final i in items) {
        await tester.tap(find.text(i).last);
        await tester.pumpAndSettle();
      }
    }

    await choose(['Hide api.example.com']);
    expect(s.filter.where, [Condition(field: FilterField.host, op: Op.equalsNot, value: 'api.example.com')]);
    expect(s.selected, isNull, reason: 'the menu opens no detail');
    expect(find.text('does not equal'), findsOneWidget);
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
    await form(tester);
    await tester.tap(row(3), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('New rule'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(120, 600));
    await tester.pumpAndSettle();
    expect(find.text('New rule'), findsNothing);
    await tester.tap(filterField);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(filterField).focusNode!.hasFocus, isTrue);
  });

  testWidgets('a title sorts, then turns the order round, then gives it up', (tester) async {
    final s = await list(tester, 10);
    final titles = {
      'Time': ['-time', 'time', ''],
      'Status': ['status', '-status', ''],
      '#': ['-id', ''],
    };
    for (final MapEntry(key: title, value: orders) in titles.entries) {
      for (final want in orders) {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        expect(s.filter.sort, want);
      }
    }
  });

  testWidgets('kinds add up, and all of them can be given up at once', (tester) async {
    final s = await list(tester, 3);
    Future<void> tap(String kind, String want) async {
      await tester.ensureVisible(find.text(kind));
      await tester.tap(find.text(kind));
      await tester.pumpAndSettle();
      expect(s.filter.only, want);
    }

    await tap('4xx', '4xx');
    await tap('JSON', 'json,4xx');
    await tap('XML', 'json,xml,4xx');
    await tap('JSON', 'xml,4xx');
    await tap('All', '');
  });

  testWidgets('the icons at the edge choose the marked requests', (tester) async {
    final s = await list(tester, 3);
    await tester.tap(tip('Marked'));
    await tester.pump();
    expect(s.filter.marked, isTrue);
    await tester.tap(tip('Requests'));
    expect(s.filter.marked, isFalse);
  });

  Future<void> choose(WidgetTester tester, String now, String next) async {
    await tester.tap(find.descendant(of: find.byType(FilterForm), matching: find.text(now)).last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(MenuItemButton, next).last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, next).last);
    await tester.pumpAndSettle();
  }

  testWidgets('a condition is put together from menus and a value', (tester) async {
    final s = await list(tester, 10);
    await form(tester);
    await choose(tester, 'Basics', 'Host');
    expect(s.filter.isActive, isFalse, reason: 'there is no value yet');
    await choose(tester, 'contains', 'equals');
    await tester.tap(filterField);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(FilterForm), matching: find.text('api.example.com')).last);
    await tester.pumpAndSettle();
    expect(s.filter.where, [Condition(field: FilterField.host, op: Op.equals, value: 'api.example.com')]);
    await tester.tap(tip('Match case'));
    await tester.pump();
    expect(s.filter.where.single.matchCase, isTrue);
    await tester.tap(filterField);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape); // empties it
    await tester.sendKeyEvent(LogicalKeyboardKey.escape); // goes to the list
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
  });

  testWidgets('conditions are added, switched off and removed one by one', (tester) async {
    final s = await list(tester, 10);
    await form(tester);
    await tester.enterText(filterField, 'items');
    // Without waiting for the end of the typing.
    await tester.tap(find.text('Add a condition'));
    await tester.pumpAndSettle();
    expect(filterField, findsNWidgets(2));
    await choose(tester, 'Basics', 'State');
    expect(s.filter.where, [
      Condition(value: 'items'),
      Condition(field: FilterField.state, op: Op.equals, value: 'error'),
    ]);
    await choose(tester, 'Failed', 'Marked');
    expect(s.filter.where.last.value, 'marked');
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(s.filter.where.single.field, FilterField.state);
    expect(find.text('items'), findsOneWidget, reason: 'it stays in the form');
    await tester.tap(tip('Remove this condition').last);
    await tester.pumpAndSettle();
    expect(s.filter.isActive, isFalse);
    expect(s.conditions.single.value, 'items');
    await tester.tap(tip('Remove this condition'));
    await tester.pumpAndSettle();
    expect(s.conditions.single.isBlank, isTrue, reason: 'one line always stays');
  });

  testWidgets('Enter goes to the list and keeps the value for later', (tester) async {
    final s = await list(tester, 10);
    await form(tester);
    await tester.tap(filterField);
    await tester.enterText(filterField, 'items');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(s.filter.where.single.value, 'items');
    expect(s.prefs.recent, ['items']);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
  });

  testWidgets('the form is closed until its button is used, and keeps its conditions', (tester) async {
    final s = await list(tester, 10);
    Color? color() => tester.widget<Icon>(filterIcon).color;
    expect(filterField, findsNothing);
    expect(color(), isNull);
    await form(tester);
    expect(tester.widget<TextField>(filterField).focusNode!.hasFocus, isTrue);
    await tester.enterText(filterField, 'items');
    await form(tester); // without waiting for the end of the typing
    expect(filterField, findsNothing);
    expect(s.filter.where, [Condition(value: 'items')]);
    expect(color(), isNotNull);
    await form(tester);
    expect(find.text('items'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape); // closes the suggestions, if any
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(filterField, findsNothing, reason: 'an empty form closes');
  });

  testWidgets('many conditions fit the smallest window', (tester) async {
    final s = FakeSession([record(1, 200)]);
    for (final locale in locales) {
      s.filtering = true;
      s.setConditions([for (final f in FilterField.values) Condition(value: 'x').about(f)]);
      await pump(tester, s, locale, Brightness.dark, const Size(960, 480));
      s.select(1, index: 0, open: true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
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
    expect(find.descendant(of: find.byType(Dialog), matching: find.text('method')), findsOneWidget);
    expect(find.descendant(of: find.byType(Dialog), matching: find.text('body')), findsOneWidget);
    await tester.tap(find.text('By line'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.textContaining('POST https://api.example.com/v1/items/2'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('only a double click opens the detail', (tester) async {
    final s = await list(tester, 20);
    final detail = find.byType(DetailPane);
    Future<void> click(int id, int ms) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.down(tester.getCenter(row(id)), timeStamp: Duration(milliseconds: ms));
      await g.up(timeStamp: Duration(milliseconds: ms + 20));
      await g.removePointer();
      await tester.pumpAndSettle();
    }

    await click(3, 1000);
    expect(s.selected, 3);
    await click(3, 3000); // too late for a double click
    await click(4, 3200); // another row
    await hold(tester, LogicalKeyboardKey.shift, () => click(6, 5000));
    await hold(tester, LogicalKeyboardKey.control, () => click(8, 7000));
    await hold(tester, LogicalKeyboardKey.control, () => click(8, 7100));
    await hold(tester, LogicalKeyboardKey.control, () => click(9, 9000));
    expect(s.picked, {4, 5, 6, 9});
    expect(detail, findsNothing);

    await click(5, 11000);
    await click(5, 11200);
    expect(tester.widget<DetailPane>(detail).id, 5);
    // An open one follows the choice.
    await click(7, 13000);
    expect(tester.widget<DetailPane>(detail).id, 7);

    // Closing it keeps the choice, and the next click does not bring it back.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(detail, findsNothing);
    expect(s.picked, {7});
    await click(8, 15000);
    expect(detail, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.widget<DetailPane>(detail).id, 8);
    await tester.tap(find.descendant(of: detail, matching: tip('Close')));
    await tester.pumpAndSettle();
    expect(detail, findsNothing);
    expect(s.picked, {8});
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(s.picked, isEmpty);

    // Nor does it come back after the list was cleared.
    await click(8, 17000);
    await click(8, 17100);
    s.clear();
    await click(9, 19000);
    expect(detail, findsNothing);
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
    s.setConditions([Condition(value: 'x')]);
    expect(s.picked, {2});
  });

  testWidgets('a range starts at the row and grows at its end', (tester) async {
    final s = await list(tester, 100);
    await tester.tap(row(92));
    await hold(tester, LogicalKeyboardKey.shift, () async {
      await tester.tap(row(97));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    });
    expect(s.picked, {92, 93, 94, 95, 96, 97, 98});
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
      ..prefs.share = .95
      ..prefs.sources = true;
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(960, 600));
    await tester.pumpAndSettle();
    s.select(1, index: 0, open: true);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(RecordList), findsOneWidget);
  });

  testWidgets('unfinished input is not a filter, and the arrow keys return to the list', (tester) async {
    final s = await list(tester, 10);
    await form(tester);
    await tester.tap(filterField);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'deng',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(s.filter.isActive, isFalse);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'deng', selection: TextSelection.collapsed(offset: 4)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(s.filter.where.single.value, 'deng');
    await tester.tap(find.byType(Rail), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
  });

  testWidgets('a host opens into its paths, and one of them is chosen', (tester) async {
    final s = await list(tester, 3);
    s
      ..groups = Groups(
        total: 9,
        hosts: [Group('a.test', 5, more: true), Group('b.test', 1)],
        levels: {
          'a.test': Level([Group('v1', 4, more: true), Group('%E4%BD%A0', 1)], 7),
          'a.test/v1': Level([Group('items', 3)]),
        },
      )
      ..setFilter(const Filter());
    await sources(tester);
    Finder fold(String name) => find.descendant(
      of: find.ancestor(of: source(name), matching: find.byType(InkWell)).first,
      matching: find.byWidgetPredicate((w) => w is Icon && (w.size == 9)),
    );
    expect(fold('b.test'), findsNothing, reason: 'nothing is below it');
    expect(source('v1'), findsNothing);
    await tester.tap(fold('a.test'));
    await tester.pumpAndSettle();
    expect(s.filter.host, '', reason: 'opening chooses nothing');
    expect(source('你'), findsOneWidget);
    expect(source('7 more'), findsOneWidget);
    await tester.tap(fold('v1'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(source('items')).dx, greaterThan(tester.getTopLeft(source('v1')).dx));
    await tester.tap(source('items'));
    await tester.pumpAndSettle();
    expect((s.filter.host, s.filter.path), ('a.test', '/v1/items'));

    // The choice stays in view when what it is in closes.
    await tester.tap(fold('a.test'));
    await tester.pumpAndSettle();
    expect(source('v1'), findsNothing);
    await tester.tap(source('/v1/items'));
    await tester.pumpAndSettle();
    expect((s.filter.host, s.filter.path), ('', ''));

    await tester.tap(fold('a.test'));
    await tester.pumpAndSettle();
    await tester.tap(source('items'));
    await tester.tap(source('b.test'));
    expect((s.filter.host, s.filter.path), ('b.test', ''), reason: 'a path belongs to its host');
    await tester.tap(source('items'));
    await tester.pumpAndSettle();
    await tester.tap(source('v1'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide /v1'));
    await tester.pumpAndSettle();
    expect((s.filter.host, s.filter.path), ('', ''));
    expect(s.filter.where.single.value, '*://a.test/v1*');
    s.prefs.saveNow();
  });

  testWidgets('groups of sources close, and keep the chosen one in view', (tester) async {
    final s = await list(tester, 3);
    s
      ..groups = Groups(
        total: 3,
        hosts: [for (final h in 'abc'.split('')) Group('$h.test', 1)],
        apps: [Group('Safari', 3)],
      )
      ..setFilter(const Filter());
    await sources(tester);
    await tester.tap(source('b.test'));
    await tester.tap(source('Host'));
    await tester.pump();
    expect(source('a.test'), findsNothing);
    expect(source('b.test'), findsOneWidget);
    expect(source('Safari'), findsOneWidget, reason: 'the other group stays open');
    expect(s.filter.host, 'b.test', reason: 'closing chooses nothing');
    await tester.tap(source('Host'));
    await tester.pump();
    expect(source('a.test'), findsOneWidget);
    s.prefs.saveNow();
  });

  testWidgets('an empty list says nothing, unless a filter is why', (tester) async {
    final s = await list(tester, 0);
    Finder texts() => find.descendant(of: find.byType(RecordList), matching: find.byType(Text));
    expect(find.byType(RecordList), findsOneWidget);
    expect(find.descendant(of: find.byType(RecordList), matching: find.byType(SelectableText)), findsNothing);
    final before = tester.widgetList(texts()).length;
    s.setFilter(const Filter(app: 'curl'));
    await tester.pumpAndSettle();
    expect(find.text('Show all requests'), findsOneWidget);
    expect(tester.widgetList(texts()).length, before + 2);
  });

  testWidgets('the list that is shown opens and closes the sources', (tester) async {
    final s = await list(tester, 3);
    expect(find.byType(Sidebar), findsNothing);
    await sources(tester);
    expect(find.byType(Sidebar), findsOneWidget);
    // Another list keeps the panel as it is.
    await tester.tap(tip('Marked'));
    await tester.pumpAndSettle();
    expect((s.filter.marked, s.prefs.sources), (true, true));
    await sources(tester);
    expect((s.filter.marked, s.prefs.sources), (true, false));
    s.prefs.saveNow();
  });

  testWidgets('the search for a source looks into closed groups and leaves the list alone', (tester) async {
    final s = await list(tester, 3);
    s
      ..groups = Groups(
        total: 3,
        hosts: [Group('api.test', 2), Group('cdn.test', 1)],
        apps: [Group('Safari', 3), Group('curl', 1)],
      )
      ..prefs.folded = {'hosts'}
      ..setFilter(const Filter());
    await sources(tester);
    await tester.tap(tip('Find an app or host'));
    await tester.pump();
    await tester.enterText(sidebarField, 'CDN');
    await tester.pump();
    expect(source('cdn.test'), findsOneWidget);
    expect(source('api.test'), findsNothing);
    expect(source('curl'), findsNothing);
    expect(s.filter.isActive, isFalse);
    await tester.enterText(sidebarField, 'zzz');
    await tester.pump();
    expect(find.text('No match'), findsOneWidget);
    // The first Escape empties the field, the second goes to the list.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(source('Safari'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(sidebarField, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(s.selected, 1);
    s.prefs.saveNow();
  });

  testWidgets('the strip copies the address and tells whether the certificate is trusted', (tester) async {
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied.add((c.arguments as Map)['text']);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final s = await list(tester, 3);
    final real = ownAddresses;
    addTearDown(() => ownAddresses = real);
    ownAddresses = () async => [('192.168.1.5', 'en0'), ('10.0.0.9', 'en7')];
    Future<void> pick(String address, String item) async {
      await tester.tap(find.text(address).first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, item));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    }

    await tester.tap(tip('Copy address'));
    await tester.pump();
    expect(copied, ['127.0.0.1:9080']);
    expect(find.byTooltip('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await pick('127.0.0.1:9080', '127.0.0.1:9080');
    expect(s.fake.shares, isEmpty, reason: 'it is chosen already');
    await pick('127.0.0.1:9080', '10.0.0.9:9080');
    expect(find.text('in use'), findsOneWidget);
    await pick('127.0.0.1:9080', '192.168.1.5:9080');
    expect(s.fake.shares, ['192.168.1.5']);
    s.proxy('on', shared: '192.168.1.5:9080');
    await tester.pumpAndSettle();
    await tester.tap(tip('Copy address'));
    await tester.pump(const Duration(seconds: 2));
    expect(copied.last, '192.168.1.5:9080');
    ownAddresses = () async => []; // the network is gone
    await tester.tap(find.text('192.168.1.5:9080'));
    await tester.pumpAndSettle();
    expect(find.text('Not available now'), findsOneWidget);
    await tester.tap(find.widgetWithText(MenuItemButton, '127.0.0.1:9080'));
    await tester.pumpAndSettle();
    expect(s.fake.shares, ['192.168.1.5', '']);

    await tester.tap(find.text('Certificate not trusted'));
    await tester.pumpAndSettle();
    expect(find.text('Capture without HTTPS'), findsNothing, reason: 'nobody asked for capture');
    await tester.tap(find.text('Trust certificate'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, isEmpty);
    expect(find.text('Certificate not trusted'), findsNothing);
    await tester.tap(find.byIcon(CupertinoIcons.checkmark_shield));
    await tester.pumpAndSettle();
    expect(find.text('Remove trust'), findsOneWidget);
  });

  testWidgets('a refusal at the start asks for trust, and cancelling leaves capture off', (tester) async {
    final s = await list(tester, 3);
    s.refuse(EngineError(412, 'not trusted'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, isEmpty);
    expect(find.byType(Dialog), findsNothing, reason: 'it asks once');
    s.refuse(EngineError(412, 'not trusted'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trust certificate'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, [(true, false)]);
    s.refuse(EngineError(500, 'the upstream cannot be used'));
    await tester.pumpAndSettle();
    expect(find.text('the upstream cannot be used'), findsOneWidget);
  });

  testWidgets('there is nothing to switch on while capturing runs or is about to', (tester) async {
    final s = await list(tester, 3);
    expect(find.text('Start capturing'), findsOneWidget, reason: 'another program has the system proxy');
    for (final proxy in ['off', 'on']) {
      s
        ..capturing = true
        ..proxy(proxy);
      await tester.pumpAndSettle();
      expect(find.text('Start capturing'), findsNothing);
      expect(find.byType(Switch), findsNothing);
    }
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    s.fake.trusted = true;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove trust'));
    await tester.tap(find.text('Remove trust'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, [(false, false)], reason: 'HTTPS would fail everywhere');
    expect(s.fake.trusted, isFalse);
  });

  testWidgets('capture asks for trust first and then starts', (tester) async {
    final s = await list(tester, 3);
    await tester.tap(find.text('Start capturing'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, isEmpty);
    await tester.tap(find.text('Trust certificate'));
    await tester.pumpAndSettle();
    expect(s.fake.captured, [(true, false)]);
    expect(s.certificate!.trusted, isTrue);
  });
}
