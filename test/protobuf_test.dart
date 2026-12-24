import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/protobuf.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

Uint8List frame(List<int> message, {int flags = 0, int? length}) => Uint8List.fromList([
  flags,
  ...(ByteData(4)..setUint32(0, length ?? message.length)).buffer.asUint8List(),
  ...message,
]);

// Written by protoc --encode.
final sample = hex(
  '08cb89ec8ff72312136c696e65206f6e650a6c696e65202274776f221a240a2061206e616d652074686174206861732074686972'
  '74792d74776f206279746573100522030a01782202100a293d0ad7a370fd334035cdcccc3d380140ffffffffffffffffff014a03'
  '00ff01520401ac02005d070000006a0be4bda0e5a5bd20f09f918b72023841720162790c00000000000000',
);

void main() {
  Object? read(String type, List<int> body, [String encoding = '']) {
    final text = readProtobuf(type, encoding, Uint8List.fromList(body));
    return text == null ? null : jsonDecode(text);
  }

  test('a message without its schema', () {
    expect(read('application/x-protobuf', sample), {
      '1': 1234567890123,
      '2': 'line one\nline "two"',
      '3': {'1': 'a name that has thirty-two bytes', '2': 5},
      '4': [
        {'1': 'x'},
        {'2': 10},
      ],
      '5': 19.99,
      '6': 0.1,
      '7': 1,
      '8': -1,
      '9': '0x00ff01',
      '10': '0x01ac0200',
      '11': 7,
      '13': '你好 👋',
      '14': ['8A', 'b'],
      '15': 12,
    });
  });

  test('which types are read', () {
    for (final type in [
      'application/protobuf',
      'application/x-protobuf; charset=utf-8',
      'application/vnd.google.protobuf',
      'application/proto',
      'application/vnd.example+proto',
    ]) {
      expect(read(type, [8, 1]), {'1': 1}, reason: type);
    }
    for (final type in ['', 'application/octet-stream', 'text/plain', 'application/json']) {
      expect(read(type, [8, 1]), isNull, reason: type);
    }
    expect(read('application/protobuf', utf8.encode('Not found')), isNull);
    expect(read('application/protobuf', [8]), isNull, reason: 'cut in a number');
    expect(read('application/protobuf', [0x12, 200, 1, 65]), isNull, reason: 'longer than the body');
  });

  test('the messages of a gRPC call', () {
    expect(read('application/grpc', frame([8, 1])), {'1': 1});
    expect(
      read('application/grpc+proto', [
        ...frame([8, 1]),
        ...frame([]),
        ...frame([8, 2]),
      ]),
      [
        {'1': 1},
        <String, Object?>{},
        {'1': 2},
      ],
    );
    // Cut, or still on its way.
    expect(
      read('application/grpc', [
        ...frame([8, 1]),
        ...frame([8, 1], length: 50),
      ]),
      [
        {'1': 1},
        '… 2 / 50',
      ],
    );
    expect(
      read('application/grpc', [
        ...frame([8, 1]),
        0,
        0,
      ]),
      [
        {'1': 1},
        '…',
      ],
    );
    expect(read('application/grpc+json', frame(utf8.encode('{"id": 1.0}'))), {'id': 1.0});
    expect(read('application/grpc', utf8.encode('upstream connect error')), isNull);
  });

  test('compressed messages', () {
    expect(read('application/grpc', frame(gzip.encode([8, 1]), flags: 1), 'gzip'), {'1': 1});
    expect(read('application/grpc', frame(zlib.encode([8, 1]), flags: 1), 'deflate'), {'1': 1});
    expect(read('application/grpc', frame([1, 2], flags: 1), 'snappy'), '0x0102');
    expect(read('application/grpc', frame([1, 2], flags: 1), 'gzip'), '0x0102', reason: 'broken');
    // A few kilobytes must not grow into gigabytes.
    final bomb = gzip.encode(Uint8List(40000000));
    expect(readProtobuf('application/grpc', 'gzip', frame(bomb, flags: 1))!.length, lessThan(1000));
  });

  test('gRPC-Web and Connect', () {
    final trailer = frame(utf8.encode('grpc-status:5\r\ngrpc-message:gone\r\n'), flags: 0x80);
    const shown = [
      {'1': 1},
      'grpc-status:5\r\ngrpc-message:gone',
    ];
    expect(
      read('application/grpc-web+proto', [
        ...frame([8, 1]),
        ...trailer,
      ]),
      shown,
    );
    // Each piece is encoded by itself.
    final text = base64.encode(frame([8, 1])) + base64.encode(trailer);
    expect(read('application/grpc-web-text', utf8.encode(text)), shown);
    expect(
      read('application/connect+proto', [
        ...frame([8, 1]),
        ...frame(utf8.encode('{"error":{}}'), flags: 2),
      ]),
      [
        {'1': 1},
        {'error': <String, Object?>{}},
      ],
    );
  });

  test('odd input neither hangs nor overflows', () {
    // Each byte pair opens another group.
    expect(readProtobuf('application/protobuf', '', Uint8List.fromList(List.filled(100000, 0x0b))), isNull);
    var nested = <int>[8, 1];
    for (var i = 0; i < 60; i++) {
      nested = [
        0x12,
        ...nested.length < 128 ? [nested.length] : [nested.length & 127 | 128, nested.length >> 7],
        ...nested,
      ];
    }
    expect(read('application/protobuf', nested), isNotNull);
    expect(read('application/protobuf', [0x0b, 8, 1, 0x0c]), {
      '1': {'1': 1},
    }, reason: 'a group');
    expect(read('application/protobuf', [0x0d, 0, 0, 0xc0, 0x7f]), {'1': 0x7fc00000}, reason: 'not a number');
  });
}
