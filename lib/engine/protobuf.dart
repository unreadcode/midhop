import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'proto_schema.dart';

final _types = RegExp(r'^application/(grpc|connect\+|(.*[.+-])?proto(buf|buffer)?\s*(;|$))', caseSensitive: false);

/// Whether [readProtobuf] reads this type.
bool mayBeProtobuf(String contentType) => _types.hasMatch(contentType.trim());

/// Shows Protobuf as JSON. [encoding] is what compresses the messages of gRPC.
/// Returns null if the content type is another one or the body does not match
/// it.
///
/// With a [type] of [schema], fields have their names and types. What does not
/// match the definition is shown as without one: by the number of the field,
/// and with a guess for the type, because the bytes do not tell all types
/// apart. Text comes before messages before bytes, and floating point if the
/// number looks like one.
String? readProtobuf(String contentType, String encoding, Uint8List body, {ProtoSchema? schema, String? type}) =>
    _open(contentType, encoding, body, (bytes) {
      if (schema != null && type != null) {
        if (_Reader(bytes, schema, _Fit()).message(0, type: type) case final text?) return text;
      }
      return _Reader(bytes).message(0);
    });

/// The messages of [schema] that a body could be, best first. Only the first
/// message of a stream counts.
List<String> fittingTypes(String contentType, String encoding, Uint8List body, ProtoSchema schema) {
  Uint8List? first;
  _open(contentType, encoding, body, (bytes) {
    if (bytes.isNotEmpty) first ??= bytes;
    return '0';
  });
  if (first == null) return const [];
  final unused = <String, int>{};
  for (final type in schema.own) {
    final fit = _Fit(strict: true), reader = _Reader(first!, schema, fit);
    if (reader.message(0, type: type) == null || fit.wrong) continue;
    unused[type] = schema.messages[type]!.length - fit.used;
    if (unused.length == 200) break; // it could be anything
  }
  final types = unused.keys.toList()
    ..sort((a, b) => unused[a] != unused[b] ? unused[a]!.compareTo(unused[b]!) : a.compareTo(b));
  return types.take(30).toList();
}

/// Finds the messages in a body, and joins what [read] makes of them.
String? _open(String contentType, String encoding, Uint8List body, String? Function(Uint8List) read) {
  if (body.isEmpty || !mayBeProtobuf(contentType)) return null;
  final name = contentType.trim().toLowerCase().substring('application/'.length);
  if (name.startsWith('grpc-web-text')) {
    final bytes = _base64(body);
    return bytes == null ? null : _frames(bytes, encoding.toLowerCase(), read);
  }
  if (name.startsWith('grpc') || name.startsWith('connect+')) return _frames(body, encoding.toLowerCase(), read);
  return read(body);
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
String? _frames(Uint8List body, String encoding, String? Function(Uint8List) read) {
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
      out.add((flags & 2 == 0 ? read(bytes) : null) ?? _json(bytes) ?? _hex(bytes));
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

/// How well a body matches a definition.
class _Fit {
  _Fit({this.strict = false});

  /// Whether to stop at the first thing that does not match.
  final bool strict;
  bool wrong = false;

  /// How many fields of the outermost message are there.
  int used = 0;
}

/// What a field has: one value, several, or the entries of a map.
class _Slot {
  _Slot(this.field);

  final ProtoField? field;
  final values = <String>[];

  String get text {
    if (field?.key != null) return '{${values.join(',')}}';
    return values.length == 1 && !(field?.repeated ?? false) ? values.single : '[${values.join(',')}]';
  }
}

class _Reader {
  _Reader(this.bytes, [this.schema, this.fit]) : view = ByteData.sublistView(bytes);

  /// How deep messages are looked into.
  static const deepest = 40;

  final Uint8List bytes;
  final ByteData view;
  final ProtoSchema? schema;
  final _Fit? fit;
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
  String? message(int depth, {int group = 0, String? type}) {
    final slots = _collect(depth, group, schema?.messages[type]);
    if (slots == null) return null;
    if (depth == 0) fit?.used = slots.values.where((s) => s.field != null).length;
    return _special(depth, type, slots) ??
        '{${[for (final MapEntry(:key, :value) in slots.entries) '"$key":${value.text}'].join(',')}}';
  }

  Map<String, _Slot>? _collect(int depth, int group, Map<int, ProtoField>? known) {
    if (depth > deepest) return null;
    final slots = <String, _Slot>{};
    while (at < bytes.length) {
      final tag = varint();
      if (tag == null || tag < 8 || tag >> 32 != 0) return null;
      final number = tag >> 3, wire = tag & 7;
      if (wire == 4) return number == group ? slots : null;
      final field = known?[number], start = at;
      if (field != null) {
        final slot = slots[field.name] ?? _Slot(field);
        if (_typed(depth, field, wire, slot.values)) {
          if (slot.values.isNotEmpty) slots[field.name] = slot; // an empty list is as good as none
          continue;
        }
        at = start;
      }
      if (known != null && fit != null) {
        fit!.wrong = true;
        if (fit!.strict) return null;
      }
      final value = _guess(depth, wire, number);
      if (value == null) return null;
      (slots['$number'] ??= _Slot(null)).values.add(value);
    }
    return group == 0 ? slots : null;
  }

  String? _guess(int depth, int wire, int number) => switch (wire) {
    0 => varint()?.toString(),
    1 => fixed(8),
    2 => counted(depth),
    3 => message(depth + 1, group: number),
    5 => fixed(4),
    _ => null,
  };

  /// Reads a value as [field] defines it. Returns false if the bytes are
  /// something else.
  bool _typed(int depth, ProtoField field, int wire, List<String> out) {
    final type = field.type;
    if (field.key case final key?) {
      final part = wire == 2 ? _part() : null;
      final entry = part == null
          ? null
          : _Reader(
              part,
              schema,
              fit,
            )._collect(depth + 1, 0, {1: ProtoField('key', 1, key), 2: ProtoField('value', 2, type)});
      if (entry == null) return false;
      final name = entry['key']?.text ?? _zero(key), value = entry['value']?.text ?? _zero(type);
      out.add('${name.startsWith('"') ? name : '"$name"'}:$value');
      return true;
    }
    final isMessage = schema!.messages.containsKey(type);
    if (!isMessage && !ProtoSchema.scalars.contains(type) && !schema!.enums.containsKey(type)) {
      final value = _guess(depth, wire, field.number); // from a file that is not there
      if (value != null) out.add(value);
      return value != null;
    }
    if (wire == 3) {
      final value = isMessage ? message(depth + 1, group: field.number, type: type) : null;
      if (value != null) out.add(value);
      return value != null;
    }
    if (type == 'string' || type == 'bytes' || isMessage) {
      final part = wire == 2 ? _part() : null;
      if (part == null) return false;
      switch (type) {
        case 'bytes':
          if (!field.repeated) out.clear();
          out.add(_hex(part));
        case 'string':
          try {
            final text = jsonEncode(utf8.decode(part));
            if (!field.repeated) out.clear();
            out.add(text);
          } on FormatException {
            return false;
          }
        default:
          final value = _Reader(part, schema, fit).message(depth + 1, type: type);
          if (value == null) return false;
          out.add(value); // one that is there twice adds up, so both are shown
      }
      return true;
    }
    final own = switch (type) {
      'fixed32' || 'sfixed32' || 'float' => 5,
      'fixed64' || 'sfixed64' || 'double' => 1,
      _ => 0,
    };
    if (wire == own) {
      final value = _number(type);
      if (value == null) return false;
      if (!field.repeated) out.clear(); // the last one counts
      out.add(value);
      return true;
    }
    if (wire != 2 || !field.repeated) return false;
    final part = _part();
    if (part == null) return false;
    final all = <String>[], packed = _Reader(part, schema, fit);
    while (packed.at < part.length) {
      final value = packed._number(type);
      if (value == null) return false;
      all.add(value);
    }
    out.addAll(all);
    return true;
  }

  String? _number(String type) {
    switch (type) {
      case 'double' || 'fixed64' || 'sfixed64' when at + 8 > bytes.length:
      case 'float' || 'fixed32' || 'sfixed32' when at + 4 > bytes.length:
        return null;
      case 'double':
        return _broken(view.getFloat64((at += 8) - 8, Endian.little));
      case 'float':
        return _broken(view.getFloat32((at += 4) - 4, Endian.little), small: true);
      case 'fixed64':
        return _unsigned(view.getInt64((at += 8) - 8, Endian.little));
      case 'sfixed64':
        return '${view.getInt64((at += 8) - 8, Endian.little)}';
      case 'fixed32':
        return '${view.getUint32((at += 4) - 4, Endian.little)}';
      case 'sfixed32':
        return '${view.getInt32((at += 4) - 4, Endian.little)}';
    }
    final v = varint();
    if (v == null) return null;
    return switch (type) {
      'bool' => '${v != 0}',
      'int32' => '${v.toSigned(32)}',
      'uint32' => '${v.toUnsigned(32)}',
      'uint64' => _unsigned(v),
      'sint32' || 'sint64' => '${(v >>> 1) ^ -(v & 1)}',
      'int64' => '$v',
      _ => switch (schema!.enums[type]?[v.toSigned(32)]) {
        final name? => '"$name"',
        null => '$v', // a newer value
      },
    };
  }

  static String _unsigned(int v) => v < 0 ? '${BigInt.from(v).toUnsigned(64)}' : '$v';

  /// JSON has no such thing as infinity.
  static String _broken(double v, {bool small = false}) {
    if (!v.isFinite) return '"$v"';
    // The float nearest to 0.1 is 0.10000000149011612 as a double.
    final text = small ? '${double.parse(v.toStringAsPrecision(7))}' : '$v';
    return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
  }

  /// What a field has that was left out.
  String _zero(String type) {
    if (type == 'string' || type == 'bytes') return '""';
    if (type == 'bool') return 'false';
    if (schema!.messages.containsKey(type)) return _special(0, type, {}) ?? '{}';
    return switch (schema!.enums[type]?[0]) {
      final name? => '"$name"',
      null => '0',
    };
  }

  /// Types with a form of their own in JSON. Null for all others.
  String? _special(int depth, String? type, Map<String, _Slot> slots) {
    if (type == null || !type.startsWith('google.protobuf.')) return null;
    String? one(String name) => slots[name]?.values.lastOrNull;
    int whole(String name) => int.tryParse(one(name) ?? '') ?? 0;
    String fraction(int nanos) {
      if (nanos == 0) return '';
      final digits = '$nanos'.padLeft(9, '0');
      return '.${digits.replaceFirst(RegExp(r'(000){1,2}$'), '')}';
    }

    switch (type.substring('google.protobuf.'.length)) {
      case 'Timestamp':
        final seconds = whole('seconds'), nanos = whole('nanos');
        // From year 1 to 9999.
        if (seconds < -62135596800 || seconds > 253402300799 || nanos < 0 || nanos > 999999999) return null;
        final time = DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true).toIso8601String();
        return '"${time.substring(0, 19)}${fraction(nanos)}Z"';
      case 'Duration':
        final seconds = whole('seconds'), nanos = whole('nanos');
        if (nanos.abs() > 999999999 || seconds.sign * nanos.sign < 0) return null;
        return '"${seconds < 0 || nanos < 0 ? '-' : ''}${seconds.abs()}${fraction(nanos.abs())}s"';
      case 'Struct':
        return slots['fields']?.text ?? '{}';
      case 'ListValue':
        return slots['values']?.text ?? '[]';
      case 'Value':
        return slots.containsKey('null_value') ? 'null' : slots.values.lastOrNull?.text ?? 'null';
      case 'Any':
        return _any(depth, slots);
      case final name when name.endsWith('Value') && schema!.messages[type]?.length == 1:
        return one('value') ?? _zero(schema!.messages[type]![1]!.type);
    }
    return null;
  }

  /// Any holds a message with the name of its type.
  String? _any(int depth, Map<String, _Slot> slots) {
    final url = slots['type_url']?.values.lastOrNull, hex = slots['value']?.values.lastOrNull;
    if (url == null || !url.contains('/')) return null;
    final type = (jsonDecode(url) as String).split('/').last;
    if (!schema!.messages.containsKey(type)) return null;
    final bytes = _anyValue;
    final inner = bytes == null || hex == null ? '{}' : _Reader(bytes, schema, fit).message(depth + 1, type: type);
    if (inner == null) return null;
    if (inner == '{}') return '{"@type":$url}';
    return inner.startsWith('{') ? '{"@type":$url,${inner.substring(1)}' : '{"@type":$url,"value":$inner}';
  }

  /// The bytes that field 2 had last.
  Uint8List? get _anyValue {
    final r = _Reader(bytes);
    Uint8List? found;
    while (r.at < bytes.length) {
      final tag = r.varint();
      final part = tag == null || tag & 7 != 2 ? null : r._part();
      if (part == null) return null;
      if (tag! >> 3 == 2) found = part;
    }
    return found;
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
    return a >= 1e-9 && a <= 1e15 ? _broken(broken, small: small) : '$whole';
  }

  Uint8List? _part() {
    final length = varint();
    if (length == null || length < 0 || length > bytes.length - at) return null;
    at += length;
    return Uint8List.sublistView(bytes, at - length, at);
  }

  String? counted(int depth) {
    final part = _part();
    if (part == null) return null;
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
