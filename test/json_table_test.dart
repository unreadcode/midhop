import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/client.dart';
import 'package:tapira/engine/format.dart';
import 'package:tapira/engine/json_table.dart';
import 'package:tapira/engine/models.dart';
import 'package:tapira/l10n/app_localizations.dart';
import 'package:tapira/ui/body_view.dart';
import 'package:tapira/ui/copy_button.dart';
import 'package:tapira/ui/palette.dart';

JsonTable? read(String json) => JsonTable.read(indentJson(json)!);

List<String> names(JsonTable t) => [for (final c in t.columns) c.name];

/// What each row shows, and null where there is nothing.
List<List<String?>> cells(JsonTable t) => [
  for (var row = 0; row < t.length; row++)
    [
      for (var i = 0; i < t.columns.length; i++)
        if (t.cell(row, i) case final cell?) t.shown(cell) else null,
    ],
];

String many(int rows, int columns) => jsonEncode([
  for (var row = 0; row < rows; row++) {for (var i = 0; i < columns; i++) 'c$i': i.isEven ? row * i : 'v$row'},
]);

void main() {
  group('reading', () {
    test('columns come in the order of their first appearance, and nothing is not null', () {
      final t = read('[{"b":1,"a":"x"},{"c":true,"a":null},{}]')!;
      expect(names(t), ['b', 'a', 'c']);
      expect(cells(t), [
        ['1', 'x', null],
        [null, 'null', 'true'],
        [null, null, null],
      ]);
      expect(t.path, r'$');
    });

    test('values stay as they are written', () {
      final t = read(r'[{"id":12345678901234567890,"p":1.50,"e":1E+2,"id":7},{"id":1,"i\u0064":2}]')!;
      expect(names(t), ['id', 'p', 'e', 'id']);
      expect(cells(t), [
        ['12345678901234567890', '1.50', '1E+2', '7'],
        ['1', null, null, '2'],
      ]);
      expect(t.rowText(0), '{\n  "id": 12345678901234567890,\n  "p": 1.50,\n  "e": 1E+2,\n  "id": 7\n}');
    });

    test('a string that looks like another value keeps its quotes', () {
      final t = read(r'[{"a":"7","b":"null","c":"","d":"{3}","e":" x","f":"7 up","g":"two\nlines","h":"\"q\""}]')!;
      expect(cells(t).single, ['"7"', '"null"', '""', '"{3}"', '" x"', '7 up', r'"two\nlines"', '"q"']);
    });

    test('objects and lists are short, with their text at hand', () {
      final t = read('[{"a":{"x":[1,2],"y":"}],","z":{}},"b":[1,[2,3]],"c":{},"d":[],"e":[{}]}]')!;
      expect(cells(t).single, ['{3}', '[2]', '{}', '[]', '[1]']);
      expect(t.detail(t.cell(0, 0)!), startsWith('{\n  "x": [\n    1,'));
      final long = read(
        jsonEncode([
          {'a': List.generate(5000, (i) => i), 'b': 'x' * 5000},
        ]),
      )!;
      for (var i = 0; i < 2; i++) {
        expect(long.detail(long.cell(0, i)!).length, lessThan(1100));
        expect(long.detail(long.cell(0, i)!), endsWith('…'));
      }
    });

    test('elements of another sort have a column of their own', () {
      final t = read('[{"a":1},7,{"a":2},null,{"a":3},{"a":4},[1,2]]')!;
      expect(names(t), ['a', r'$']);
      expect([for (final row in cells(t)) row[1]], [null, '7', null, 'null', null, null, '[2]']);
      expect(read('[{"a":1},7]'), isNull);
    });

    test('unicode, and what is none', () {
      final t = read(r'[{"名":"表\u683c","e":"😀","half":"\ud83d","\ud83d":1}]')!;
      expect(cells(t).single, ['表格', '😀', r'"\ud83d"', '1']);
      expect(t.columns.last.title, r'"\ud83d"');
      // Not cut within a character, however it is written.
      for (final one in ['😀', r'\ud83d\ude00', r'\n', r'\u0041']) {
        for (var before = 290; before < 304; before++) {
          final t = read('[{"a":"${'x' * before}${one * 20}"}]')!;
          final shown = t.shown(t.cell(0, 0)!);
          expect(shown, endsWith('…'));
          expect(shown, isNot(matches(RegExp(r'\p{Cs}|\\ud83d', unicode: true))), reason: '$one $before');
        }
      }
    });

    test('the one list within an object is found', () {
      expect(read('{"code":0,"data":{"items":[{"a":1}],"tags":["x"],"none":[]}}')!.path, 'data.items');
      expect(read('{"a b":[{"a":1}]}')!.path, '["a b"]');
      for (final none in [
        '{"a":[{"x":1}],"b":[{"x":1}]}',
        '[]', '{}', '[{}]', '[1,2]', '"[{}]"', '7', '{"a":{"b":1}}', '[[{"a":1}]]', //
      ]) {
        expect(read(none), isNull, reason: none);
      }
      expect(JsonTable.read(''), isNull);
    });

    test('deep nesting is no trouble', () {
      const deep = 500;
      final t = read('[{"a":${'[' * deep}${']' * deep},"b":1}]')!;
      expect(cells(t).single, ['[1]', '1']);
      expect(read('${'{"a":' * deep}[{"x":1}]${'}' * deep}'), isNull);
    });

    test('fields that no two elements share make no table', () {
      expect(
        read(
          jsonEncode([
            for (var i = 0; i < 5000; i++) {'id$i': i},
          ]),
        ),
        isNull,
      );
    });

    test('50,000 rows', () {
      final json = indentJson(many(50000, 40))!, watch = Stopwatch()..start();
      final t = JsonTable.read(json)!;
      final reading = watch.elapsedMilliseconds;
      final order = t.sorted(2, down: true);
      final sorting = watch.elapsedMilliseconds - reading;
      final csv = t.csv(order);
      debugPrint('read $reading ms, sorted $sorting ms, csv ${watch.elapsedMilliseconds - reading - sorting} ms');
      expect((t.length, t.columns.length, order.first), (50000, 40, 49999));
      expect('\r\n'.allMatches(csv), hasLength(50001));
      expect(reading, lessThan(5000));
    });
  });

  group('sorting', () {
    List<String?> by(String json, {bool down = false}) {
      final t = read(json)!;
      return [
        for (final row in t.sorted(0, down: down))
          if (t.cell(row, 0) case final cell?) t.shown(cell) else null,
      ];
    }

    test('numbers by value, texts otherwise, and nothing last', () {
      const json = '[{"a":"b"},{"a":null},{"a":10},{},{"a":9},{"a":"A"},{"a":-1.5},{"a":[1]},{"a":true},{"a":1e1}]';
      expect(by(json), ['-1.5', '9', '10', '1e1', 'A', 'b', 'true', '[1]', 'null', null]);
      expect(by(json, down: true), ['[1]', 'true', 'b', 'A', '10', '1e1', '9', '-1.5', 'null', null]);
    });

    test('numbers that a double cannot hold', () {
      expect(by('[{"a":12345678901234567892},{"a":12345678901234567891},{"a":1e999},{"a":1e998}]'), [
        '12345678901234567891', '12345678901234567892', '1e998', '1e999', //
      ]);
      expect(compareNumbers('-12345678901234567892', '-12345678901234567891'), isNegative);
      expect(compareNumbers('1.50', '15e-1'), 0);
      expect(compareNumbers('-0', '0.0e5'), 0);
      expect(compareNumbers('1e99999999999999999999', '2'), isPositive);
      expect(compareNumbers('1e-99999999999999999999', '2'), isNegative);
    });
  });

  test('CSV', () {
    final t = read(
      r'[{"a,b":"x \"y\"","n":-1.50,"v":{"k": [1, "a b"]}},{"n":null,"v":""},{"a,b":"two\nlines","v":"plain"}]',
    )!;
    expect(
      t.csv(),
      '"a,b",n,v\r\n'
      '"x ""y""",-1.50,"{""k"":[1,""a b""]}"\r\n'
      ',null,""\r\n'
      '"two\nlines",,plain\r\n',
    );
    expect(t.csv(t.sorted(0)).split('\r\n')[1], startsWith('"two'));
    expect(read('[{"a":1},{}]')!.csv(), 'a\r\n1\r\n""\r\n');
  });

  test('no value becomes a formula in a spreadsheet', () {
    for (final (value, field) in [
      ('=1+1', "'=1+1"), ('+49 30', "'+49 30"), ('-1+1', "'-1+1"), ('@SUM(A1)', "'@SUM(A1)"), ('\t=1', "'\t=1"), //
      ('\r=1', '"\'\r=1"'), ('=A1,B1', '"\'=A1,B1"'), ('＝1', "'＝1"), ('-12.5', '-12.5'), ('a=b', 'a=b'),
    ]) {
      final t = read(
        jsonEncode([
          {value: value},
        ]),
      )!;
      expect(t.csv(), '$field\r\n$field\r\n');
    }
  });

  group('view', () {
    final wrap = ValueNotifier(true), copied = <String>[];

    Future<void> show(WidgetTester tester, String json, {String url = '', bool table = true}) async {
      copied.clear();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 400);
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final bytes = utf8.encode(json);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BodyView(
              info: BodyInfo(size: bytes.length, stored: bytes.length),
              data: BodyData(bytes, ''),
              header: '',
              url: url,
              running: false,
              wrap: wrap,
            ),
          ),
        ),
      );
      if (!table) return;
      await tester.tap(find.text('Table'));
      await tester.pumpAndSettle();
    }

    Future<void> choose(WidgetTester tester, String text, String item) async {
      await tester.tap(find.text(text), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    /// The texts of a column from top to bottom.
    List<String> column(WidgetTester tester, Pattern like) {
      final found = find.textContaining(like).evaluate().toList();
      double top(Element e) => (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy;
      found.sort((a, b) => top(a).compareTo(top(b)));
      return [for (final e in found) (e.widget as Text).data!];
    }

    testWidgets('the menu opens at the pointer', (tester) async {
      await show(tester, '[{"name":"Ada","n":1},{"name":"Bob","n":2}]');
      final at = tester.getTopLeft(find.text('Bob')) + const Offset(10, 8);
      await tester.tapAt(at, buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(MenuItemButton).first).dy, inInclusiveRange(at.dy, at.dy + 10));
    });

    testWidgets('is offered only for a list of objects', (tester) async {
      for (final json in ['{"a":1}', '[1,2]', '[]', 'text', '{"a":[{"x":1}],"b":[{"x":1}]}']) {
        await tester.pumpWidget(const SizedBox());
        await show(tester, json, table: false);
        expect(find.text('Table'), findsNothing, reason: json);
      }
    });

    testWidgets('builds only the cells in sight', (tester) async {
      // Below the size that is read aside.
      final json = jsonEncode([
        for (var row = 0; row < 150; row++) {for (var i = 0; i < 40; i++) 'c$i': '$i/$row'},
      ]);
      await show(tester, json);
      int built() => find.textContaining('/').evaluate().length;
      expect(built(), inInclusiveRange(50, 400));
      expect(find.text('0/0'), findsOneWidget);
      expect(find.text('39/0'), findsNothing);
      await tester.tap(find.text('0/0'));
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      for (var i = 0; i < 39; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pumpAndSettle();
      expect(find.text('39/149').hitTestable(), findsOneWidget);
      expect(find.text('c39').hitTestable(), findsOneWidget, reason: 'the names stay in place');
      expect(find.text('150').hitTestable(), findsOneWidget);
      expect(find.text('c0'), findsNothing);
      expect(built(), inInclusiveRange(50, 400));
      // More room: the names stay above their columns.
      tester.view.physicalSize = const Size(1400, 700);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('c39')).dx, tester.getTopLeft(find.text('39/149')).dx);
      await choose(tester, '39/149', 'Copy value');
      expect(copied, ['39/149']);
      // Another table starts at its first cell.
      await tester.tap(find.byTooltip('Show part of it by path'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '[*]');
      await tester.pump();
      expect(find.text('0/0').hitTestable(), findsOneWidget);
      expect(find.text('c0').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a click on a name sorts, the third one goes back', (tester) async {
      await show(tester, '[{"size":9},{"size":10},{"size":-1}]');
      final numbers = RegExp(r'^(9|10|-1)$');
      expect(column(tester, numbers), ['9', '10', '-1']);
      for (final order in [
        ['-1', '9', '10'],
        ['10', '9', '-1'],
        ['9', '10', '-1'],
      ]) {
        await tester.tap(find.text('size'));
        await tester.pumpAndSettle();
        expect(column(tester, numbers), order);
      }
    });

    testWidgets('copies a value, a row and all of it', (tester) async {
      await show(tester, '{"data":{"items":[{"name":"Ada","n":{"k":1}},{"name":"Bob"}]}}');
      expect(find.text('data.items'), findsOneWidget);
      await choose(tester, 'Ada', 'Copy value');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await choose(tester, '{1}', 'Copy value');
      await choose(tester, 'Bob', 'Copy row as JSON');
      const csv = 'name,n\r\nAda,"{""k"":1}"\r\nBob,\r\n';
      await choose(tester, 'Bob', 'Copy table as CSV');
      await tester.tap(find.byType(CopyButton));
      await tester.pumpAndSettle();
      expect(copied, ['Ada', 'Ada', '{\n  "k": 1\n}', '{\n  "name": "Bob"\n}', csv, csv]);
      await tester.pump(const Duration(seconds: 1));
      await choose(tester, 'Bob', 'Show in formatted view');
      expect(find.textContaining('"name": "Bob"', findRichText: true).hitTestable(), findsOneWidget);
    });

    testWidgets('follows the path, and is back when the path is one', (tester) async {
      await show(tester, '{"a":[{"x":"one"}],"b":{"c":[{"x":"two"}]}}', url: 'https://t.test/x', table: false);
      expect(find.text('Table'), findsNothing);
      await tester.tap(find.byTooltip('Show part of it by path'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'b');
      await tester.pump();
      await tester.tap(find.text('Table'));
      await tester.pumpAndSettle();
      expect(find.text('two'), findsOneWidget);
      expect(find.text('b.c'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'a[0]');
      await tester.pump();
      expect(find.text('Table'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'a');
      await tester.pumpAndSettle();
      expect(find.text('one'), findsOneWidget);
      await tester.tap(find.byTooltip('Show all'));
      await tester.pumpAndSettle();
    });

    testWidgets('columns can be made wider', (tester) async {
      await show(tester, '[{"a":"one","b":"two"}]');
      final before = tester.getTopLeft(find.text('two')).dx, edge = tester.getTopLeft(find.text('b')).dx;
      await tester.dragFrom(Offset(edge - 12, tester.getCenter(find.text('b')).dy), const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('two')).dx, greaterThan(before + 50));
      expect(tester.getTopLeft(find.text('b')).dx, tester.getTopLeft(find.text('two')).dx);
      expect(find.byIcon(CupertinoIcons.arrow_up), findsNothing);
    });

    testWidgets('a long list is read and sorted aside', (tester) async {
      await tester.runAsync(() async {
        Future<void> until(Finder what) async {
          for (var i = 0; i < 500 && what.evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          expect(what, findsOneWidget);
        }

        await show(tester, many(20000, 6), table: false);
        await until(find.text('Table'));
        await tester.tap(find.text('Table'));
        await tester.pump();
        await until(find.text('c1'));
        await tester.tap(find.text('c2'));
        await tester.pump();
        await tester.tap(find.text('c2'));
        await until(find.text('20000'));
      });
    });
  });
}
