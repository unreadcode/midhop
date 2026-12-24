import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/code.dart';

typedef Got = ({String method, String path, Map<String, String> headers, Uint8List body});

/// How to run a file, and how to find out whether that is possible here.
const _run = {
  Language.javascript: ('mjs', ['node'], ['node', '--version']),
  Language.python: ('py', ['python3'], ['python3', '-c', 'import requests']),
  Language.go: ('go', ['go', 'run'], ['go', 'version']),
  Language.php: ('php', ['php'], ['php', '-r', 'curl_version();']),
  Language.swift: ('swift', ['swift'], ['swift', '--version']),
};

Future<bool> _here(List<String> command) async {
  try {
    return (await Process.run(command.first, command.sublist(1))).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

void main() {
  const tricky = 'line 1\r\n\t{"a": "b\\n", \'c\': "\$x \${y} `z` \\(w) #é😀\u2028"}\x01\ufeff end\\';
  final binary = Uint8List.fromList([0, 255, 13, 10, 128]);
  final cases = <({String method, String path, List<(String, String)> headers, String? body})>[
    (method: 'GET', path: '/plain', headers: const [], body: ''),
    (
      method: 'POST',
      path: "/a%20b?q='1'&x=%22&%24y=\$z",
      headers: const [
        ('Content-Type', 'application/json; charset="utf-8"'),
        ('cookie', 'a=1'),
        ('cookie', "b='2'"),
        ('X-Two', '1'),
        ('x-two', '2'),
        ('X-Path', r'C:\new\$dir'),
        ('User-Agent', 'me/1.0'),
        ('Accept-Encoding', 'br, zstd'),
      ],
      body: tricky,
    ),
    (
      method: 'PUT',
      path: '/json',
      headers: const [('Content-Type', 'application/json')],
      body: '{"a": "it\'s",\n "b": 1}',
    ),
    (method: 'PATCH', path: '/binary', headers: const [('Content-Type', 'x/y')], body: null),
    (method: 'DELETE', path: '/gone', headers: const [], body: ''),
  ];

  for (final language in Language.values) {
    test('${language.title} sends what was captured', () async {
      final (suffix, command, probe) = _run[language]!;
      if (!await _here(probe)) return markTestSkipped('${probe.first} is not installed');
      final dir = Directory.systemTemp.createTempSync('tapira-code');
      final got = <String, Got>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final body = await r.fold(BytesBuilder(), (b, part) => b..add(part));
        final headers = <String, String>{};
        r.headers.forEach((name, values) => headers[name] = values.join(' | '));
        got[r.uri.path] = (method: r.method, path: r.uri.toString(), headers: headers, body: body.takeBytes());
        r.response
          ..statusCode = 201
          ..write('answer');
        await r.response.close();
      });
      File('${dir.path}/body.bin').writeAsBytesSync(binary);
      await Future.wait([
        for (final (i, c) in cases.indexed)
          () async {
            final file = '${dir.path}/request$i.$suffix';
            final code = toCode(
              language,
              method: c.method,
              url: 'http://127.0.0.1:${server.port}${c.path}',
              headers: c.headers,
              body: c.body,
            );
            File(file).writeAsStringSync(code);
            final out = await Process.run(
              command.first,
              [...command.skip(1), file],
              workingDirectory: dir.path,
              environment: {'NO_PROXY': '*', 'no_proxy': '*'},
              stdoutEncoding: utf8,
              stderrEncoding: utf8,
            );
            expect(out.stdout, contains('201 answer'), reason: '$code\n${out.stderr}');
          }(),
      ]);
      await server.close(force: true);
      dir.deleteSync(recursive: true);
      for (final c in cases) {
        final g = got[Uri.parse(c.path).path]!;
        // The same address: the standard that fetch follows wants it this way.
        final path = Uri.parse(c.path).toString();
        expect((g.method, g.path), (c.method, language == Language.javascript ? path.replaceAll("'", '%27') : path));
        expect(g.body, c.body == null ? binary : utf8.encode(c.body!), reason: c.path);
        final sent = g.headers;
        for (final (name, value) in c.headers) {
          final key = name.toLowerCase();
          if (key == 'accept-encoding') {
            expect(sent[key] ?? '', isNot(value));
          } else if (key == 'cookie') {
            expect(sent[key], "a=1; b='2'");
          } else if (key == 'x-two') {
            expect(sent[key], '1, 2');
          } else {
            expect(sent[key], value);
          }
        }
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  for (final language in Language.values) {
    test('${language.title} makes up no type for a body', () async {
      final (suffix, command, probe) = _run[language]!;
      if (!await _here(probe)) return markTestSkipped('${probe.first} is not installed');
      final dir = Directory.systemTemp.createTempSync('tapira-code');
      final got = <(String?, String)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        got.add((r.headers.value('content-type'), await utf8.decodeStream(r)));
        await r.response.close();
      });
      final file = File('${dir.path}/request.$suffix')
        ..writeAsStringSync(
          toCode(language, method: 'POST', url: 'http://127.0.0.1:${server.port}/', headers: [], body: '{"é": 1}'),
        );
      final out = await Process.run(
        command.first,
        [...command.skip(1), file.path],
        environment: {'NO_PROXY': '*', 'no_proxy': '*'},
      );
      await server.close(force: true);
      dir.deleteSync(recursive: true);
      expect(got.single.$1 ?? '', isEmpty, reason: '${out.stderr}');
      expect(got.single.$2, '{"é": 1}');
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('Go code is formatted', () async {
    if (!await _here(['gofmt', '-h']) && !await _here(['go', 'version'])) return markTestSkipped('no Go');
    for (final c in cases) {
      final p = await Process.start('gofmt', ['-d']);
      p.stdin.write(toCode(Language.go, method: c.method, url: 'http://a.test/', headers: c.headers, body: c.body));
      await p.stdin.close();
      expect(await utf8.decodeStream(p.stdout), '');
    }
  });

  test('simple requests stay simple', () {
    String js(String method, String? body) =>
        toCode(Language.javascript, method: method, url: 'https://a.test/', headers: [], body: body);
    expect(js('GET', ''), startsWith("const response = await fetch('https://a.test/');\n"));
    expect(js('GET', 'x'), contains('fetch does not send'));
    expect(js('GET', null), isNot(contains('readFile')));
    expect(
      toCode(Language.swift, method: 'GET', url: 'https://a.test/', headers: [], body: 'x'),
      allOf(contains('does not send'), isNot(contains('httpBody'))),
    );
    // A field may hold any character, but only bytes are sent.
    final named = [('X-Name', 'é')];
    expect(
      toCode(Language.javascript, method: 'GET', url: 'https://a.test/', headers: named, body: ''),
      contains(r"'X-Name': '\xc3\xa9'"),
    );
    expect(
      toCode(Language.python, method: 'PURGE', url: 'https://a.test/', headers: named, body: ''),
      allOf(contains("requests.request(\n    'PURGE',"), contains("'X-Name': 'é'.encode()")),
    );
  });

  test('Swift would wait for the answer to a HEAD with a body', () {
    final code = toCode(Language.swift, method: 'HEAD', url: 'https://a.test/x', headers: [], body: 'x=1');
    expect(code, isNot(contains('httpBody')));
    expect(code, contains('// The original has a body, which URLSession does not send with HEAD.'));
  });
}
