import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/client.dart';
import 'package:tapira/engine/models.dart';
import 'package:tapira/engine/prefs.dart';
import 'package:tapira/l10n/app_localizations.dart';
import 'package:tapira/ui/compare.dart';
import 'package:tapira/ui/palette.dart';

import 'fakes.dart' show tip;

Side side(int id, String url, String response, {String headers = '', String request = ''}) => Side(
  Detail.fromJson({
    'id': id,
    'kind': 'http',
    'method': 'POST',
    'url': url,
    'proto': 'HTTP/1.1',
    'client': '',
    'start': '2026-12-23T12:55:56.542+08:00',
    'status': 200,
    'req_header': 'Content-Type: application/json\r\n',
    'resp_header': 'Content-Type: application/json\r\n$headers',
    'error': '',
    'done': true,
    'first_byte_us': 1,
    'duration_us': 1,
    'req': {'size': request.length, 'stored': request.length},
    'resp': {'size': response.length, 'stored': response.length},
  }),
  BodyData(utf8.encode(request), ''),
  BodyData(utf8.encode(response), ''),
);

Future<void> open(WidgetTester tester, Prefs prefs, Side a, Side b, [Locale locale = const Locale('en')]) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(onPressed: () => showCompare(context, prefs, a, b), child: const Text('go')),
      ),
    ),
  );
  await tester.runAsync(() async {
    await tester.tap(find.text('go'));
    for (var i = 0; i < 200 && find.byType(Dialog).evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
}

final before = side(
  1,
  'https://a.test/x?b=2&a=1',
  '{"at": 1, "items": [{"id": 1, "n": "a"}, {"id": 2, "n": "b"}]}',
  headers: 'Date: Mon\r\nX-A: 1\r\n',
  request: '{"q": 1, "r": 2}',
);
final after = side(
  2,
  'https://a.test/x?a=1&b=3',
  '{"items": [{"id": 9, "n": "z"}, {"id": 1, "n": "a"}, {"n": "B", "id": 2}], "at": 2}',
  headers: 'x-a: 1\r\nDate: Tue\r\n',
  request: '{"r": 2, "q": 1}',
);

void main() {
  testWidgets('only what means something else is listed', (tester) async {
    final prefs = Prefs('/none/ui.json');
    await open(tester, prefs, before, after);
    expect(find.text('Response (3)'), findsOneWidget);
    expect(find.text('Response headers (1)'), findsOneWidget);
    expect(find.text('Request (1)'), findsOneWidget);
    expect(find.text('Request headers'), findsOneWidget);
    expect(find.text('items[id=2].n'), findsOneWidget);
    expect(find.text('Only on the right'), findsOneWidget);

    expect(
      tester.getTopRight(tip('Ignore at from now on')).dx,
      greaterThan(tester.getTopRight(find.byType(ListView)).dx - 10),
    );
    await tester.tap(tip('Ignore at from now on'));
    await tester.pumpAndSettle();
    expect(find.text('Response (2)'), findsOneWidget);
    expect(find.text('Ignored differences: 1'), findsOneWidget);
    await tester.tap(find.text('Request (1)'));
    await tester.pumpAndSettle();
    expect(find.text('?b'), findsOneWidget);
    await tester.tap(find.text('By line'));
    await tester.pumpAndSettle();
    expect(find.text('?b'), findsNothing);
    expect(find.text('Request (6)'), findsNothing);

    // The next comparison remembers.
    await open(tester, prefs, before, after);
    expect(find.text('Response (2)'), findsOneWidget);
    await tester.tap(find.text('Show again'));
    await tester.pumpAndSettle();
    expect(find.text('Response (3)'), findsOneWidget);
    expect(prefs.ignored, isEmpty);
    prefs.saveNow();
  });

  testWidgets('what is written differently can mean the same', (tester) async {
    final prefs = Prefs('/none/ui.json');
    await open(
      tester,
      prefs,
      side(1, 'https://a.test/', '{"a": 1, "b": 2}'),
      side(2, 'https://a.test/', '{"b": 2, "a": 1.0}'),
    );
    expect(find.textContaining('Both mean the same'), findsOneWidget);
    await open(tester, prefs, side(1, 'https://a.test/', 'one'), side(2, 'https://a.test/', '{"b": 2}'));
    expect(find.text('By meaning'), findsNothing, reason: 'there is only text to compare');
    expect(find.text('Response (3)'), findsOneWidget);
    await open(tester, prefs, side(1, 'https://a.test/', '{}'), side(2, 'https://a.test/', '{}'));
    expect(find.text('No difference'), findsOneWidget);
  });

  testWidgets('it fits into a small window in every language', (tester) async {
    addTearDown(tester.view.reset);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(960, 480);
    final prefs = Prefs('/none/ui.json')..ignored = {'response:at'};
    final long = side(3, 'https://a.test/${'x' * 300}', '{"${'k' * 300}": "${'v' * 9000}", "at": 7}');
    for (final locale in AppLocalizations.supportedLocales) {
      await open(tester, prefs, before, long, locale);
      expect(tester.takeException(), isNull);
    }
  });
}
