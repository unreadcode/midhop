import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/format.dart';

void main() {
  test('indenting JSON keeps every value as it was sent', () {
    const sent = r'{"id":12345678901234567890,"id":1.0,"s":"a\"{,\\","e":[ ],"o":{ },"l":[1,{"x":null}]}';
    final shown = indentJson(sent)!;
    expect(shown, contains('"id": 12345678901234567890,\n'));
    expect(shown, contains('"id": 1.0,\n'));
    expect(shown, contains(r'"s": "a\"{,\\"'));
    expect(shown, contains('"e": [],\n  "o": {},\n'));
    expect(shown, endsWith('    {\n      "x": null\n    }\n  ]\n}'));
    expect(jsonDecode(shown), jsonDecode(sent));
    expect(indentJson('{"cut": tru'), isNull);
  });

  test('colouring JSON loses no text and tells names from strings', () {
    const line = r'  "a\"b": ["x: y", -1.5e3, true, "c"],';
    final parts = jsonParts(line);
    expect(parts.map((p) => p.$2).join(), line);
    expect(
      [
        for (final (kind, text) in parts)
          if (kind == CodePart.name) text,
      ],
      [r'"a\"b"'],
    );
    expect(
      [
        for (final (kind, text) in parts)
          if (kind == CodePart.text) text,
      ],
      ['"x: y"', '"c"'],
    );
    expect(
      [
        for (final (kind, text) in parts)
          if (kind == CodePart.value) text,
      ],
      ['-1.5e3', 'true'],
    );
  });

  test('sizes and times', () {
    expect([0, 999, 1000, 12345, 999600, 5000000].map(formatSize), [
      '0 B',
      '999 B',
      '1.0 kB',
      '12 kB',
      '1.0 MB',
      '5.0 MB',
    ]);
    expect(formatTime(const Duration(microseconds: 1234)), '1.2 ms');
    expect(formatTime(const Duration(milliseconds: 250)), '250 ms');
    expect(formatTime(const Duration(milliseconds: 2500)), '2.5 s');
    expect(formatTime(const Duration(seconds: 125)), '2 min 5 s');
  });

  test('header lines split for colouring', () {
    for (final (line, want) in [
      (
        'POST /a b HTTP/1.1',
        [(HeaderPart.method, 'POST'), (HeaderPart.value, ' /a b '), (HeaderPart.protocol, 'HTTP/1.1')],
      ),
      ('Host: x:1', [(HeaderPart.name, 'Host'), (HeaderPart.mark, ':'), (HeaderPart.value, ' x:1')]),
      (':status: 200', [(HeaderPart.name, ':status'), (HeaderPart.mark, ':'), (HeaderPart.status, ' 200')]),
      ('nonsense', [(HeaderPart.value, 'nonsense')]),
    ]) {
      expect(headerParts(line), want);
    }
    const status = 'HTTP/1.1 404 Not Found';
    expect(headerParts(status)[2], (HeaderPart.status, '404'));
    expect(headerParts(status).map((p) => p.$2).join(), status);
  });

  test('a message has an empty line before its body', () {
    expect(utf8.decode(wireBytes('A: b\r\n', utf8.encode('x'))), 'A: b\r\n\r\nx');
    expect(wireBytes('', utf8.encode('x')), [0x78]);
  });

  test('bytes are grouped by four', () {
    final b = Uint8List.fromList([0x41, 0, 0xe9, 0x7f, 0x5a, 0xad]);
    expect(hexGroups(b, 0, 8), ('41 00 E9 7F  5A AD', 'A.é.Z.'));
    expect(hexGroups(b, 4, 4), ('5A AD', 'Z.'));
  });

  test('formats have the names that the engine filters by', () {
    for (final (type, want) in [
      ('application/problem+json', 'json'),
      ('text/html', 'html'),
      ('image/svg+xml', 'image'),
      ('application/rss+xml', 'xml'),
      ('text/javascript', 'js'),
      ('application/vnd.apple.mpegurl', 'media'),
      ('text/css', 'text'),
      ('application/zip', 'binary'),
      ('text/event-stream', ''),
      ('', ''),
    ]) {
      expect(formatOf(type), want, reason: type);
    }
  });

  test('headers of both protocols', () {
    expect(parseHeaders('GET /a:b HTTP/1.1\r\nHost: x:1\r\n\r\n'), [('', 'GET /a:b HTTP/1.1'), ('Host', 'x:1')]);
    expect(parseHeaders(':status: 200\r\nA: 1\r\n'), [(':status', '200'), ('A', '1')]);
  });

  test('how a gRPC call ended', () {
    expect(grpcStatus('HTTP/2.0 200\r\nGrpc-Status: 5\r\ngrpc-message: caf%C3%A9 gone\r\n'), (5, 'café gone'));
    expect(grpcStatus('grpc-status: 0\r\n'), (0, ''));
    expect(grpcStatus('grpc-status: 13\r\ngrpc-message: 100% wrong\r\n'), (13, '100% wrong'));
    expect(grpcStatus('content-type: application/grpc\r\n'), isNull);
    expect(grpcName(16), '16 UNAUTHENTICATED');
    expect(grpcName(99), '99');
  });

  test('addresses', () {
    expect(splitUrl('https://a.test:1/b?c'), ('a.test:1', '/b?c'));
    expect(splitUrl('a.test:443'), ('a.test:443', ''));
    expect(splitUrl('https://a.test:443/'), ('a.test', '/'));
    expect(splitUrl('http://a.test:443?q=/'), ('a.test:443', '?q=/'));
  });

  test('binary data and hex', () {
    expect(looksBinary(utf8.encode('中文 text' * 2000)), isFalse);
    expect(looksBinary(Uint8List.fromList([137, 80, 78, 71, 0, 1])), isTrue);
    expect(hexLine(Uint8List.fromList(utf8.encode('hello')), 0), startsWith('00000000  68 65 6c 6c 6f '));
  });

  test('long lines are cut without losing text', () {
    final long = 'x' * 2500;
    expect(Lines('a\n$long').length, 4);
    final lines = Lines(long);
    expect([for (var i = 0; i < lines.length; i++) lines[i]].join(), long);
  });

  test('forms', () {
    String show(String type, List<int> body) => [
      for (final f in parseForm(type, Uint8List.fromList(body))!) '${f.name}=${f.file ?? f.value}:${f.size}',
    ].join('|');
    expect(
      show('application/x-www-form-urlencoded', 'a=1+2&b=%C3%A9&c&d=100%'.codeUnits),
      'a=1 2:0|b=é:0|c=:0|d=100%:0',
    );
    final multipart = [
      ...'--xx\r\nContent-Disposition: form-data; name="t"\r\n\r\n'.codeUnits,
      ...utf8.encode('é\r\n2'),
      ...'\r\n--xx\r\nContent-Disposition: form-data; name="f"; filename="a.bin"\r\n\r\n'.codeUnits,
      0,
      255,
      13,
      ...'\r\n--xx--\r\n'.codeUnits,
    ];
    expect(show('multipart/form-data; boundary=xx', multipart), 't=é\r\n2:5|f=a.bin:3');
    expect(parseForm('application/json', Uint8List(0)), isNull);
  });

  test('JSON lines fold at their brackets', () {
    final json = indentJson('{"a":{"b":[1,2],"c":"x ["},"d":{},"long":"${'y' * 2500}"}')!;
    final lines = Lines(json, json: true);
    expect(
      {for (final MapEntry(:key, :value) in lines.folds.entries) lines[key].trim(): value},
      {'{': lines.length - 1, '"a": {': 7, '"b": [': 5},
    );
    for (var i = 0; i < lines.length; i++) {
      expect((lines.at(lines.start(i)), lines.at(lines.start(i) + lines[i].length - 1)), (i, i));
    }
  });

  test('searching ignores the case and takes the query literally', () {
    expect(findAll('A.b a.B axb', 'a.b'), [0, 4]);
    expect(findAll('aaaa', 'a', most: 2), [0, 1]);
    expect(findAll('abc', ''), isEmpty);
  });

  test('deep nesting does not blow up', () {
    expect(indentJson('${'[' * 8000}${']' * 8000}'), isNull);
    expect(indentJson('${'[' * 50}${']' * 50}'), isNotNull);
  });
}
