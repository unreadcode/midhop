import 'dart:convert';

import 'format.dart';

/// Finds values in JSON, in the usual notation: `data.items[0].name`,
/// `items[*]`, `items[-1]`, `["a key"]`, and `..name` at any depth. It works on
/// the laid out text, so that long numbers and repeated keys stay as they are.
class JsonPath {
  JsonPath._(this._steps);

  /// Returns null if [text] is no path.
  static JsonPath? parse(String text) {
    var rest = text.trim();
    final steps = <_Step>[];
    if (rest.startsWith(RegExp(r'\$(?=[.\[]|$)'))) {
      rest = rest.substring(1);
    } else if (rest.isNotEmpty && !rest.startsWith(RegExp(r'[.\[]'))) {
      rest = '.$rest';
    }
    while (rest.isNotEmpty) {
      final m = _step.matchAsPrefix(rest);
      if (m == null) return null;
      final deep = rest.startsWith('..');
      if (m[1] ?? m[2] case final name?) {
        steps.add(name == '*' ? _Step(deep: deep) : _Step(name: name, deep: deep));
      } else if (m[3] case final index?) {
        final n = int.tryParse(index);
        if (n == null) return null;
        steps.add(_Step(index: n, deep: deep));
      } else {
        final quoted = m[4]!;
        final inner = quoted.substring(1, quoted.length - 1);
        try {
          final json = quoted[0] == '"' ? quoted : '"${inner.replaceAll(r"\'", "'").replaceAll('"', r'\"')}"';
          steps.add(_Step(name: jsonDecode(json) as String, deep: deep));
        } on FormatException {
          return null;
        }
      }
      rest = rest.substring(m.end);
    }
    return JsonPath._(steps);
  }

  static final _step = RegExp(
    r'''\.{1,2}([^\s.\[\]"'*][^.\[\]]*|\*)|(?:\.\.)?\[\s*(?:(\*)|(-?\d+)|("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'))\s*\]''',
  );

  final List<_Step> _steps;

  /// Whether it can only stand for one value.
  bool get single => _steps.every((s) => !s.deep && !s.any);

  /// The names and places in lists on the way to the one value, or null if
  /// there can be several or it is counted from the end.
  List<Object>? get steps =>
      !single || _steps.any((s) => (s.index ?? 0) < 0) ? null : [for (final s in _steps) s.name ?? s.index!];

  /// The lines at which the values start.
  List<int> find(Lines json) {
    if (json.length == 0) return const [];
    var found = [0];
    for (final step in _steps) {
      final next = <int>{};
      for (final from in found) {
        // At any depth: each line that starts a value is one that can match.
        final within = step.deep
            ? [
                from,
                for (var i = from + 1; i < (json.folds[from] ?? from); i++)
                  if (json.startsLine(i) && json.folds.containsKey(i)) i,
              ]
            : [from];
        for (final parent in within) {
          final all = step.of(json, parent);
          // Of repeated keys the last one counts, as in JavaScript.
          next.addAll(single && all.isNotEmpty ? [all.last] : all);
        }
      }
      found = next.toList();
      if (step.deep) found.sort();
    }
    return found;
  }

  /// The found values as JSON, in a list if there can be several. Returns null
  /// if there are none.
  (String, int)? select(Lines json) {
    final found = find(json);
    if (found.isEmpty) return null;
    if (single) return (valueAt(json, found.single), 1);
    final out = StringBuffer('[');
    for (final (i, line) in found.indexed) {
      out.write(i == 0 ? '\n  ' : ',\n  ');
      // Strings hold no line ends of their own.
      out.write(valueAt(json, line).replaceAll('\n', '\n  '));
    }
    out.write('\n]');
    return ('$out', found.length);
  }
}

class _Step {
  const _Step({this.name, this.index, this.deep = false});

  final String? name;
  final int? index;
  final bool deep;

  bool get any => name == null && index == null;

  /// The matching children of the value at a line.
  Iterable<int> of(Lines json, int parent) {
    if (!json.folds.containsKey(parent)) return const [];
    final list = _wholeLine(json, parent).endsWith('[');
    if (any) return _children(json, parent);
    if (index case final index?) {
      if (!list) return const [];
      if (index >= 0) return _children(json, parent).skip(index).take(1);
      final all = _children(json, parent).toList();
      return all.length + index < 0 ? const [] : [all[all.length + index]];
    }
    if (list) return const [];
    return _children(json, parent).where((i) => _keyAt(json, i)?.$1 == name);
  }
}

Iterable<int> _children(Lines json, int parent) sync* {
  final end = json.folds[parent];
  if (end == null) return;
  for (var i = parent + 1; i < end; i++) {
    if (!json.startsLine(i)) continue; // goes on with a long one
    yield i;
    i = json.folds[i] ?? i;
  }
}

/// The line that starts at [i], even if it is shown as several.
String _wholeLine(Lines json, int i) {
  final from = json.start(i), end = json.text.indexOf('\n', from);
  return json.text.substring(from, end < 0 ? json.text.length : end);
}

final _key = RegExp(r'\s*("(?:[^"\\]|\\.)*"): ');

/// The name of a field, and where its value starts in the text.
(String, int)? _keyAt(Lines json, int i) {
  final m = _key.matchAsPrefix(json.text, json.start(i));
  return m == null ? null : (jsonDecode(m[1]!) as String, m.end);
}

/// The first line of the value that line [i] belongs to: of a long string, or
/// of what a closing bracket ends.
int valueStart(Lines json, int i) {
  while (i > 0 && !json.startsLine(i)) {
    i--;
  }
  if (json[i].trimLeft().startsWith(RegExp(r'[}\]]'))) {
    for (final MapEntry(:key, :value) in json.folds.entries) {
      if (value == i) i = key;
    }
  }
  while (i > 0 && !json.startsLine(i)) {
    i--;
  }
  return i;
}

/// The value that starts at line [i], as it is written, without the
/// indentation around it.
String valueAt(Lines json, int i) {
  final line = _wholeLine(json, i), indent = line.length - line.trimLeft().length;
  final from = _keyAt(json, i)?.$2 ?? json.start(i) + indent;
  final close = json.folds[i];
  final last = close == null ? json.start(i) + line.length : json.start(close) + _wholeLine(json, close).length;
  final value = json.text.substring(from, last).replaceAll('\n${' ' * indent}', '\n');
  return value.endsWith(',') ? value.substring(0, value.length - 1) : value;
}

/// What one wants to paste: a string without its quotes, all else as it is.
String plainValue(String value) => value.startsWith('"') ? jsonDecode(value) as String : value;

final _simple = RegExp(r'^[\p{L}_$][\p{L}\p{N}_$-]*$', unicode: true);

String _stepText(Object step) => step is int
    ? '[$step]'
    : _simple.hasMatch('$step')
    ? '.$step'
    : '[${jsonEncode(step)}]';

String _pathText(Iterable<String> steps) {
  final path = steps.join();
  if (path.isEmpty) return r'$';
  return path.startsWith(r'.$') ? '\$$path' : path.replaceFirst(RegExp(r'^\.'), '');
}

/// The path with these names and places in lists.
String pathOf(List<Object> steps) => _pathText(steps.map(_stepText));

/// The path of the value that starts at line [i].
String pathOfLine(Lines json, int i) {
  final steps = <String>[];
  int indent(int i) {
    final from = json.start(i);
    var at = from;
    while (at < json.text.length && json.text.codeUnitAt(at) == 0x20) {
      at++;
    }
    return at - from;
  }

  var depth = indent(i);
  var before = 0; // values in the same list
  for (var line = i; depth > 0;) {
    var up = line - 1;
    // The brackets that end a value have the same indentation as it.
    for (; up >= 0; up--) {
      if (!json.startsLine(up)) continue;
      final here = indent(up);
      if (here < depth) break;
      if (here == depth && !'}]'.contains(json.text[json.start(up) + here])) {
        before++;
      }
    }
    final name = _keyAt(json, line)?.$1;
    steps.add(_stepText(name ?? before));
    before = 0;
    line = up;
    depth = up < 0 ? 0 : indent(up);
  }
  return _pathText(steps.reversed);
}
