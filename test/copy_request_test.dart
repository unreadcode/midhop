import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/code.dart';
import 'package:midhop/engine/copy_as.dart';
import 'package:midhop/engine/curl.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/request_parts.dart';
import 'package:midhop/engine/upload.dart';
import 'package:midhop/ui/drafts.dart';
import 'package:midhop/ui/library_pane.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('midhop'));
  tearDown(() => home.deleteSync(recursive: true));
  File file(String name) => File('${home.path}/$name');

  group('duplicate', () {
    test('everything of the request comes along, right after it', () {
      const text =
          '### one\nGET https://a.test/1\n### two\n# about two\n@late = 7\n# @name second\n\n< {%\n  x();\n%}\n'
          'POST https://a.test/2 HTTP/1.1\nA: 1\n# B: 2\n\n< ./x.bin\n\n'
          '> {%\n  client.global.set("t", response.body.t);\n  other();\n%}\n\n### three\nGET https://a.test/3';
      final f = HttpFile.parse(text), out = f.duplicate(1, 'two 2'), back = HttpFile.parse(out);
      expect([for (final r in back.requests) r.name], ['one', 'two', 'two 2', 'three']);
      expect(back.requests[2].same(f.requests[1].named('two 2')), isTrue);
      expect(back.requests[2].takes.single.name, 't');
      final copy = out.substring(out.indexOf('### two 2'), out.indexOf('### three'));
      expect(copy, allOf(contains('# about two'), contains('  x();'), contains('# B: 2'), contains('  other();')));
      expect(copy, isNot(contains('@')), reason: 'a second value or name would get in the way of the first');
      expect(out.replaceFirst(copy, ''), text, reason: 'the rest is as it was');

      final last = f.duplicate(2, 'three 2');
      expect(last, '$text\n\n### three 2\nGET https://a.test/3');
    });

    test('the first one without a title', () {
      final f = HttpFile.parse('@h = https://a.test\n\n# health\nGET {{h}}/x\n\n### b\nGET {{h}}/y\n');
      expect(
        f.duplicate(0, '{{h}}/x 2'),
        '@h = https://a.test\n\n# health\nGET {{h}}/x\n\n### {{h}}/x 2\n# health\nGET {{h}}/x\n\n### b\nGET {{h}}/y\n',
      );
      expect(
        HttpFile.parse('GET https://a.test\r\n').duplicate(0, 'b'),
        'GET https://a.test\r\n\r\n### b\r\nGET https://a.test\r\n',
      );
    });

    test('names, and files that change meanwhile', () async {
      final path = file('a.http').path;
      File(path).writeAsStringSync(
        '### A\nGET https://a.test/1\n\n### Error 404\nGET https://a.test/2\n\n###\nGET https://a.test/3\n',
      );
      final s = await HttpSource.load(path);
      final [a, error, bare] = s.file.requests;
      final before = HttpSource.saved.value;
      final now = (await s.duplicate(a)).after, a2 = now.file.requests[1];
      expect((a2.name, now.file.requests[1]), ('A 2', a2));
      expect(HttpSource.saved.value, before + 1);
      Future<String> copied(HttpSource s, Saved r) async {
        final Change(:after, :at) = await s.duplicate(r);
        return after.file.requests[at + 1].name;
      }

      expect(await copied(now, a2), 'A 3');
      // From a file as it was read before.
      expect(await copied(s, a), 'A 4');
      expect(await copied(s, error), 'Error 404 2');
      expect(await copied(s, bare), 'https://a.test/3 2');
      expect(
        [for (final r in (await HttpSource.load(path)).file.requests) r.label],
        ['A', 'A 4', 'A 2', 'A 3', 'Error 404', 'Error 404 2', 'https://a.test/3', 'https://a.test/3 2'],
      );
      final text = File(path).readAsStringSync().replaceFirst('a.test/1', 'a.test/other');
      File(path).writeAsStringSync(text);
      await expectLater(s.duplicate(a), throwsA(isA<ChangedMeanwhile>()));
      expect(File(path).readAsStringSync(), text);
      File(path).deleteSync();
      await expectLater(s.duplicate(a), throwsA(isA<FileSystemException>()));
      expect(File(path).existsSync(), isFalse);
    });
  });

  group('curl', () {
    Future<Ready> ready(String headers, String body) => HttpFile.parse(
      '',
    ).ready(Saved(method: 'POST', url: 'http://a.test/', headers: headers, body: body, files: true), '/');

    /// What is sent, as one text, with the boundary "B".
    String sent(Ready r) {
      final all = r.pieces.isEmpty
          ? r.body
          : [for (final p in r.pieces) p.file.isEmpty ? p.text : File(p.file).readAsStringSync()].join();
      final b = boundaryOf(headerOf(headerPairs(r.headers), 'Content-Type'));
      return b.isEmpty ? all : all.replaceAll('--$b', '--B').trimRight();
    }

    const type = 'Content-Type: multipart/form-data; boundary=b';
    String part(String about, String content) => '--b\nContent-Disposition: form-data; $about\n\n$content\n';

    test('a real one sends the same', () async {
      if ((await Process.run('/bin/bash', ['-c', 'curl --version'])).exitCode != 0) {
        return markTestSkipped('curl is not installed');
      }
      final odd = '${home.path}/a;b, "c" d\'e.png', plain = '${home.path}/plain.txt';
      File(odd).writeAsStringSync('odd\n\nfile\n');
      File(plain).writeAsStringSync('plain');
      const form = 'Content-Type: multipart/form-data; boundary=midhop-1';
      final pairs = [
        const Pair(
          't',
          r'a;type=b, "c" \ $HOME `id` it'
              "'s!",
        ),
        const Pair('at', '@/etc/hosts'),
        const Pair('less', '</etc/hosts'),
        const Pair('paren', '(x'),
        const Pair('two "lines"', 'é 1\n  2!b\n'),
        const Pair('empty', ''),
        Pair('f', odd, file: true),
        Pair('g', plain, file: true),
      ];
      final requests = [
        // Read back by the app as well.
        (true, await ready('$form\nX-A: 1', multipartText(pairs, 'midhop-1'))),
        (true, await ready(form, multipartText(pairs.sublist(0, 6), 'midhop-1'))),
        (true, await ready('Content-Type: image/png', '< $odd')),
        (true, await ready('', '< $plain')),
        (true, await ready('', '{"a": "@x"}')),
        (
          false,
          await ready(
            type,
            '--b\nContent-Disposition: form-data; name="j"\nContent-Type: application/json; charset=utf-8\n\n@{"a":";,\\\\"}\n'
            '--b\nContent-Disposition: form-data; name="k"; filename="k;\\,.json"\nContent-Type: application/json\n\n{}\n'
            '--b\nContent-Disposition: form-data; name="l"; filename="other.txt"\nContent-Type: text/x-a\n\n< $plain\n'
            '${part('name="m"', '< $plain')}--b--',
          ),
        ),
      ];
      final got = <(String, String)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final body = await utf8.decodeStream(r);
        got.add((r.headers.value('content-type') ?? '', body));
        await r.response.close();
      });
      for (final (again, r) in requests) {
        final command = curlFrom(r), address = 'http://127.0.0.1:${server.port}/';
        final run = await Process.run('/bin/bash', [
          '-c',
          command.replaceFirst('http://a.test/', '--noproxy "*" -sS $address'),
        ]);
        expect(run.stderr, '', reason: command);
        final (gotType, body) = got.removeLast();
        final wanted = headerOf(headerPairs(r.headers), 'Content-Type');
        if (isMultipart(wanted)) {
          expect(command, isNot(contains('boundary')));
          expect(body.replaceAll('--${boundaryOf(gotType)}', '--B').trimRight(), sent(r), reason: command);
        } else {
          expect((gotType, body), (wanted, sent(r)), reason: command);
        }
        if (!again) continue;
        final d = parseCurl(command);
        final back = await HttpFile.parse(
          '',
        ).ready(Saved(method: d.method, url: d.url, headers: d.headerText, body: d.body, files: d.files), '/');
        expect((back.method, sent(back)), ('POST', sent(r)), reason: command);
        expect(headerOf(headerPairs(back.headers), 'Content-Type').split(';').first, wanted.split(';').first);
      }
      await server.close(force: true);
    }, skip: Platform.isWindows);

    test('what it has no option for is refused', () async {
      for (final body in [
        '${part('name="a=b"', '< /x')}--b--',
        '--b\nContent-Disposition: form-data; name="a"\nX-Own: 1\n\n< /x\n--b--',
        '--b\nContent-Type: text/plain\n\n< /x\n--b--',
        part('name="a"', '< /x').trimRight(), // without an end
      ]) {
        final r = await ready(type, body);
        expect(() => curlFrom(r), throwsA(isA<NotWritable>()), reason: body);
        expect(() => codeFrom(Language.go, r), throwsA(isA<NotWritable>()));
      }
      expect(
        curlFrom(await ready(type, '${part('name="a=b"', 'x')}--b--')),
        contains('--data-raw'),
        reason: 'as it is',
      );
      expect(() => curlFrom(const Ready(url: 'wss://a.test/')), throwsA(isA<NotWritable>()));
    });

    test('fields of one connection stay out', () {
      const r = Ready(url: 'https://a.test/a b', headers: 'Content-Length: 3\nHost: b.test\nX: 1');
      expect(curlFrom(r), "curl https://a.test/a%20b \\\n  -H 'Host: b.test' \\\n  -H 'X: 1'");
      expect(codeFrom(Language.python, r), isNot(contains('Length')));
    });
  });

  test('programs read a whole file from its place', () async {
    const r = Ready(method: 'PUT', url: 'https://a.test/', pieces: [(text: '', file: "/tmp/it's")]);
    expect(codeFrom(Language.javascript, r), contains('readFile("/tmp/it\'s")'));
    expect(codeFrom(Language.python, r), contains('open("/tmp/it\'s", \'rb\')'));
    expect(codeFrom(Language.go, r), contains('os.Open("/tmp/it\'s")'));
    expect(codeFrom(Language.php, r), contains(r"file_get_contents('/tmp/it\'s')"));
    expect(codeFrom(Language.swift, r), contains('fileURLWithPath: "/tmp/it\'s"'));
  });

  group('menu', () {
    Finder inPane(String text) => find.descendant(of: find.byType(LibraryPane), matching: find.text(text));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Future<FakeSession> start(WidgetTester tester) async {
      final s = FakeSession([record(1, 200)], home: home.path);
      await pump(tester, s, const Locale('en'), Brightness.dark, const Size(1280, 800));
      await tester.tap(tip('API requests'));
      await settle(tester);
      return s;
    }

    Future<void> menu(WidgetTester tester, String on, List<String> items) async {
      await tester.tap(inPane(on), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      for (final item in items) {
        await tester.tap(find.text(item).last);
        await settle(tester);
      }
    }

    testWidgets('a copy opens, and the original keeps its tab', (tester) async {
      file('favorites.http').writeAsStringSync('GET https://a.test/x\n');
      final s = await start(tester);
      await tester.tap(inPane('https://a.test/x'));
      await tester.pumpAndSettle();
      final address = find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'https://a.test/x');
      await tester.enterText(address, 'https://a.test/x?changed');
      await tester.pumpAndSettle();
      final original = Drafts.of(s).current!;
      await menu(tester, 'https://a.test/x', ['Duplicate']);
      expect(
        file('favorites.http').readAsStringSync(),
        'GET https://a.test/x\n\n### https://a.test/x 2\nGET https://a.test/x\n',
      );
      expect(Drafts.of(s).list, hasLength(2));
      expect(Drafts.of(s).current!.name, 'https://a.test/x 2');

      // The original goes on as itself, although only the name differs.
      Drafts.of(s).show(original);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'https://a.test/x?changed'),
        'https://a.test/x ',
      );
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'https://a.test/x '),
        'https://a.test/x',
      );
      await tester.pumpAndSettle();
      expect(original.changed, isFalse);
      expect(original.saved!.name, '');
    });

    testWidgets('an original without a name is not taken for its copy when it is saved', (tester) async {
      file('favorites.http').writeAsStringSync('GET https://a.test/x\n\n### copy\nGET https://a.test/y\n');
      final s = await start(tester);
      await tester.tap(inPane('https://a.test/x'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'https://a.test/x'),
        'https://a.test/y',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await settle(tester);
      expect(Drafts.of(s).current!.saved!.name, '');
    });

    testWidgets('text for elsewhere has the values', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      file('favorites.http').writeAsStringSync(
        '### Mine\nGET https://a.test/{{id}}\nAuthorization: Bearer {{token}}\n\n### Plain\nGET https://a.test/\n\n'
        '### Lost\nGET https://a.test/{{nowhere}}\n\n### Live\nWEBSOCKET wss://a.test/\n\n'
        '### Form\nPOST https://a.test/\nContent-Type: multipart/form-data; boundary=b\n\n'
        '--b\nContent-Disposition: form-data; name="f"; filename="x"\n\n< ./x\n--b--\n',
      );
      file('http-client.env.json').writeAsStringSync('{"dev": {"id": "7", "token": "secret"}}');
      final s = await start(tester);
      s.prefs.environment.value = 'dev';
      await menu(tester, 'Mine', ['Copy', 'Copy as curl']);
      expect(copied.single, "curl https://a.test/7 \\\n  -H 'Authorization: Bearer secret'");
      expect(find.text('Copied with the values of the variables'), findsOneWidget);
      await menu(tester, 'Mine', ['Copy', 'Copy as code', 'Go']);
      expect(copied.last, contains('"Bearer secret"'));
      await menu(tester, 'Plain', ['Copy', 'Copy as curl']);
      expect(copied.last, 'curl https://a.test/');
      expect(find.text('Copied'), findsOneWidget);

      copied.clear();
      await menu(tester, 'Lost', ['Copy', 'Copy as curl']);
      expect(find.textContaining('No value for: nowhere.'), findsOneWidget);
      expect(copied, isEmpty);

      await menu(tester, 'Form', ['Copy']);
      expect(find.text('Copy as code'), findsNothing);
      await tester.tap(find.text('Copy as curl'));
      await settle(tester);
      expect(copied.single, contains('-F f=@${home.absolute.path}/x'));
      await menu(tester, 'Live', []);
      expect(find.text('Duplicate'), findsOneWidget);
      expect(find.text('Copy'), findsNothing);
      s.prefs.saveNow();
    });
  });
}
