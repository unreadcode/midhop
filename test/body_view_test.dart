import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/prefs.dart';
import 'package:midhop/engine/proto_schema.dart';
import 'package:midhop/engine/protos.dart';
import 'package:midhop/l10n/app_localizations.dart';
import 'package:midhop/ui/body_view.dart';
import 'package:midhop/ui/copy_button.dart';
import 'package:midhop/ui/palette.dart';

final wrap = ValueNotifier(true);

Future<void> show(WidgetTester tester, String text) => showBytes(tester, utf8.encode(text));

Future<void> showBytes(
  WidgetTester tester,
  Uint8List bytes, {
  String header = '',
  Protos? protos,
  String url = '',
  VoidCallback? onProtos,
  bool response = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: BodyView(
          info: BodyInfo(size: bytes.length, stored: bytes.length),
          data: BodyData(bytes, ''),
          header: header,
          protos: protos,
          url: url,
          onProtos: onProtos,
          response: response,
          running: false,
          wrap: wrap,
        ),
      ),
    ),
  );
}

void main() {
  Finder line(String text) => find.textContaining(text, findRichText: true);

  testWidgets('objects fold and unfold', (tester) async {
    await show(tester, '{"a":{"inner":1},"b":2}');
    await tester.tap(find.byIcon(CupertinoIcons.chevron_down).at(1));
    await tester.pump();
    expect(line('inner'), findsNothing);
    expect(line('"a": { … },'), findsOneWidget);
    expect(line('"b"'), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.chevron_right));
    await tester.pump();
    expect(line('inner'), findsOneWidget);
  });

  testWidgets('a GraphQL request shows its query first', (tester) async {
    final body = utf8.encode(r'{"query":"query A($id: ID!){user(id:$id){name}}","variables":{"id":"7"}}');
    await showBytes(tester, body, response: false);
    expect(line(r'query A($id: ID!) {'), findsOneWidget);
    expect(line('    name'), findsOneWidget);
    expect(line('"id": "7"'), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.chevron_down).at(1));
    await tester.pump();
    expect(line('    name'), findsNothing);
    await tester.tap(find.text('Formatted'));
    await tester.pumpAndSettle();
    expect(line('"variables": {'), findsOneWidget);
    // What came back is not a query, even if it holds one.
    await tester.pumpWidget(const SizedBox());
    await showBytes(tester, body);
    expect(find.text('GraphQL'), findsNothing);
  });

  testWidgets('a GraphQL upload shows its query, whatever is in the files', (tester) async {
    const header = 'POST / HTTP/1.1\nContent-Type: multipart/form-data; boundary=b\n';
    List<int> part(String name, List<int> body) => [
      ...utf8.encode('--b\r\nContent-Disposition: form-data; name="$name"\r\n\r\n'),
      ...body,
      ...utf8.encode('\r\n'),
    ];
    for (final file in [
      utf8.encode('text'),
      [0, 1, 2, 3],
    ]) {
      await tester.pumpWidget(const SizedBox());
      final body = Uint8List.fromList([
        ...part('operations', utf8.encode(r'{"query":"mutation Add($f: Upload!){add(f:$f)}","variables":{"f":null}}')),
        ...part('map', utf8.encode('{"0":["variables.f"]}')),
        ...part('0"; filename="a.png', file),
        ...utf8.encode('--b--\r\n'),
      ]);
      await showBytes(tester, body, header: header, response: false);
      expect(line(r'mutation Add($f: Upload!) {'), findsOneWidget);
      expect(line('"f": "<a.png, 4 B>"'), findsOneWidget);
      expect(find.text('Text'), file.first == 0 ? findsNothing : findsOneWidget);
      await tester.tap(find.text('Formatted'));
      await tester.pumpAndSettle();
      expect(find.text('operations'), findsOneWidget);
    }
  });

  testWidgets('a page is laid out, and can be read as it was sent', (tester) async {
    const page = '<div><p>One</p><script>if(a){b()}</script></div>';
    await showBytes(tester, utf8.encode(page), header: 'HTTP/1.1 200 OK\nContent-Type: text/html; charset=utf-8\n');
    expect(line('    if (a) {'), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.chevron_down).at(1));
    await tester.pump();
    expect(line('    if (a) {'), findsNothing);
    expect(line('  <script> … </script>'), findsOneWidget);
    await tester.tap(find.text('Text'));
    await tester.pumpAndSettle();
    expect(line(page), findsOneWidget);
  });

  testWidgets('a path shows a part of the JSON', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final body = utf8.encode('{"a":[{"n":"x"},{"n":"y","m":{"k":"v"}}],"z":0}');
    await showBytes(tester, body, url: 'https://a.test/list?page=1');
    await tester.tap(find.byTooltip('Show part of it by path'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'a[*].n');
    await tester.pump();
    expect(line('"x"'), findsOneWidget);
    expect(line('"z"'), findsNothing);
    expect(find.text('2 values'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'a[');
    await tester.pump();
    expect(find.text('Not a path'), findsOneWidget);
    expect(line('"z"'), findsOneWidget, reason: 'all of it stays in sight');

    // The next answer of that address shows the same part.
    await tester.enterText(find.byType(TextField), 'a[1]');
    await tester.pumpWidget(const SizedBox());
    await showBytes(tester, body, url: 'https://a.test/list?page=2');
    expect(line('"x"'), findsNothing);
    expect(line('"y"'), findsOneWidget);

    Future<void> choose(String text, String item) async {
      await tester.tap(line(text), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    await choose('"k"', 'Copy value');
    await choose('"k"', 'Copy path');
    expect(copied, ['v', 'a[1].m.k']);
    await choose('"m"', 'Show only this');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'a[1].m');
    expect(line('"y"'), findsNothing);
    await tester.tap(find.byTooltip('Show all'));
    await tester.pumpAndSettle();
    expect(line('"z"'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('messages of gRPC show their fields, and the bytes stay at hand', (tester) async {
    const header = 'HTTP/2.0 200\ncontent-type: application/grpc\n';
    await showBytes(tester, Uint8List.fromList([0, 0, 0, 0, 4, 0x12, 2, 104, 105]), header: header);
    expect(line('"2": "hi"'), findsOneWidget);
    expect(find.text('Text'), findsNothing);
    await tester.tap(find.text('Hex'));
    await tester.pumpAndSettle();
    expect(line('"2"'), findsNothing);
    expect(find.text('0000'), findsOneWidget);
    // Not what the type says: only the bytes.
    await showBytes(tester, Uint8List.fromList([9, 0, 0, 0, 1, 255]), header: header);
    await tester.pumpAndSettle();
    expect(find.text('Formatted'), findsNothing);
    expect(find.text('0000'), findsOneWidget);
  });

  final definitions = ProtoSchema.parse({
    'a.proto': '''
      package shop.v1;
      message Order { int32 id = 1; string note = 2; }
      message Item { int32 count = 1; string name = 2; string size = 3; }
      service Orders { rpc Get(Item) returns (Order); }''',
  });
  final frame = Uint8List.fromList([0, 0, 0, 0, 6, 8, 1, 0x12, 2, 104, 105]);
  const grpc = 'HTTP/2.0 200\ncontent-type: application/grpc\n';

  testWidgets('the address of a call names the fields as soon as the files are read', (tester) async {
    final prefs = Prefs('/none/ui.json'), protos = Protos(prefs);
    var asked = 0;
    await showBytes(
      tester,
      frame,
      header: grpc,
      protos: protos,
      url: 'https://a.test/shop.v1.Orders/Get',
      onProtos: () => asked++,
    );
    expect(line('"2": "hi"'), findsOneWidget);
    await tester.tap(find.byTooltip('Show field names from .proto files'));
    expect(asked, 1);
    protos.show(definitions);
    await tester.pumpAndSettle();
    expect(line('"note": "hi"'), findsOneWidget);
    expect(find.byTooltip('Show field names from .proto files'), findsNothing);
    // The tools stay at the edge, and fit into the narrowest panel.
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final width in [290.0, 900.0]) {
      tester.view.physicalSize = Size(width, 400);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$width');
      expect(tester.getTopRight(find.byType(CopyButton)).dx, greaterThan(width - 10));
    }
    // The numbers stay within reach.
    await tester.tap(find.text('Order'));
    await tester.pumpAndSettle();
    expect(find.text('Item'), findsNothing);
    await tester.tap(find.text('Field numbers'));
    await tester.pumpAndSettle();
    expect(line('"2": "hi"'), findsOneWidget);
    prefs.saveNow();
  });

  testWidgets('without a known call one chooses from the messages that fit, once for an address', (tester) async {
    final prefs = Prefs('/none/ui.json'), protos = Protos(prefs)..show(definitions);
    final body = Uint8List.sublistView(frame, 5);
    const header = 'content-type: application/x-protobuf\n';
    await showBytes(tester, body, header: header, protos: protos, url: 'https://a.test/x?n=1');
    expect(line('"2": "hi"'), findsOneWidget);
    await tester.tap(find.text('Field numbers'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Item'));
    await tester.pumpAndSettle();
    expect(line('"name": "hi"'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await showBytes(tester, body, header: header, protos: protos, url: 'https://a.test/x?n=2');
    expect(line('"name": "hi"'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await showBytes(tester, body, header: header, protos: protos, url: 'https://a.test/y');
    expect(line('"2": "hi"'), findsOneWidget);
    prefs.saveNow();
  });

  testWidgets('lines of bytes are as long as there is room', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final (width, second) in [(290.0, '0004'), (700.0, '0010')]) {
      tester.view.physicalSize = Size(width, 400);
      await show(tester, '\u0000${'x' * 99}');
      await tester.pumpAndSettle();
      expect(find.text('0000'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.text(second), findsOneWidget, reason: '$width');
    }
  });

  testWidgets('long lines go on to the right without wrapping, and their number stays', (tester) async {
    addTearDown(() => wrap.value = true);
    await show(tester, '${'x' * 300} end\nshort');
    final tall = tester.getSize(line(' end')).height;
    await tester.tap(find.byTooltip('Wrap long lines'));
    await tester.pumpAndSettle();
    expect(wrap.value, isFalse);
    expect(tester.getSize(line(' end')).height, lessThan(tall));
    final number = tester.getTopLeft(find.text('1')), text = tester.getTopLeft(line(' end'));
    await tester.tap(find.byTooltip('Find in content'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'end');
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('1')).dx, moreOrLessEquals(number.dx, epsilon: .5));
    expect(tester.getTopLeft(line(' end')).dx, lessThan(text.dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a search goes to matches far away and into folded parts', (tester) async {
    await show(
      tester,
      jsonEncode({
        'items': [
          for (var i = 0; i < 3000; i++) {'id': i, 'name': i == 2500 || i == 2900 ? 'Needle $i' : 'hay'},
        ],
      }),
    );
    await tester.tap(find.byIcon(CupertinoIcons.chevron_down).at(1));
    await tester.pump();
    expect(line('"id": 0,'), findsNothing);
    await tester.tap(find.byTooltip('Find in content'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(line('Needle 2500').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(line('Needle 2900').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(line('Needle 2500').hitTestable(), findsOneWidget);
    // The list still scrolls back to its first line.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(line('"id": 2496,').hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nowhere');
    await tester.pump();
    expect(find.text('No match'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('a match in the last line of a folded part is shown', (tester) async {
    await show(tester, '{"a":[${List.filled(300, 1).join(',')}],"b":2}');
    await tester.tap(find.byIcon(CupertinoIcons.chevron_down).at(1));
    await tester.pump();
    await tester.tap(find.byTooltip('Find in content'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '],');
    await tester.pumpAndSettle();
    expect(line('"b"').hitTestable(), findsOneWidget);
  });

  testWidgets('a long body is read aside', (tester) async {
    await tester.runAsync(() async {
      await show(tester, jsonEncode([for (var i = 0; i < 30000; i++) 'value $i']));
      expect(line('value 1'), findsNothing);
      for (var i = 0; i < 300 && line('value 1').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    expect(line('"value 1"'), findsOneWidget);
  });
}
