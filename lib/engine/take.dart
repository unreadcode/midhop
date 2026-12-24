import 'dart:convert';

import 'client.dart';
import 'environments.dart';
import 'format.dart';
import 'json_path.dart';

/// A value of the answer that becomes a variable: the one at [path] in the
/// JSON goes by [name] from then on.
class Take {
  const Take(this.name, this.path);
  final String name, path;

  /// Whether it can be kept, and written as a script.
  bool get valid => Environments.isVariable(name) && _steps != null;

  List<Object>? get _steps => JsonPath.parse(path)?.steps;

  // A path can be written in several ways.
  String get _key => jsonEncode([name, _steps ?? path]);

  @override
  bool operator ==(Object other) => other is Take && other._key == _key;

  @override
  int get hashCode => _key.hashCode;

  /// The way that the JetBrains editors write it.
  String get script => 'client.global.set(${quoteJs(name)}, response.body${accessTo(_steps!)});';
}

/// A string for a script, without what would end that or a line of it.
String quoteJs(String text) =>
    jsonEncode(text).replaceAll('%}', r'\u0025}').replaceAll('\u2028', r'\u2028').replaceAll('\u2029', r'\u2029');

final _identifier = RegExp(r'^[A-Za-z_$][\w$]*$');

/// How a script gets from a value to the one that [steps] lead to.
String accessTo(List<Object> steps) => [
  for (final step in steps)
    step is int
        ? '[$step]'
        : _identifier.hasMatch('$step')
        ? '.$step'
        : '[${quoteJs('$step')}]',
].join();

/// A string in a script, as one group.
const jsString = r'''("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')''';
final _set = RegExp('^client\\s*\\.\\s*global\\s*\\.\\s*set\\s*\\(\\s*$jsString\\s*,\\s*response\\.body(.*?)\\s*\\)\$');
final _access = RegExp('\\.([A-Za-z_\$][\\w\$]*)|\\[\\s*(?:(\\d+)|$jsString)\\s*\\]');

String? unquoteJs(String text) {
  final inner = text.substring(1, text.length - 1);
  try {
    return jsonDecode(text[0] == '"' ? text : '"${inner.replaceAll(r"\'", "'").replaceAll('"', r'\"')}"') as String;
  } on FormatException {
    return null;
  }
}

Take? _read(String statement) {
  final m = _set.firstMatch(statement);
  if (m == null) return null;
  final name = unquoteJs(m[1]!), steps = stepsIn(m[2]!);
  if (name == null || steps == null) return null;
  final take = Take(name, pathOf(steps));
  return take.valid ? take : null;
}

/// The opposite of [accessTo], or null if there is anything else in it.
List<Object>? stepsIn(String rest) {
  final steps = <Object>[];
  for (var at = 0; at < rest.length;) {
    final step = _access.matchAsPrefix(rest, at);
    if (step == null) return null;
    final value = step[1] ?? (step[2] == null ? unquoteJs(step[3]!) : int.tryParse(step[2]!));
    if (value == null) return null;
    steps.add(value);
    at = step.end;
  }
  return steps;
}

/// A statement behind one of these does not always run, or is part of it.
final _condition = RegExp(r'^(\}\s*)?(else\s+)?(if|for|while|with)\b.*\)$|\b(else|do)$|[=&|?:,]$', dotAll: true);

/// What a script takes from the answer, and where it says so.
List<(Take, int, int)> takesIn(String script) => statementsIn(script, _read);

/// The statements of a script that [read] knows, and where they are. Scripts
/// are not run: only plain statements count, and none that is within a function
/// or behind a condition.
List<(T, int, int)> statementsIn<T extends Object>(String script, T? Function(String statement) read) {
  final out = <(T, int, int)>[];
  var from = -1, depth = 0, before = '';
  void end(int to, {required bool closed}) {
    if (from < 0) return;
    final text = script.substring(from, to).trimRight();
    if (!_condition.hasMatch(before)) {
      if (read(text) case final found?) out.add((found, from, closed ? to + 1 : from + text.length));
    }
    before = closed ? '' : text;
    from = -1;
  }

  for (var i = 0; i < script.length; i++) {
    final c = script[i];
    if (script.startsWith('//', i)) {
      final line = script.indexOf('\n', i);
      if (depth == 0) end(i, closed: false);
      if (line < 0) return out;
      i = line - 1;
    } else if (script.startsWith('/*', i)) {
      final close = script.indexOf('*/', i + 2);
      if (close < 0) return out;
      i = close + 1;
    } else if (c == '"' || c == "'" || c == '`') {
      if (from < 0) from = i;
      for (i++; i < script.length && script[i] != c && (c == '`' || script[i] != '\n'); i++) {
        if (script[i] == r'\') i++;
      }
    } else if (depth == 0 && c == ';') {
      end(i, closed: true);
      before = '';
    } else if (depth == 0 && c == '\n') {
      end(i, closed: false);
    } else if (c.trim().isNotEmpty) {
      if (from < 0) from = i;
      if ('([{'.contains(c)) depth++;
      if (')]}'.contains(c) && depth > 0) depth--;
    }
  }
  if (depth == 0) end(script.length, closed: false);
  return out;
}

/// The value at [path] in an answer, or null if there is none that could be a
/// variable: a list or an object, or one that would change more than its place
/// in a request. The server chose it, so it must not bring in other variables
/// or further headers.
String? takeFrom(BodyData body, String path) {
  if (body.encoding.isNotEmpty || body.problem.isNotEmpty) return null;
  final json = TextBody(body.bytes).pretty, at = JsonPath.parse(path);
  if (json == null || at?.steps == null) return null;
  return usableValue(at!.select(json)?.$1);
}

/// The same for a value as JSON.
String? usableValue(String? json) {
  if (json == null || json == 'null' || json.startsWith(RegExp(r'[{\[]'))) return null;
  final value = plainValue(json);
  return value.contains('{{') || value.contains(RegExp(r'[\x00-\x1f\x7f]')) ? null : value;
}

/// Waits for the answer to the request [id], and keeps what it is asked for in
/// an environment for the file [source]. Returns those that were not there.
Future<List<Take>> takeAll(
  EngineClient client,
  int id,
  List<Take> takes, {
  required String source,
  required String environment,
  Duration patience = const Duration(minutes: 5),
}) async {
  final waited = Stopwatch()..start();
  for (var pause = 50; !(await client.record(id)).done; pause = pause < 500 ? pause * 2 : 500) {
    if (waited.elapsed > patience) return takes;
    await Future<void>.delayed(Duration(milliseconds: pause));
  }
  final body = await client.body(id, response: true, limit: editLimit);
  final values = {for (final take in takes) take: takeFrom(body, take.path)};
  final found = {for (final MapEntry(:key, :value) in values.entries) key.name: ?value};
  if (found.isNotEmpty) Environments.near(source).put(environment, found);
  return [
    for (final MapEntry(:key, :value) in values.entries)
      if (value == null) key,
  ];
}
