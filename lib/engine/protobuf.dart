import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

final _types = RegExp(r'^application/(grpc|connect\+|(.*[.+-])?proto(buf|buffer)?\s*(;|$))', caseSensitive: false);

/// Whether [readProtobuf] reads this type.
bool mayBeProtobuf(String contentType) => _types.hasMatch(contentType.trim());

/// Shows Protobuf as JSON, with the numbers of the fields for names, because
/// only the schema knows the names. [encoding] is what compresses the messages
/// of gRPC. Returns null if the type is another one or the body does not match
/// it.
///
/// The bytes do not tell all types apart, so some of it is a guess: text
/// before messages before bytes, and floating point if the number looks like
/// one.
String? readProtobuf(String contentType, String encoding, Uint8List body) {
  if (body.isEmpty || !mayBeProtobuf(contentType)) return null;
  final name = contentType.trim().toLowerCase().substring('application/'.length);
  if (name.startsWith('grpc-web-text')) {
    final bytes = _base64(body);
    return bytes == null ? null : _frames(bytes, encoding.toLowerCase());
  }
  if (name.startsWith('grpc') || name.startsWith('connect+')) return _frames(body, encoding.toLowerCase());
  return _message(body);
}

/// gRPC-Web as text is several pieces of base64, each with its own padding.
Uint8List? _base64(Uint8List body) {
  final out = BytesBuilder(copy: false);
  try {
    for (final m in RegExp('[^=]+=*').allMatches(ascii.decode(body))) {
      final piece = m[0]!;
      // The last one may be cut.
      out.add(base64.decode(piece.substring(0, piece.length - piece.length % 4)));
    }
  } on FormatException {
    return null;
  }
  return out.takeBytes();
}

/// Reads messages that each follow a byte of flags and four of length.
String? _frames(Uint8List body, String encoding) {
  final view = ByteData.sublistView(body), out = <String>[];
  for (var at = 0; at < body.length;) {
    final flags = body[at];
    // Compressed, the end of a stream in Connect, trailers in gRPC-Web.
    if (flags & ~0x83 != 0) return null;
    if (at + 5 > body.length) {
      out.add('"…"');
      break;
    }
    final length = view.getUint32(at + 1);
    at += 5;
    if (at + length > body.length) {
      out.add('"… ${body.length - at} / $length"');
      break;
    }
    var bytes = Uint8List.sublistView(body, at, at + length);
    at += length;
    if (flags & 1 != 0) {
      final plain = _inflate(bytes, encoding);
      if (plain == null) {
        out.add(_hex(bytes));
        continue;
      }
      bytes = plain;
    }
    if (flags & 0x80 != 0) {
      out.add(jsonEncode(utf8.decode(bytes, allowMalformed: true).trimRight()));
    } else {
      out.add((flags & 2 == 0 ? _message(bytes) : null) ?? _json(bytes) ?? _hex(bytes));
    }
  }
  return out.length == 1 ? out.single : '[${out.join(',')}]';
}

/// Unpacks up to as much as a body may have.
Uint8List? _inflate(Uint8List bytes, String encoding) {
  final codec = switch (encoding) {
    'gzip' => gzip.decoder,
    'deflate' => zlib.decoder,
    _ => null,
  };
  if (codec == null) return null;
  final out = _Limited(16000000);
  try {
    final sink = codec.startChunkedConversion(out);
    // In small steps, to stop soon after the limit.
    for (var at = 0; at < bytes.length && !out.full; at += 1024) {
      sink.add(Uint8List.sublistView(bytes, at, min(at + 1024, bytes.length)));
    }
    if (out.full) return null;
    sink.close();
  } on Object {
    return null;
  }
  return out.full ? null : out.bytes.takeBytes();
}

class _Limited implements Sink<List<int>> {
  _Limited(this.most);

  final int most;
  final bytes = BytesBuilder(copy: false);
  bool full = false;

  @override
  void add(List<int> data) {
    if (bytes.length + data.length > most) full = true;
    if (!full) bytes.add(data);
  }

  @override
  void close() {}
}

String? _json(Uint8List bytes) {
  try {
    final text = utf8.decode(bytes);
    jsonDecode(text);
    return text;
  } on FormatException {
    return null;
  }
}

String? _message(Uint8List bytes) => _Reader(bytes).message(0);

/// Bytes that are neither text nor a message.
String _hex(Uint8List bytes) {
  const most = 256;
  final out = StringBuffer('"0x');
  for (final b in bytes.take(most)) {
    out.write(b.toRadixString(16).padLeft(2, '0'));
  }
  if (bytes.length > most) out.write('… $most / ${bytes.length}');
  out.write('"');
  return out.toString();
}

class _Reader {
  _Reader(this.bytes) : view = ByteData.sublistView(bytes);

  /// How deep messages are looked into.
  static const deepest = 40;

  final Uint8List bytes;
  final ByteData view;
  int at = 0;

  int? varint() {
    var value = 0;
    for (var shift = 0; shift < 70; shift += 7) {
      if (at == bytes.length) return null;
      final b = bytes[at++];
      value |= (b & 127) << shift;
      if (b < 128) return value;
    }
    return null;
  }

  /// Reads to the end, or to the end of the group with the number [group].
  /// Returns null if this is no message.
  String? message(int depth, {int group = 0}) {
    if (depth > deepest) return null;
    final fields = <int, List<String>>{};
    var closed = group == 0;
    while (at < bytes.length) {
      final tag = varint();
      if (tag == null || tag < 8 || tag >> 32 != 0) return null;
      final field = tag >> 3;
      if (tag & 7 == 4) {
        if (field != group) return null;
        closed = true;
        break;
      }
      final value = switch (tag & 7) {
        0 => varint()?.toString(),
        1 => fixed(8),
        2 => counted(depth),
        3 => message(depth + 1, group: field),
        5 => fixed(4),
        _ => null,
      };
      if (value == null) return null;
      (fields[field] ??= []).add(value);
    }
    if (!closed) return null;
    return '{${[for (final MapEntry(:key, :value) in fields.entries) '"$key":${value.length == 1 ? value.single : '[${value.join(',')}]'}'].join(',')}}';
  }

  String? fixed(int size) {
    if (at + size > bytes.length) return null;
    final small = size == 4;
    final whole = small ? view.getUint32(at, Endian.little) : view.getInt64(at, Endian.little);
    final broken = small ? view.getFloat32(at, Endian.little) : view.getFloat64(at, Endian.little);
    at += size;
    if (whole == 0) return '0';
    // Integers read as floating point are tiny, huge or not a number.
    final a = broken.abs();
    if (!(a >= 1e-9 && a <= 1e15)) return '$whole';
    // The float nearest to 0.1 is 0.10000000149011612 as a double.
    return small ? '${double.parse(broken.toStringAsPrecision(7))}' : '$broken';
  }

  String? counted(int depth) {
    final length = varint();
    if (length == null || length < 0 || length > bytes.length - at) return null;
    final part = Uint8List.sublistView(bytes, at, at + length);
    at += length;
    String? inner() => _Reader(part).message(depth + 1);
    final text = _text(part);
    if (text == null) return inner() ?? _hex(part);
    // The first field of a message often starts with a line feed, which text
    // seldom does.
    final message = part.isNotEmpty && part.first < 32 ? inner() : null;
    return message ?? jsonEncode(text);
  }

  static String? _text(Uint8List bytes) {
    for (final b in bytes) {
      if (b < 32 && b != 9 && b != 10 && b != 13 || b == 127) return null;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }
}
