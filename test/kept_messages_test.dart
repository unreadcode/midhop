import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/kept_messages.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/drafts.dart';

import 'fakes.dart';

void main() {
  test('messages are read the way the JetBrains editors write them', () {
    expect(messagesIn('===\n{\n  "a": 1\n}\n\n=== wait-for-server\nhi \n===\n\n===\n  x'), const [
      KeptMessage('{\n  "a": 1\n}'),
      KeptMessage('hi ', 'wait-for-server'),
      KeptMessage('  x'),
    ]);
    expect(messagesIn('first\n===\nsecond'), const [KeptMessage('first'), KeptMessage('second')]);
    expect(messagesIn('===\n====\n===x'), const [KeptMessage('====\n===x')]);
    expect(messagesIn(''), isEmpty);
    expect(messagesIn(' \n\n'), isEmpty);
  });

  test('what is written is read as the same', () {
    const all = [
      KeptMessage('a\n\nb'),
      KeptMessage('', 'wait-for-server=2'),
      KeptMessage(' c ', 'x'),
      KeptMessage('d'),
    ];
    expect(messagesIn(bodyOfMessages(all)), all);
    final text = HttpFile.parse('').add(Saved(method: 'WEBSOCKET', url: 'wss://a.test/', body: bodyOfMessages(all)));
    expect(messagesIn(HttpFile.parse(text).requests.single.body), all);
  });

  group('page', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
    tearDown(() => home.deleteSync(recursive: true));
    File file(String name) => File('${home.path}/$name');
    final page = find.byType(ComposePage);
    Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
    Finder icon(IconData i) => find.descendant(of: page, matching: find.widgetWithIcon(IconButton, i));
    final sends = icon(CupertinoIcons.paperplane);
    bool on(WidgetTester tester, Finder f) => tester.widget<IconButton>(f).onPressed != null;

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> tap(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      await settle(tester);
    }

    Future<FakeSession> start(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      final s = FakeSession([record(1, 200)], home: home.path);
      addTearDown(s.prefs.saveNow);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tap(tester, tip('API requests'));
      return s;
    }

    Future<void> connect(WidgetTester tester) => tap(tester, find.widgetWithText(FilledButton, 'Connect'));

    testWidgets('one click sends a message that is kept, with its variables', (tester) async {
      file('http-client.env.json').writeAsStringSync(r'{"$shared": {"room": "7"}}');
      const text =
          '### Live\nWEBSOCKET wss://a.test/\n\n===\n{"join": {{room}}, "as": "{{who}}"}\n\n=== wait-for-server\nbye\n';
      file('favorites.http').writeAsStringSync(text);
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      expect(find.text('Saved messages 2', findRichText: true), findsOneWidget);
      expect(sends, findsNWidgets(2), reason: 'they are what one opens it for');
      expect(on(tester, sends.first), isFalse);
      expect(tip('Not saved'), findsNothing);

      await connect(tester);
      expect(s.fake.sent.single['body'], '', reason: 'they are not sent by themselves');
      expect(s.fake.said, isEmpty);
      await tap(tester, sends.first);
      await tap(tester, sends.last);
      expect(s.fake.said, ['{"join": 7, "as": "{{who}}"}', 'bye']);

      s.fake.socket = null;
      await tap(tester, sends.last);
      expect(find.text('not open'), findsOneWidget);
      expect(file('favorites.http').readAsStringSync(), text);
    });

    testWidgets('what was typed can be kept', (tester) async {
      file('http-client.env.json').writeAsStringSync(r'{"$shared": {"room": "7"}}');
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      final keep = icon(CupertinoIcons.bookmark);
      expect(on(tester, keep), isFalse);
      await tester.enterText(hinted('Message').last, 'join {{room}}');
      await settle(tester);
      await tap(tester, keep);
      await tap(tester, keep);
      expect(sends, findsOneWidget, reason: 'once is enough');
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.said, ['join 7']);
      expect(tip('Not saved'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Save'));
      expect(file('favorites.http').readAsStringSync(), '### Live\nWEBSOCKET wss://a.test/\n\n===\njoin {{room}}\n');

      // It is there after a restart as well, and before it is kept.
      await tap(tester, find.text('Add a message'));
      expect(tip('Not saved'), findsNothing, reason: 'an empty one is none');
      await tester.enterText(hinted('Message').at(1), 'two');
      await tester.pump(const Duration(seconds: 1));
      await start(tester);
      expect(sends, findsNWidgets(2));
      expect(find.text('two'), findsOneWidget);
      await tap(tester, tip('Remove').first);
      await tap(tester, find.widgetWithText(TextButton, 'Save'));
      expect(file('favorites.http').readAsStringSync(), '### Live\nWEBSOCKET wss://a.test/\n\n===\ntwo\n');
    });

    testWidgets('one that the file would read as two is not kept', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      await start(tester);
      await tap(tester, find.text('Live'));
      await tap(tester, find.textContaining('Saved messages', findRichText: true));
      await tap(tester, find.text('Add a message'));
      await tester.enterText(hinted('Message'), 'a\n===\nb');
      await settle(tester);
      await tap(tester, find.widgetWithText(TextButton, 'Save'));
      expect(find.textContaining('.http file cannot hold'), findsOneWidget);
      expect(file('favorites.http').readAsStringSync(), isNot(contains('===')));
    });

    testWidgets('an address of the other kind has a body of its own', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await tester.enterText(hinted('wss://'), 'https://a.test/');
      await settle(tester);
      expect(sends, findsNothing);
      await tap(tester, find.descendant(of: page, matching: find.widgetWithText(FilledButton, 'Send')));
      expect((s.fake.sent.single['method'], s.fake.sent.single['body']), ('GET', ''));
      await tester.enterText(hinted('https://'), 'wss://a.test/');
      await settle(tester);
      expect(Drafts.of(s).current!.changed, isFalse);
    });
  });
}
