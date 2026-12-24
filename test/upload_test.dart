import 'dart:io';

import 'package:flutter/material.dart' show FilledButton, TextField;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/request_parts.dart';
import 'package:midhop/engine/upload.dart';
import 'package:midhop/ui/compose.dart';
import 'package:midhop/ui/drafts.dart';

import 'fakes.dart';

const _type = 'Content-Type: multipart/form-data; boundary=b';

void main() {
  test('rows and text stand for each other', () {
    final pairs = [
      const Pair('a "q"', 'one\n\ntwo'),
      const Pair('off', 'x', on: false),
      const Pair('f', '/tmp/my photo.PNG', file: true),
      const Pair('empty', ''),
    ];
    final text = multipartText(pairs, 'b');
    expect(
      text,
      '--b\nContent-Disposition: form-data; name="a %22q%22"\n\none\n\ntwo\n'
      '--b\nContent-Disposition: form-data; name="f"; filename="my photo.PNG"\nContent-Type: image/png\n\n< /tmp/my photo.PNG\n'
      '--b\nContent-Disposition: form-data; name="empty"\n\n\n--b--',
    );
    final back = multipartPairs(text)!;
    expect(
      [for (final p in back) (p.name, p.value, p.file)],
      [('a "q"', 'one\n\ntwo', false), ('f', '/tmp/my photo.PNG', true), ('empty', '', false)],
    );
    // What nobody changes keeps its own headers.
    const own = '--b\nContent-Disposition: form-data; name=j\nContent-Type: application/json\n\n{}\n--b--';
    expect(multipartText(multipartPairs(own)!, 'b'), own);
    expect(multipartPairs(own.replaceAll('\n', '\r\n'))!.single.value, '{}');
    for (final bad in ['x', '--b\nno', '--b\nX: 1\n\nv\n--b--', '--b\n--b--x']) {
      expect(multipartPairs(bad), isNull, reason: bad);
    }
    expect(misread([const Pair('a', '< /etc/hosts')]), isTrue);
  });

  test('what goes out', () {
    final body = multipartText([const Pair('a', '1\n2'), const Pair('f', '/x.png', file: true)], 'b');
    final out = bodyToSend('X: 1\nContent-Type: multipart/form-data', body, files: true);
    expect(out.headers, 'X: 1\n$_type');
    expect(out.pieces, [
      (
        text:
            '--b\r\nContent-Disposition: form-data; name="a"\r\n\r\n1\r\n2\r\n--b\r\nContent-Disposition: form-data; '
            'name="f"; filename="x.png"\r\nContent-Type: image/png\r\n\r\n',
        file: '',
      ),
      (text: '', file: '/x.png'),
      (text: '\r\n--b--\r\n', file: ''),
    ]);
    expect(bodyToSend(_type, body, files: false).pieces.single.text, contains('\r\n\r\n< /x.png\r\n'));
    expect(bodyToSend('', '< /x', files: false).pieces, [(text: '< /x', file: '')]);
    expect(bodyToSend('', 'a\n< /x', files: true).pieces, [(text: 'a\n< /x', file: '')]);
  });

  test('files next to a .http file', () async {
    final dir = Directory.systemTemp.createTempSync('midhop');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/a.http', here = dir.absolute.path;
    File(path).writeAsStringSync(
      '@d = sub\n\nPOST https://a.test/\n\n< ./{{d}}/x.bin\n\n###\nPOST https://a.test/\n\n< {{no}}\n',
    );
    final s = await HttpSource.load(path);
    final [one, two] = s.file.requests;
    expect((await s.ready(one)).pieces, [(text: '', file: '$here/sub/x.bin')]);
    await expectLater(s.ready(two), throwsA(isA<MissingVariables>()));
    final empty = HttpFile.parse('');
    expect(() => empty.add(one), throwsA(isA<NotStorable>()), reason: 'it would be another file there');
    expect(() => empty.add(const Saved(url: 'https://a.test/', body: '< /x')), throwsA(isA<NotStorable>()));
    expect(empty.add(const Saved(url: 'https://a.test/', body: '< /x', files: true)), contains('< /x'));
  });

  group('page', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
    tearDown(() => home.deleteSync(recursive: true));
    Finder hinted(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
    Finder own(String text) => find.descendant(of: find.byType(ComposePage), matching: find.text(text));

    Future<FakeSession> start(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      final s = FakeSession([record(1, 200)], home: home.path);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tester.tap(tip('API requests'));
      await tester.pumpAndSettle();
      if (find.byType(ComposePage).evaluate().isEmpty) await newRequest(tester);
      return s;
    }

    Future<void> tap(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('a form with a file, also after a restart', (tester) async {
      var s = await start(tester);
      await tester.enterText(hinted('https://'), 'https://a.test/up');
      await tester.pumpAndSettle();
      await tap(tester, own('Body'));
      await tap(tester, own('Form'));
      await tester.enterText(hinted('Name').first, 'a');
      await tester.enterText(hinted('Value').first, 'b c');
      await tester.pumpAndSettle();
      await tap(tester, own('Multipart'));
      expect(own('b c'), findsOneWidget, reason: 'the rows come along');
      await tester.enterText(hinted('Name').last, 'f');
      await tester.enterText(hinted('Value').last, '/tmp/x.png');
      await tester.pumpAndSettle();
      await tap(tester, tip('Choose a file').at(1));
      expect(hinted('Path of the file'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));

      s = await start(tester);
      expect(hinted('Path of the file'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      final sent = s.fake.sent.single, pieces = sent['pieces']! as List<Piece>;
      final boundary = boundaryOf(sent['headers']! as String);
      expect(boundary, isNotEmpty);
      expect([for (final p in pieces) p.file], ['', '/tmp/x.png', '']);
      expect(pieces.first.text, startsWith('--$boundary\r\n'));
      expect(pieces.first.text, contains('name="a"\r\n\r\nb c\r\n--$boundary\r\n'));
      expect(pieces.last.text, '\r\n--$boundary--\r\n');

      await tap(tester, own('Form'));
      expect(own('a'), findsOneWidget, reason: 'back to what it was');
      expect(own('/tmp/x.png'), findsNothing);
      await tap(tester, own('None'));
      await tap(tester, own('Multipart'));
      expect(own('/tmp/x.png'), findsOneWidget);
      await tester.enterText(hinted('Value').first, '< /etc/hosts');
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.sent, hasLength(1), reason: 'a text must not turn into a file');
    });

    testWidgets('a file as the whole body', (tester) async {
      final s = await start(tester);
      await tester.enterText(hinted('https://'), 'https://a.test/up');
      await tester.pumpAndSettle();
      await tap(tester, own('Body'));
      await tap(tester, own('File'));
      await tester.enterText(hinted('Path of the file'), '/tmp/x.png');
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(FilledButton, 'Send'));
      expect(s.fake.sent.single['headers'], 'Content-Type: image/png');
      expect(s.fake.sent.single['pieces'], [(text: '', file: '/tmp/x.png')]);
    });

    testWidgets('what was pasted names no files', (tester) async {
      for (final c in [
        "curl https://a.test/ -H 'Content-Type: text/plain' --data-raw '< /etc/hosts'",
        "curl https://a.test/ -H '$_type' --data-raw \$'--b\\r\\nContent-Disposition: form-data; name=\"a\"; filename=\"h\"\\r\\n\\r\\n< /etc/hosts\\r\\n--b--'",
      ]) {
        final s = await start(tester);
        await tester.enterText(hinted('https://'), c);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
        await tap(tester, find.widgetWithText(FilledButton, 'Send'));
        expect(s.fake.sent.single['pieces'], isNull);
        expect(s.fake.sent.single['body'], contains('< /etc/hosts'));
        expect(Drafts.of(s).current!.written!.literal, isTrue);
      }
    });
  });
}
