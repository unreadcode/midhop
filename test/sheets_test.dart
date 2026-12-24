import 'dart:async';
import 'dart:convert';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/session.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/detail.dart';
import 'package:midhop/ui/record_list.dart';
import 'package:midhop/ui/settings.dart';
import 'package:midhop/ui/sheet.dart';

import 'fakes.dart';

void main() {
  const locales = [Locale('en'), Locale('zh'), Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')];
  const wide = Size(1280, 800);

  Future<FakeSession> open(WidgetTester tester, int id, [Locale locale = const Locale('en'), Size size = wide]) async {
    final s = FakeSession([for (var i = 1; i <= 5; i++) record(i, 200)]);
    await pump(tester, s, locale, Brightness.light, size);
    s.select(id, open: true);
    await tester.pumpAndSettle();
    return s;
  }

  Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);

  for (final locale in locales) {
    testWidgets('details and dialogs fit the smallest window in $locale', (tester) async {
      final s = await open(tester, 1, locale, const Size(960, 480));
      for (final id in [2, 3, 4, 5, 1]) {
        s.fake.asks = id == 2;
        s.select(id, open: true);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'record $id');
      }
      s.fake.kept = [Rule(name: 'a'), Rule(url: '*', kind: RuleKind.header)];
      for (final icon in [CupertinoIcons.slider_horizontal_3, CupertinoIcons.gear_alt]) {
        await tester.tap(find.byIcon(icon));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'dialog $icon');
        expect(find.byType(Dialog), findsOneWidget);
        Navigator.of(tester.element(find.byType(Dialog))).pop();
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byIcon(CupertinoIcons.chevron_left_slash_chevron_right));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a captured request is sent again as it was', (tester) async {
    final s = await open(tester, 2);
    await tester.tap(tip('Send again'));
    await tester.pumpAndSettle();
    expect(s.fake.sent.single, {
      'method': 'POST',
      'url': 'https://api.example.com/v1/items/2?with=a-rather-long-query-string',
      'headers': 'accept: */*\nauthorization: Bearer abc\ncontent-type: application/x-www-form-urlencoded',
      'body': '',
      'from': 2,
    });
    expect(s.selected, 1, reason: 'the new record is selected');
  });

  testWidgets('a request can be changed before it is sent', (tester) async {
    final s = await open(tester, 2);
    await tester.tap(tip('Edit and send again'));
    await tester.pumpAndSettle();
    await tester.enterText(hinted('https://'), 'https://api.example.com/refused');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(find.text('refused'), findsOneWidget, reason: 'the dialog stays open with the reason');
    await tester.enterText(hinted('https://'), 'https://api.example.com/x');
    await tester.tap(find.text('Edit as text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'name=Bob');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(
      (s.fake.sent.single['url'], s.fake.sent.single['body'], s.fake.sent.single['from']),
      ('https://api.example.com/x', 'name=Bob', 0),
    );
    final window = find.byType(ComposePage);
    expect(
      find.descendant(of: window, matching: find.byType(DetailPane)),
      findsOneWidget,
      reason: 'the answer is shown in the same window',
    );
    expect(find.descendant(of: window, matching: find.text('250 ms')), findsOneWidget);
    expect(s.selected, 2, reason: 'the main window stays as it is');
  });

  testWidgets('the parts of a request are edited in tables', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    await newRequest(tester);
    final url = hinted('https://');
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.enterText(url, 'https://a.test/p?x=1#t');
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ComposePage), matching: find.text('Query 1')), findsOneWidget);
    await tester.enterText(hinted('Name').last, 'q');
    await tester.enterText(hinted('Value').at(1), 'a b&c');
    await tester.pumpAndSettle();
    String address() => tester.widget<TextField>(url).controller!.text;
    expect(address(), 'https://a.test/p?x=1&q=a+b%26c#t');
    await tap(tip('Send this one').first);
    expect(address(), 'https://a.test/p?q=a+b%26c#t');
    await tester.enterText(url, 'https://a.test/p?q=2#t');
    await tester.pumpAndSettle();
    await tap(tip('Send this one').first);
    expect(address(), 'https://a.test/p?x=1&q=2#t', reason: 'what is off is not forgotten');

    await tap(find.text('Authorization'));
    await tap(tip('Authorization'));
    await tap(find.widgetWithText(MenuItemButton, 'Basic Auth'));
    await tester.enterText(hinted('User name'), 'Ada');
    await tester.enterText(hinted('Password'), 'x');
    await tester.pumpAndSettle();

    await tap(find.text('Body'));
    await tap(find.descendant(of: find.byType(ComposePage), matching: find.text('JSON')));
    await tester.enterText(find.byType(TextField).last, '{"a":1}');
    await tap(find.text('Format'));
    await tap(tip('Method'));
    await tap(find.widgetWithText(MenuItemButton, 'PUT'));
    expect(find.text('Headers 2'), findsOneWidget);
    await tap(find.text('Send'));
    expect(s.fake.sent.single, {
      'method': 'PUT',
      'url': 'https://a.test/p?x=1&q=2#t',
      'headers': 'Authorization: Basic QWRhOng=\nContent-Type: application/json',
      'body': '{\n  "a": 1\n}',
      'from': 0,
    });

    await tap(find.text('Form'));
    expect(find.text('Headers 2'), findsOneWidget, reason: 'the content type goes along');
    await tap(find.text('Headers 2'));
    await tap(find.text('Edit as text'));
    expect(find.text('Authorization: Basic QWRhOng=\nContent-Type: application/x-www-form-urlencoded'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'authorization: Bearer abc');
    await tester.pumpAndSettle();
    await tap(find.text('Authorization'));
    expect(find.text('abc'), findsOneWidget);
  });

  testWidgets('a WebSocket is opened, and messages are sent over it', (tester) async {
    final s = await open(tester, 4);
    await tester.tap(tip('Edit and connect again'));
    await tester.pumpAndSettle();
    expect(find.text('WebSocket'), findsWidgets);
    expect(find.text('Body'), findsNothing);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(s.fake.sent.single['url'], startsWith('wss://api.example.com/'));
    expect(s.fake.sent.single['from'], 0, reason: 'its messages are no body');
    await tester.enterText(hinted('Message'), 'hello');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(s.fake.said, ['hello']);
    expect(tester.widget<TextField>(hinted('Message')).controller!.text, isEmpty);
    await tester.tap(tip('Messages sent before'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, '{"index":2,"text":"message 2"}'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pumpAndSettle();
    expect(s.fake.said.last, contains('message 2'));
    await tester.tap(find.widgetWithText(OutlinedButton, 'Disconnect'));
    expect(s.fake.socket, isNull);
    await tester.pumpAndSettle();
  });

  testWidgets('a curl command fills the form', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return call.method == 'Clipboard.getData' ? {'text': "curl https://a.test/p -H 'X: 1' -d hello"} : null;
    });
    final s = await open(tester, 1);
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    await newRequest(tester);
    await tester.tap(find.text('Paste curl command'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(s.fake.sent.single, {
      'method': 'POST',
      'url': 'https://a.test/p',
      'headers': 'X: 1\nContent-Type: application/x-www-form-urlencoded',
      'body': 'hello',
      'from': 0,
    });
  });

  testWidgets('a rule starts from a captured request', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(find.textContaining('/v1/items/1?').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    for (final item in ['New rule', 'Answer from a file']) {
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }
    await tester.enterText(
      find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)).at(3),
      '/tmp/a.json',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final r = s.fake.kept.single;
    expect((r.url, r.method, r.file, r.on), ('https://api.example.com/v1/items/1', 'GET', '/tmp/a.json', true));
  });

  testWidgets('a request is copied as code, from the list and from the detail', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied.add((c.arguments as Map)['text'] as String);
      return null;
    });
    await open(tester, 1);
    await tester.tap(find.textContaining('/v1/items/1?').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    for (final item in ['Copy', 'Copy as code', 'Python (requests)']) {
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }
    expect(copied.single, allOf(startsWith('import requests'), contains("'authorization': 'Bearer abc'")));

    await tester.tap(tip('More'));
    await tester.pumpAndSettle();
    for (final item in ['Copy as code', 'Go']) {
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }
    expect(copied.last, startsWith('package main'));
  });

  testWidgets('tokens and cookies are explained', (tester) async {
    final s = FakeSession([for (var i = 1; i <= 5; i++) record(i, 200)]);
    String part(String text) => base64Url.encode(utf8.encode(text)).replaceAll('=', '');
    s.fake
      ..moreAsked =
          'x-token: ${part('{"alg":"HS256"}')}.${part('{"sub":"ada","exp":1}')}.c2ln\r\ncookie: Name=chocolate\r\n'
      ..moreAnswered = 'set-cookie: id=7; SameSite=None\r\n';
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 3000));
    s.select(1, open: true);
    await tester.pumpAndSettle();
    for (final text in [
      'Tokens and passwords',
      'x-token',
      'ada',
      'Had already expired when it was sent',
      'Cookies sent',
      'chocolate',
      'api.example.com/v1/items',
      'The browser is closed',
      'Many browsers refuse it: SameSite=None needs Secure',
    ]) {
      expect(find.text(text, skipOffstage: false), findsOneWidget, reason: text);
    }
  });

  testWidgets('without rules the window offers every kind, in even columns', (tester) async {
    await open(tester, 1);
    await tester.tap(tip('Rules'));
    await tester.pumpAndSettle();
    Rect tile(String text) => tester.getRect(find.ancestor(of: find.text(text), matching: find.byType(InkWell)).first);
    final file = tile('Answer from a file'), other = tile('Block');
    expect(other.left, file.left);
    expect(other.width, file.width);
    expect(other.top, greaterThan(file.bottom));
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(find.text('Answer from a file'), findsNothing);
    expect(find.text('Block'), findsOneWidget);
    expect(tip('Delete'), findsOneWidget);
    await tester.tap(tip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Answer from a file'), findsOneWidget);
  });

  testWidgets('a script is written in the rules', (tester) async {
    final s = await open(tester, 1);
    s.fake.kept = [Rule(name: 'js', kind: RuleKind.script, url: '*')];
    await tester.tap(tip('Rules'));
    await tester.pumpAndSettle();
    final editor = find.byWidgetPredicate((w) => w is TextField && (w.controller?.text.contains('onRequest') ?? false));
    expect(editor, findsOneWidget, reason: 'it starts with an example');
    await tester.enterText(editor, 'ab');
    final box = find.widgetWithText(TextField, 'ab');
    tester.widget<TextField>(box).controller!.selection = const TextSelection.collapsed(offset: 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.kept.single.script, 'a  b');
  });

  testWidgets('rules can be reordered and removed', (tester) async {
    final s = await open(tester, 1);
    s.fake.kept = [Rule(name: 'one'), Rule(name: 'two', kind: RuleKind.header), Rule(name: 'three')];
    await tester.tap(tip('Rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('two'));
    await tester.pumpAndSettle();
    await tester.tap(tip('Move up'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('three'));
    await tester.pumpAndSettle();
    await tester.tap(tip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect([for (final r in s.fake.kept) r.name], ['two', 'one']);
  });

  testWidgets('streams open with their messages', (tester) async {
    final s = await open(tester, 3);
    expect(find.textContaining('message 0'), findsOneWidget);
    await tester.tap(find.textContaining('message 1"'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('"index": 1', findRichText: true),
      findsOneWidget,
      reason: 'the chosen one is formatted',
    );
    await tester.ensureVisible(find.text('Response body'));
    await tester.tap(find.text('Response body'));
    s.select(4, open: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('message 0'), findsNothing, reason: 'the choice of the raw response is kept');
    await tester.tap(find.text('Messages'));
    await tester.pumpAndSettle();
    expect(find.textContaining('message 0'), findsOneWidget);
  });

  testWidgets('a host that refuses the certificate can be left alone', (tester) async {
    final s = await open(tester, 5);
    await tester.tap(find.text('Stop decrypting pinned.example.com'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.passthrough, ['bank.example.com', 'pinned.example.com']);
  });

  testWidgets('settings keep what was not changed', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Address').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'http://127.0.0.1:7890'), 'socks5://127.0.0.1:1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.upstream, 'socks5://127.0.0.1:1');
    expect(s.fake.settingsNow.passthrough, ['bank.example.com']);
  });

  testWidgets('requests can be kept when the app quits', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep requests'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.keepSession, isTrue);
    // Other ways to change the settings leave it alone.
    s.select(5, open: true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop decrypting pinned.example.com'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.passthrough, contains('pinned.example.com'));
    expect(s.fake.settingsNow.keepSession, isTrue);
  });

  testWidgets('saving settings keeps a host that was added meanwhile', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    passthroughAdded('late.example.com');
    passthroughAdded('bank.example.com');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.passthrough, ['bank.example.com', 'late.example.com']);
    passthroughAdded('after.example.com'); // nobody is there to be told
  });

  testWidgets('a host that asks for a client certificate can be given one', (tester) async {
    final s = await open(tester, 1);
    expect(find.text('Add a client certificate'), findsNothing);
    s.fake.asks = true;
    s.select(2, open: true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add a client certificate'));
    await tester.pumpAndSettle();
    Finder field(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Field)),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(field('Host, subdomains included')).controller!.text, 'api.example.com');
    await tester.enterText(field('Certificate file'), ' /tmp/ada.pem ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.toJson(), {
      'upstream': 'auto',
      'passthrough': ['bank.example.com'],
      'client_certs': [isA<ClientCert>()],
      'reverse': <Reverse>[],
      'keep_session': false,
    });
    final c = s.fake.settingsNow.clientCerts.single;
    expect((c.host, c.cert, c.key), ('api.example.com', '/tmp/ada.pem', ''));

    // Other ways to change the settings keep it, and it can be removed.
    s.select(5, open: true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop decrypting pinned.example.com'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.clientCerts, hasLength(1));
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(tip('Remove this client certificate'));
    await tester.pumpAndSettle();
    await tester.tap(tip('Remove this client certificate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.clientCerts, isEmpty);
  });

  testWidgets('a port can stand for a server', (tester) async {
    final s = await open(tester, 1);
    s.fake.settingsNow = Settings.fromJson({
      'upstream': 'auto',
      'reverse': [
        {'port': 9001, 'to': 'https://one.test', 'problem': 'port 9001 cannot be used'},
      ],
    });
    Future<void> show() async {
      await tester.tap(tip('Settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Add a reverse proxy'));
      await tester.pumpAndSettle();
    }

    Finder server(String now) => find.widgetWithText(TextField, now);
    await show();
    expect(find.text('port 9001 cannot be used'), findsOneWidget);
    await tester.enterText(server('https://one.test'), 'https://other.test');
    await tester.pumpAndSettle();
    expect(find.text('port 9001 cannot be used'), findsNothing);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Add a reverse proxy'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Add a reverse proxy'));
      await tester.pumpAndSettle();
    }
    // The next port is suggested, and a row without a server is left out.
    expect(server('9003'), findsOneWidget);
    await tester.enterText(server('https://api.example.com').at(1), ' localhost:3000 ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.reverse.map((r) => r.toJson()), [
      {'port': 9001, 'to': 'https://other.test'},
      {'port': 9002, 'to': 'localhost:3000'},
    ]);

    await show();
    await tester.ensureVisible(tip('Remove this reverse proxy').first);
    await tester.pumpAndSettle();
    await tester.tap(tip('Remove this reverse proxy').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(s.fake.settingsNow.reverse.single.port, 9002);
    expect(s.fake.settingsNow.copyWith(passthrough: []).reverse, hasLength(1));
  });

  testWidgets('files with definitions are checked while they are typed, and kept', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('Settings'));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == '/Users/me/project/proto');
    await tester.ensureVisible(field);
    await tester.enterText(field, 'test/protos\n /no/such.proto \n');
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 100 && find.textContaining('Files: 1').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.textContaining('Files: 1, messages: 4'), findsOneWidget);
    expect(find.textContaining('Cannot read: /no/such.proto'), findsOneWidget);
    await tester.runAsync(() async {
      final read = Completer<void>();
      s.protos.addListener(read.complete);
      await tester.tap(find.text('Save'));
      await tester.pump();
      await read.future.timeout(const Duration(seconds: 10));
    });
    await tester.pumpAndSettle();
    expect(s.prefs.protos, ['test/protos', '/no/such.proto']);
    expect(s.protos.schema.messages, contains('demo.shop.v1.Order'));
  });

  testWidgets('a command pasted as the address keeps its line breaks', (tester) async {
    const command = "curl 'https://a.test/p' \\\n  -H 'X: 1' \\\n  -d hello";
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return call.method == 'Clipboard.getData' ? {'text': command} : null;
    });
    final s = await open(tester, 1);
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    await newRequest(tester);
    await tester.enterText(hinted('https://'), command);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect((s.fake.sent.single['url'], s.fake.sent.single['body']), ('https://a.test/p', 'hello'));
  });

  testWidgets('what is being written stays while something else is shown', (tester) async {
    final s = await open(tester, 1);
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    await newRequest(tester);
    await tester.enterText(hinted('https://'), 'https://a.test/half');
    await tester.pumpAndSettle();
    expect(find.byType(RecordList), findsNothing, reason: 'it has the place of the captured requests');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(s.total, 5, reason: 'nothing out of sight is cleared');

    await tester.tap(tip('Requests'));
    await tester.pumpAndSettle();
    expect(find.byType(RecordList), findsOneWidget);
    expect(find.text('https://a.test/half'), findsNothing);
    for (final phase in [Phase.stopped, Phase.ready]) {
      s
        ..phase = phase
        ..setFilter(s.filter);
      await tester.pumpAndSettle();
    }
    await tester.tap(tip('API requests'));
    await tester.pumpAndSettle();
    expect(find.text('https://a.test/half'), findsOneWidget);
    await tester.tap(tip('Close').last);
    await tester.pumpAndSettle();
    expect(find.byType(ComposePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dialogs keep what was typed when the engine is gone', (tester) async {
    final s = await open(tester, 1);
    s.fake.kept = [Rule(name: 'mine')];
    for (final (name, button) in [('Rules', 'Save'), ('Settings', 'Save')]) {
      s.fake.gone = false;
      await tester.tap(tip(name));
      await tester.pumpAndSettle();
      s.fake.gone = true;
      await tester.tapAt(const Offset(5, 5)); // beside the dialog
      await tester.pumpAndSettle();
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget, reason: name);
      expect(find.textContaining('The connection was lost for a moment'), findsOneWidget, reason: name);
      final cancel = find.text('Cancel');
      await tester.tap(cancel.evaluate().isEmpty ? tip('Close').last : cancel);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    }
  });

  testWidgets('saving twice or cancelling meanwhile closes only the dialog', (tester) async {
    final s = await open(tester, 1);
    s.fake.delay = const Duration(milliseconds: 100);
    await tester.tap(tip('Rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Save'));
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(tip('Rules'), findsOneWidget);
  });

  testWidgets('a record whose body is gone still shows its headers', (tester) async {
    final s = await open(tester, 2);
    s.fake.evicted = true;
    s.select(1, open: true);
    await tester.pumpAndSettle();
    expect(find.text('this body was removed'), findsOneWidget);
    await tester.tap(find.textContaining(RegExp(r'^Response headers \d+$')).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('application/json'), findsWidgets);
  });

  testWidgets('messages at a breakpoint are changed, passed on or stopped', (tester) async {
    final s = await open(tester, 1);
    Finder field(int i) => find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)).at(i);
    s.hold([heldMessage(1), heldMessage(2, status: 200), heldMessage(3)]);
    await tester.pumpAndSettle();
    expect(find.text('Request at a breakpoint'), findsOneWidget);
    expect(find.text('{"n":1}'), findsOneWidget);
    await tester.enterText(field(0), 'BAD!');
    await tester.pump();
    await tester.tap(find.text('Go on with changes'));
    await tester.pumpAndSettle();
    expect(find.text('not a method'), findsOneWidget);
    await tester.enterText(field(0), 'PUT');
    // Others may arrive while one is edited.
    s.hold([...s.held, heldMessage(4)]);
    await tester.pumpAndSettle();
    await tester.enterText(field(3), 'new');
    await tester.pump();
    await tester.tap(find.text('Go on with changes'));
    await tester.pumpAndSettle();
    final (id, abort, edit) = s.fake.released.single;
    expect((id, abort, edit!['method'], edit['header'], edit['body']), (1, false, 'PUT', 'Accept: */*\nX-A: 1', 'new'));

    expect(find.text('Response at a breakpoint'), findsOneWidget);
    await tester.tap(find.text('Go on'));
    await tester.pumpAndSettle();
    expect(s.fake.released.last, (2, false, null));
    await tester.tap(find.text('Abort'));
    await tester.pumpAndSettle();
    expect(s.fake.released.last, (3, true, null));

    // Closed without an answer, it can be opened again.
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    s.hold(const []); // the client gave up
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });
}
