import 'dart:convert';

import 'diff.dart';

/// A JSON value that keeps its numbers as they were written, because long ones
/// do not fit into a double.
class Json {
  Json._(this.map, this.list, this._scalar);
  Json.object(Map<String, Json> map) : this._(map, null, '');
  Json.array(List<Json> list) : this._(null, list, '');
  Json.string(String s) : this._(null, null, jsonEncode(s));

  final Map<String, Json>? map;
  final List<Json>? list;
  final String _scalar;

  bool get isScalar => map == null && list == null;

  /// The same for all values that mean the same.
  late final String meaning = map != null
      ? '{${(map!.keys.toList()..sort()).map((k) => '${jsonEncode(k)}:${map![k]!.meaning}').join(',')}}'
      : list != null
      ? '[${list!.map((v) => v.meaning).join(',')}]'
      : _number(_scalar);

  /// On one line, in its own order.
  @override
  String toString() => map != null
      ? '{${map!.entries.map((e) => '${jsonEncode(e.key)}: ${e.value}').join(', ')}}'
      : list != null
      ? '[${list!.join(', ')}]'
      : _scalar;

  /// 1.50 and 15e-1 are the same number.
  static String _number(String s) {
    final m = RegExp(r'^(-?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$').firstMatch(s);
    if (m == null) return s;
    final exponent = int.tryParse(m[4] ?? '0');
    if (exponent == null) return s;
    final digits = '${m[2]}${m[3] ?? ''}'.replaceFirst(RegExp('^0+'), '');
    if (digits.isEmpty) return '0';
    final short = digits.replaceFirst(RegExp(r'0+$'), '');
    return '${m[1]}${short}e${exponent - (m[3]?.length ?? 0) + digits.length - short.length}';
  }

  /// Null if [text] is not JSON, or not JSON that can be compared: a name that
  /// comes twice in an object has no certain meaning.
  static Json? parse(String text) {
    try {
      jsonDecode(text);
      return _Reader(text).value(0);
    } on FormatException {
      return null;
    }
  }
}

/// Reads JSON that is known to be valid.
class _Reader {
  _Reader(this.s);
  final String s;
  int i = 0;

  static const _deepest = 500;

  void _space() {
    while (i < s.length && ' \t\r\n'.contains(s[i])) {
      i++;
    }
  }

  Json value(int depth) {
    if (depth > _deepest) throw const FormatException('too deep');
    _space();
    switch (s[i]) {
      case '{':
        final map = <String, Json>{};
        for (i++; ; i++) {
          _space();
          if (s[i] == '}') break;
          final name = jsonDecode(_string()) as String;
          _space();
          i++; // the colon
          if (map.containsKey(name)) throw const FormatException('twice');
          map[name] = value(depth + 1);
          _space();
          if (s[i] == '}') break;
        }
        i++;
        return Json.object(map);
      case '[':
        final list = <Json>[];
        for (i++; ; i++) {
          _space();
          if (s[i] == ']') break;
          list.add(value(depth + 1));
          _space();
          if (s[i] == ']') break;
        }
        i++;
        return Json.array(list);
      case '"':
        return Json.string(jsonDecode(_string()) as String);
    }
    final from = i;
    while (i < s.length && !',]} \t\r\n'.contains(s[i])) {
      i++;
    }
    return Json._(null, null, s.substring(from, i));
  }

  String _string() {
    final from = i++;
    while (s[i] != '"') {
      i += s[i] == r'\' ? 2 : 1;
    }
    return s.substring(from, ++i);
  }
}

/// One thing that differs. [left] or [right] is null where it is missing, and
/// both are if only the order differs.
class Change {
  const Change(this.path, this.kind, this.left, this.right);

  /// Where it is, such as "items[2].name", or "" for all of it.
  final String path;

  /// The same place in any item of a list, such as "items[].name".
  final String kind;
  final String? left, right;

  bool get isOrder => left == null && right == null;

  /// Whether [ignored] names this place or one that it is in.
  bool under(String ignored) =>
      kind == ignored || kind.startsWith(ignored) && ignored.isNotEmpty && '.['.contains(kind[ignored.length]);
}

/// Names by which the items of a list are told apart, best first.
const _names = ['id', '_id', 'uuid', 'guid', 'key', 'code', 'name'];

/// What differs between two values, whatever the order of names and the
/// layout. A null is a value that is not there.
List<Change> compareJson(Json? a, Json? b, [String prefix = '']) {
  final out = <Change>[];
  _compare(a, b, prefix, prefix, out);
  return out;
}

void _compare(Json? a, Json? b, String path, String kind, List<Change> out) {
  if (a?.meaning == b?.meaning) return;
  if (a?.map case final left? when b?.map != null) {
    final right = b!.map!;
    for (final name in {...left.keys, ...right.keys}) {
      final step = _step(name), dot = path.isEmpty || step.startsWith('[') || path == '?' ? '' : '.';
      _compare(left[name], right[name], '$path$dot$step', '$kind$dot$step', out);
    }
  } else if (a?.list case final left? when b?.list != null) {
    _compareLists(left, b!.list!, path, kind, out);
  } else {
    out.add(Change(path, kind, a?.toString(), b?.toString()));
  }
}

String _step(String name) => RegExp(r'^[^\s.\[\]"?]+$').hasMatch(name) ? name : '[${jsonEncode(name)}]';

void _compareLists(List<Json> a, List<Json> b, String path, String kind, List<Change> out) {
  final below = '$kind[]';
  if (_nameFor(a, b) case final name?) {
    final right = {for (final v in b) v.map![name]!.meaning: v};
    final left = {for (final v in a) v.map![name]!.meaning: v};
    for (final v in a) {
      final id = v.map![name]!;
      _compare(v, right[id.meaning], '$path[$name=$id]', below, out);
    }
    for (final v in b) {
      final id = v.map![name]!;
      if (!left.containsKey(id.meaning)) _compare(null, v, '$path[$name=$id]', below, out);
    }
    final before = [...left.keys.where(right.containsKey)], after = [...right.keys.where(left.containsKey)];
    if (before.join('\n') != after.join('\n')) out.add(Change(path, kind, null, null));
    return;
  }
  final left = [for (final v in a) v.meaning], right = [for (final v in b) v.meaning];
  if (left.length == right.length && ([...left]..sort()).join('\n') == ([...right]..sort()).join('\n')) {
    out.add(Change(path, kind, null, null));
    return;
  }
  for (final row in diffLines(left, right)) {
    if (row.same) continue;
    final (i, j) = (row.left, row.right);
    final at = i == null || j == null || i == j ? '${i ?? j}' : '$i→$j';
    _compare(i == null ? null : a[i], j == null ? null : b[j], '$path[$at]', below, out);
  }
}

/// The name whose value tells the items of both lists apart, if there is one.
String? _nameFor(List<Json> a, List<Json> b) {
  if (a.isEmpty || b.isEmpty || [...a, ...b].any((v) => v.map == null)) return null;
  Set<String>? values(List<Json> list, String name) {
    final out = <String>{};
    for (final v in list) {
      final value = v.map![name];
      if (value == null || !value.isScalar || !out.add(value.meaning)) return null;
    }
    return out;
  }

  for (final name in _names) {
    final left = values(a, name), right = values(b, name);
    if (left != null && right != null && left.any(right.contains)) return name;
  }
  return null;
}

/// Fields such as headers or parameters. Their order does not matter, only
/// that among several of the same name.
Json fieldsAsJson(Iterable<(String, String)> fields) {
  final all = <String, List<Json>>{};
  for (final (name, value) in fields) {
    all.putIfAbsent(name, () => []).add(Json.string(value));
  }
  return Json.object({
    for (final MapEntry(:key, :value) in all.entries) key: value.length == 1 ? value.single : Json.array(value),
  });
}

/// The parameters of a query or of a form.
Json queryAsJson(String query) {
  String decode(String s) {
    try {
      return Uri.decodeQueryComponent(s);
    } on Object {
      return s;
    }
  }

  return fieldsAsJson([
    for (final p in query.split('&'))
      if (p.isNotEmpty)
        if (p.indexOf('=') case final i when i >= 0)
          (decode(p.substring(0, i)), decode(p.substring(i + 1)))
        else
          (decode(p), ''),
  ]);
}
