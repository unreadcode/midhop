import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/kept_messages.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/detail.dart';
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
    expect(messagesIn('===\r\none\r\n=== wait-for-server\r\ntwo\r'), const [
      KeptMessage('one'),
      KeptMessage('two', 'wait-for-server'),
    ]);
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

    Future<void> address(WidgetTester tester, String url) async {
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && (w.decoration?.hintText ?? '').endsWith('s://')),
        url,
      );
      await settle(tester);
    }

    Future<void> save(WidgetTester tester) => tap(tester, find.widgetWithText(TextButton, 'Save'));

    testWidgets('it stays a WebSocket when a variable takes the place of the server', (tester) async {
      file('http-client.env.json').writeAsStringSync(r'{"$shared": {"ws": "wss://a.test"}}');
      final s = await start(tester);
      await newRequest(tester, name: 'Live');
      await address(tester, 'wss://a.test/x');
      await tap(tester, find.textContaining('Saved messages', findRichText: true));
      await tap(tester, find.text('Add a message'));
      await tester.enterText(hinted('Message'), 'hello');
      await save(tester);
      await address(tester, '{{ws}}/chat');
      expect(sends, findsOneWidget);
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), '### Live\nWEBSOCKET {{ws}}/chat\n\n===\nhello\n');

      // But it can be something else, if one says so.
      await address(tester, 'https://a.test/');
      await tap(tester, tip('Method'));
      await tap(tester, find.widgetWithText(MenuItemButton, 'POST'));
      await address(tester, '{{ws}}/chat');
      expect(Drafts.of(s).current!.method, 'POST');
    });

    testWidgets('what belongs to the other kind of address outlasts a restart', (tester) async {
      const text =
          '### Live\nWEBSOCKET wss://a.test/\n\n=== wait-for-server\nhi\n\n'
          '### Post\nPOST https://a.test/\nContent-Type: application/json\n\n{"a": 1}\n';
      file('favorites.http').writeAsStringSync(text);
      for (final (name, there, back) in [
        ('Live', 'https://a.test/', 'wss://a.test/'),
        ('Post', 'wss://a.test/', 'https://a.test/'),
      ]) {
        await start(tester);
        await tap(tester, find.text(name).first);
        await address(tester, there);
        await tester.pump(const Duration(seconds: 1));
        final s = await start(tester);
        expect(Drafts.of(s).current!.changed, isTrue);
        await address(tester, back);
        expect(Drafts.of(s).current!.changed, isFalse, reason: name);
        Drafts.of(s).close(Drafts.of(s).current!);
        await tester.pump(const Duration(seconds: 1));
      }
    });

    testWidgets('a message that cannot be kept stays one', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nold\n');
      await start(tester);
      await tap(tester, find.text('Live'));
      await tester.enterText(hinted('Message'), 'a\n===\nb');
      await tester.pump(const Duration(seconds: 1));
      await start(tester);
      expect(sends, findsOneWidget);
      await save(tester);
      expect(find.textContaining('.http file cannot hold'), findsOneWidget);
    });

    testWidgets('a pasted command leaves the messages', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      await start(tester);
      await tap(tester, find.text('Live'));
      await address(tester, "curl 'wss://a.test/' -H 'A: new'");
      expect(find.textContaining('Saved messages 1', findRichText: true), findsOneWidget);
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), '### Live\nWEBSOCKET wss://a.test/\nA: new\n\n===\nhi\n');
    });

    testWidgets('a message is sent as it is in the field', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      await tester.enterText(hinted('Message').first, 'NICK x\n');
      await settle(tester);
      await tap(tester, sends);
      expect(s.fake.said, ['NICK x\n']);
    });

    testWidgets('a sent message is kept with its variables, not their values', (tester) async {
      file('http-client.private.env.json').writeAsStringSync(r'{"$shared": {"token": "s3cret"}}');
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      await tester.enterText(hinted('Message'), 'auth {{token}}');
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.said, ['auth s3cret']);
      await tester.enterText(hinted('Message'), 'auth s3cret'); // as from the list
      await settle(tester);
      await tap(tester, icon(CupertinoIcons.bookmark));
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), contains('auth {{token}}'));
    });

    testWidgets('what is being written outlasts the connection', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      await tester.enterText(hinted('Message'), 'long text');
      await tap(tester, find.textContaining('Response headers', findRichText: true).last);
      await tap(tester, find.descendant(of: page, matching: find.text('Messages')));
      expect(find.text('long text'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      s.changed(); // as the engine says
      s.fake.nextSocket++;
      await settle(tester);
      await connect(tester);
      expect(find.text('long text'), findsOneWidget);

      // With an address of the other kind, there is no place to keep one.
      await address(tester, 'https://a.test/');
      expect(icon(CupertinoIcons.bookmark), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('one that is still to open can be given up, and is not opened twice', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      s.fake.stall = true;
      await tap(tester, find.text('Live'));
      await connect(tester);
      expect(find.widgetWithText(FilledButton, 'Connect'), findsNothing);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      expect(s.fake.opening, isNull);
      s.changed();
      await settle(tester);
      await connect(tester);
      expect(s.fake.opening, isNotNull);
      Drafts.of(s).close(Drafts.of(s).current!);
      await settle(tester);
      expect(s.fake.opening, isNull);
    });

    testWidgets('another engine has no connection of the one before', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      s.other = FakeClient()..forgot = true;
      s.changed();
      await settle(tester);
      expect(find.widgetWithText(OutlinedButton, 'Disconnect'), findsNothing);
      await connect(tester);
      expect(s.other!.sent, hasLength(1));
    });

    testWidgets('a connection of another tab stays with it, though it has the same number', (tester) async {
      file('favorites.http').writeAsStringSync('### A\nWEBSOCKET wss://a.test/\n\n### B\nWEBSOCKET wss://b.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('A'));
      await connect(tester);
      final a = Drafts.of(s).current!;
      s.other = FakeClient();
      s.changed();
      await settle(tester);
      expect(find.descendant(of: page, matching: find.widgetWithText(FilledButton, 'Send')), findsNothing);
      await tap(tester, find.text('B').first);
      await connect(tester);
      Drafts.of(s).open(a);
      s.changed();
      await settle(tester);
      expect(find.widgetWithText(OutlinedButton, 'Disconnect'), findsNothing);
      Drafts.of(s).close(a);
      await settle(tester);
      expect(s.other!.socket, isNotNull);
    });

    testWidgets('closing a tab leaves the answers of the others', (tester) async {
      file('favorites.http').writeAsStringSync('### A\nGET https://a.test/\n\n### B\nGET https://b.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('A'));
      final a = Drafts.of(s).current!;
      await tap(tester, find.text('B').first);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(find.byType(DetailPane), findsOneWidget);
      Drafts.of(s).close(a);
      await settle(tester);
      expect(find.byType(DetailPane), findsOneWidget);
    });

    testWidgets('one whose server is not reached yet can be given up', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      s.fake.slow = Completer<void>().future;
      await connect(tester);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Disconnect'));
      expect(s.fake.sent, isEmpty);
      expect(find.textContaining('engine'), findsNothing);
      s.fake.slow = null;
      await connect(tester);
      expect(s.fake.socket, isNotNull);
    });

    testWidgets('a request that was a WebSocket for a while is itself again', (tester) async {
      const text = '### Post\nPOST https://a.test/x\nContent-Type: application/json\n\n{"a": 1}\n';
      file('favorites.http').writeAsStringSync(text);
      await start(tester);
      await tap(tester, find.text('Post').first);
      await address(tester, 'wss://a.test/x');
      await address(tester, 'https://a.test/x');
      await address(tester, '{{host}}/x');
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), text.replaceFirst('https://a.test', '{{host}}'));
    });

    testWidgets('a message with the line ends of Windows can be kept', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      await start(tester);
      await tap(tester, find.text('Live'));
      tester.widget<TextField>(hinted('Message')).controller!.text = '{\r\n  "a": 1\r\n}';
      await settle(tester);
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), endsWith('\n===\n{\n  "a": 1\n}\n'));
    });

    testWidgets('the body of a pasted command is a message', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      await start(tester);
      await tap(tester, find.text('Live'));
      await address(tester, "curl 'wss://a.test/' -d 'hello'");
      expect(find.text('hello'), findsOneWidget);
      await save(tester);
      expect(file('favorites.http').readAsStringSync(), endsWith('\n===\nhi\n===\nhello\n'));
    });

    testWidgets('variables of the group count in a tab from before a restart', (tester) async {
      file('Shop.http').writeAsStringSync('@room = 7\n');
      await start(tester);
      await tap(tester, tip('New request').first);
      await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Shop')));
      await newRequest(tester, name: 'Live', socket: true, asked: true);
      await address(tester, 'wss://a.test/');
      await tester.pump(const Duration(seconds: 1));
      final s = await start(tester);
      await connect(tester);
      await tester.enterText(hinted('Message'), 'join {{room}}');
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.said, ['join 7']);
    });

    testWidgets('a GET at a WebSocket address is not changed by a look', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nGET wss://a.test/\n');
      final s = await start(tester);
      await tap(tester, find.text('Live'));
      expect((Drafts.of(s).current!.method, Drafts.of(s).current!.changed), ('WS', false));
    });

    testWidgets('there is room for messages in the smallest window', (tester) async {
      file('favorites.http').writeAsStringSync('### Live\nWEBSOCKET wss://a.test/\n\n===\nhi\n');
      await start(tester);
      tester.view.physicalSize = const Size(960, 480);
      await settle(tester);
      await tap(tester, find.text('Live'));
      await connect(tester);
      await tester.enterText(hinted('Message').last, 'a\nb\nc\nd\ne\nf');
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      await tap(tester, find.textContaining('message 199', findRichText: true).last);
      expect(tester.takeException(), isNull);
      await tap(tester, find.textContaining('message 198', findRichText: true).last);
      expect(tester.takeException(), isNull);
    });
  });
}
