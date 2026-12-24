import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/proto_schema.dart';
import 'package:midhop/engine/protobuf.dart';

Uint8List hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

// Written by protoc --encode with test/protos/shop.proto.
final order = hex(
  '082a10011a050a037465611a0022050a0161100322050a016210002a1208feffffffffffffffff0112050a036d7567300938ffffffffffffffffff01'
  '4001493d0ad7a370fd334055cdcccc3d5d000000c061f7ffffffffffffff6a020001720d01ac02ffffffffffffffffff0178ffffffffffffffffff01'
  '78008a01070a054bc3b66c6e92010b0890b4a9ca0610809c9c399a011608ffffffffffffffffff011080b6ca91feffffffff01a201040a026869aa01'
  '1c0a1a0a016b121532130a0911000000000000f83f0a0208000a022001b201300a25747970652e676f6f676c65617069732e636f6d2f64656d6f2e73'
  '686f702e76312e4974656d12070a05696e6e6572ba0100c001f9ffffffffffffffff01ca0100',
);

void main() {
  final shop = ProtoSchema.load(['test/protos']);
  Object? read(List<int> body, String type, [ProtoSchema? schema]) {
    final text = readProtobuf('application/protobuf', '', Uint8List.fromList(body), schema: schema ?? shop, type: type);
    return text == null ? null : jsonDecode(text);
  }

  test('every kind of field has its name and type', () {
    expect(shop.problems, isEmpty);
    expect(shop.files, 1);
    expect(read(order, 'demo.shop.v1.Order'), {
      'order_id': 42,
      'state': 'STATE_OPEN',
      'items': [
        {'name': 'tea'},
        <String, Object?>{},
      ],
      'stock': {'a': 3, 'b': 0},
      'by_shelf': {
        '-2': {'name': 'mug'},
      },
      'change': -5,
      'big': 18446744073709551615.0, // as jsonDecode reads it
      'paid': true,
      'price': 19.99,
      'ratio': 0.1,
      'crc': 3221225472,
      'offset': -9,
      'key': '0x0001',
      'sizes': [1, 300, -1],
      'history': ['STATE_LOST', 'STATE_UNKNOWN'],
      'address': {'city': 'Köln'},
      'created': '2025-12-23T09:00:00.120Z',
      'took': '-1.500s',
      'note': 'hi',
      'extra': {
        'k': [1.5, null, true],
      },
      'detail': {'@type': 'type.googleapis.com/demo.shop.v1.Item', 'name': 'inner'},
      'message': '',
      'debt': -7,
      'off': false,
    });
    final text = readProtobuf('application/protobuf', '', order, schema: shop, type: 'demo.shop.v1.Order')!;
    expect(text, contains('"big":18446744073709551615,'));
  });

  test('what the definition does not know is still shown', () {
    // Field 1 as text instead of a number, and a field 99.
    expect(read([0x0a, 2, 104, 105, 0x98, 6, 5], 'demo.shop.v1.GetOrderRequest'), {'1': 'hi', '99': 5});
    expect(read([0x10, 7], 'demo.shop.v1.Order'), {'state': 7}, reason: 'a newer value');
    expect(read([8, 1], 'demo.shop.v1.Gone'), {'1': 1});
    final alone = ProtoSchema.parse({'a.proto': 'message A { other.B b = 1; repeated C c = 2; }'});
    expect(read([0x0a, 2, 8, 1, 0x10, 3], 'A', alone), {
      'b': {'1': 1},
      'c': [3],
    }, reason: 'types from files that are not there');
    // Broken inside: the bytes of the item stay in sight.
    expect(read([0x1a, 2, 0x0a, 0xff], 'demo.shop.v1.Order'), {'3': '0x0aff'});
  });

  test('names are found from the inside out, across files', () {
    final s = ProtoSchema.parse({
      'b.proto': '''
        syntax = 'proto2'; package a.b;
        message M {
          message T { optional string inner = 1; }
          required T t = 1; optional .a.T top = 2; optional b.U u = 3;
          repeated group Part = 4 { optional int32 n = 5; }
          extensions 100 to max; extend M { optional int32 x = 101; }
        }
        message U { optional bool ok = 1; }''',
      'a.proto': 'package a; message T { optional int32 outer = 1; }',
    });
    expect(s.problems, isEmpty);
    expect(read([0x0a, 3, 0x0a, 1, 65, 0x12, 2, 8, 1, 0x1a, 2, 8, 1, 0x23, 0x28, 6, 0x24], 'a.b.M', s), {
      't': {'inner': 'A'},
      'top': {'outer': 1},
      'u': {'ok': true},
      'part': [
        {'n': 6},
      ],
    });
  });

  test('a broken file is named with the line, and does not spoil the others', () {
    final s = ProtoSchema.parse({
      'bad.proto': 'syntax = "proto3";\n\nmessage X {\n  int32 = 1;\n}',
      'cut.proto': 'message Y { int32 a = 1;',
      'good.proto': 'message Z { int32 a = 1; }',
    });
    expect(s.problems, ['bad.proto:4', 'cut.proto:1']);
    expect(s.own, ['Z']);
    expect(ProtoSchema.load(['/no/such/file.proto']).problems, ['/no/such/file.proto']);
  });

  test('folders are read with those inside, each once', () {
    final dir = Directory.systemTemp.createTempSync('midhop-protos');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory('${dir.path}/in/.git').createSync(recursive: true);
    File('${dir.path}/in/a.proto').writeAsStringSync('message A {}');
    File('${dir.path}/in/.git/b.proto').writeAsStringSync('message B {}');
    File('${dir.path}/in/c.txt').writeAsStringSync('message C {}');
    Link('${dir.path}/in/round').createSync(dir.path);
    final s = ProtoSchema.load([dir.path]);
    expect((s.files, s.problems.length), (1, 0));
    expect(s.own, ['A']);
  });

  test('the address of a call tells its types', () {
    const get = 'https://api.example.com/demo.shop.v1.Orders/GetOrder', grpc = 'application/grpc';
    expect(shop.typeOf(get, grpc, response: false), 'demo.shop.v1.GetOrderRequest');
    expect(shop.typeOf(get, grpc, response: true), 'demo.shop.v1.Order');
    expect(shop.typeOf('https://x/rpc/demo.shop.v1.Orders/Watch?a=1', grpc, response: true), 'demo.shop.v1.Order');
    expect(shop.typeOf('https://x/demo.shop.v1.Orders/Other', grpc, response: true), isNull);
    expect(shop.typeOf('https://x/', grpc, response: true), isNull);
    const named = 'application/x-protobuf; messageType="demo.shop.v1.Item"';
    expect(shop.typeOf('https://x/', named, response: true), 'demo.shop.v1.Item');
  });

  test('types that fit come first, and others not at all', () {
    expect(fittingTypes('application/protobuf', '', order, shop), ['demo.shop.v1.Order']);
    expect(fittingTypes('application/protobuf', '', Uint8List.fromList([8, 1]), shop), [
      'demo.shop.v1.GetOrderRequest',
      'demo.shop.v1.Order',
    ]);
    final frame = Uint8List.fromList([0, 0, 0, 0, 3, 0x0a, 1, 65]);
    expect(fittingTypes('application/grpc', '', frame, shop), ['demo.shop.v1.Item', 'demo.shop.v1.Item.Address']);
    expect(fittingTypes('application/protobuf', '', Uint8List.fromList([0xff]), shop), isEmpty);
  });

  test('the files that come with protoc can be read', () {
    const include = '/opt/homebrew/include';
    if (!Directory('$include/google').existsSync()) return markTestSkipped('protoc is not installed');
    final s = ProtoSchema.load([include]);
    expect(s.problems, isEmpty);
    expect(s.files, greaterThan(10));
    expect(s.messages, contains('google.protobuf.DescriptorProto'));
  });
}
