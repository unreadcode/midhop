import 'dart:convert';
import 'dart:math';

import 'client.dart';
import 'format.dart';
import 'json_path.dart';
import 'models.dart';
import 'take.dart';

/// What a check looks at.
enum CheckOf {
  status([CheckHow.equal, CheckHow.below]),
  header([CheckHow.equal, CheckHow.contains]),
  json([CheckHow.exists, CheckHow.equal, CheckHow.contains]);

  const CheckOf(this.ways);

  /// How it can be compared.
  final List<CheckHow> ways;
}

enum CheckHow { equal, below, contains, exists }

/// Something that has to be so in the answer: its status, the header [at], or
/// the value at the path [at] in the JSON, compared with [value].
class Check {
  const Check.status(this.how, this.value) : of = CheckOf.status, at = '';
  const Check.header(this.at, this.how, this.value) : of = CheckOf.header;
  const Check.json(this.at, this.how, [this.value = '']) : of = CheckOf.json;
  const Check(this.of, this.at, this.how, this.value);

  final CheckOf of;
  final String at;
  final CheckHow how;
  final String value;

  /// Whether what it looks at can be found.
  bool get validPlace => switch (of) {
    CheckOf.status => true,
    CheckOf.header => _token.hasMatch(at),
    CheckOf.json => at.isNotEmpty && _steps != null,
  };

  /// Whether it can be compared, and written as a script.
  bool get valid =>
      validPlace &&
      of.ways.contains(how) &&
      switch (of) {
        CheckOf.status => _status.hasMatch(value),
        CheckOf.header => value.isNotEmpty,
        CheckOf.json => how != CheckHow.contains || value.isNotEmpty,
      };

  static final _token = RegExp(r"^[\w!#$%&'*+.^`|~-]+$"), _status = RegExp(r'^[1-9]\d\d$');

  List<Object>? get _steps => JsonPath.parse(at)?.steps;

  // A path can be written in several ways.
  String get _key => valid ? _condition : '${of.name} ${how.name} ${jsonEncode([at, value])}';

  @override
  bool operator ==(Object other) => other is Check && other._key == _key;

  @override
  int get hashCode => _key.hashCode;

  String get _condition {
    final text = quoteJs(value);
    switch (of) {
      case CheckOf.status:
        return 'response.status ${how == CheckHow.equal ? '===' : '<'} $value';
      case CheckOf.header:
        final header = 'response.headers.valueOf(${quoteJs(at)})';
        // Fails if there is none, because that is null.
        return how == CheckHow.equal ? '$header === $text' : '$header.indexOf($text) >= 0';
      case CheckOf.json:
        final there = 'response.body${accessTo(_steps!)}';
        return switch (how) {
          CheckHow.exists => '$there !== undefined',
          CheckHow.equal => 'String($there) === $text',
          _ => 'String($there).indexOf($text) >= 0',
        };
    }
  }

  /// The way that the JetBrains editors write it. They keep only one test of
  /// each name, so that all of it is in there.
  String get script {
    final what = switch (of) {
      CheckOf.status => 'status',
      CheckOf.header => 'header $at',
      CheckOf.json => pathOf(_steps!),
    };
    final name = switch (how) {
      CheckHow.exists => '$what is there',
      CheckHow.below => '$what is below $value',
      CheckHow.equal => '$what is ${of == CheckOf.status ? value : jsonEncode(value)}',
      CheckHow.contains => '$what contains ${jsonEncode(value)}',
    };
    return 'client.test(${quoteJs(name)}, function() { client.assert($_condition); });';
  }
}

const _access = r'''((?:\.[A-Za-z_$][\w$]*|\[\s*(?:\d+|"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')\s*\])*)''';
final _head = RegExp(
  'client\\s*\\.\\s*test\\s*\\(\\s*$jsString\\s*,\\s*function\\s*\\(\\s*\\)\\s*\\{\\s*client\\s*\\.\\s*assert\\s*\\(\\s*',
);
final _tail = RegExp('\\s*(?:,\\s*$jsString\\s*)?\\)\\s*;?\\s*\\}\\s*\\)\$');
final _ofStatus = RegExp(r'response\.status\s*(===|<)\s*(\d+)');
final _ofHeader = RegExp(
  'response\\.headers\\.valueOf\\(\\s*$jsString\\s*\\)\\s*'
  '(?:===\\s*$jsString|\\.indexOf\\(\\s*$jsString\\s*\\)\\s*>=\\s*0)',
);
final _there = RegExp('response\\.body$_access\\s*!==\\s*undefined');
final _ofValue = RegExp(
  'String\\(\\s*response\\.body$_access\\s*\\)\\s*(?:===\\s*$jsString|\\.indexOf\\(\\s*$jsString\\s*\\)\\s*>=\\s*0)',
);

Check? _read(String statement) {
  final head = _head.matchAsPrefix(statement);
  if (head == null) return null;
  Match? at(RegExp form) => form.matchAsPrefix(statement, head.end);
  Check? found;
  var end = 0;
  if (at(_ofStatus) case final m?) {
    found = Check.status(m[1] == '<' ? CheckHow.below : CheckHow.equal, m[2]!);
    end = m.end;
  } else if (at(_ofHeader) case final m?) {
    final name = unquoteJs(m[1]!), value = unquoteJs(m[2] ?? m[3]!);
    if (name == null || value == null) return null;
    found = Check.header(name, m[2] != null ? CheckHow.equal : CheckHow.contains, value);
    end = m.end;
  } else if (at(_there) case final m?) {
    if (stepsIn(m[1]!) case final steps?) found = Check.json(pathOf(steps), CheckHow.exists);
    end = m.end;
  } else if (at(_ofValue) case final m?) {
    final steps = stepsIn(m[1]!), value = unquoteJs(m[2] ?? m[3]!);
    if (steps == null || value == null) return null;
    found = Check.json(pathOf(steps), m[2] != null ? CheckHow.equal : CheckHow.contains, value);
    end = m.end;
  }
  return found != null && found.valid && _tail.matchAsPrefix(statement, end) != null ? found : null;
}

/// The checks in a script, and where they are.
List<(Check, int, int)> checksIn(String script) => statementsIn(script, _read);

/// Why there is nothing to compare.
enum Lack { missing, notSimple, notText, notJson, cut, unreadable }

/// How a check came out.
class Checked {
  const Checked(this.check, {required this.held, this.found = '', this.lack, this.problem = ''});

  final Check check;
  final bool held;

  /// What was there, not all of it if it is long.
  final String found;
  final Lack? lack;

  /// What the engine says, if the answer is [Lack.unreadable].
  final String problem;
}

/// A text of a server to show in a line: short, and without what could make it
/// look like something else.
String _shown(String text) {
  const most = 200;
  final runes = text.substring(0, min(text.length, 2 * most + 2)).runes;
  final start = String.fromCharCodes(
    runes.take(most),
  ).replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u200e\u200f\u2028-\u202e\u2066-\u2069]'), ' ');
  return runes.length > most ? '$start…' : start;
}

final _number = RegExp(r'^(-?)(0|[1-9]\d*)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$');

/// The digits of a number and its power of ten, the same for 1, 1.0 and 10e-1.
/// Nothing is rounded.
(String, int)? _exact(String text) {
  final m = _number.firstMatch(text), power = int.tryParse(m?[4] ?? '0');
  if (m == null || power == null) return null;
  final digits = '${m[2]}${m[3] ?? ''}';
  var from = 0, to = digits.length;
  while (from < to && digits[from] == '0') {
    from++;
  }
  while (to > from && digits[to - 1] == '0') {
    to--;
  }
  if (from == to) return ('0', 0);
  return ('${m[1]}${digits.substring(from, to)}', power - (m[3]?.length ?? 0) + digits.length - to);
}

Checked _compare(Check check, String found, {bool number = false}) {
  final held = switch (check.how) {
    CheckHow.exists => true,
    CheckHow.below => int.parse(found) < int.parse(check.value),
    CheckHow.contains => found.contains(check.value),
    CheckHow.equal =>
      found == check.value ||
          number &&
              switch ((_exact(found), _exact(check.value))) {
                (final a?, final b?) => a == b,
                _ => false,
              },
  };
  return Checked(check, held: held, found: _shown(found));
}

/// Compares the answer [d], which has to be complete, with what it should be.
Future<List<Checked>> checkAnswer(EngineClient client, Detail d, List<Check> checks) async {
  Lines? json;
  Lack? lack;
  var problem = '';
  if (checks.any((c) => c.of == CheckOf.json)) {
    if (d.response.size == 0) {
      lack = Lack.missing;
    } else if (d.response.truncated.isNotEmpty) {
      lack = Lack.cut;
    } else {
      try {
        final body = await client.body(d.id, response: true, limit: editLimit);
        (json, lack) = _jsonOf(body);
        if (lack == Lack.unreadable) problem = body.problem.isNotEmpty ? body.problem : body.encoding;
      } on EngineError catch (e) {
        (lack, problem) = (Lack.unreadable, e.message);
      }
    }
  }
  return [
    for (final check in checks)
      if (!check.valid)
        Checked(check, held: false, lack: Lack.missing)
      else
        switch (check.of) {
          CheckOf.status =>
            d.status == 0 ? Checked(check, held: false, lack: Lack.missing) : _compare(check, '${d.status}'),
          CheckOf.header => switch (parseHeaders(
            d.responseHeader,
          ).where((h) => h.$1.toLowerCase() == check.at.toLowerCase()).firstOrNull) {
            // The first one, as in the JetBrains editors.
            (_, final value) => _compare(check, value),
            null => Checked(check, held: false, lack: Lack.missing),
          },
          CheckOf.json =>
            json == null ? Checked(check, held: false, lack: lack, problem: problem) : _inJson(check, json),
        },
  ];
}

(Lines?, Lack?) _jsonOf(BodyData body) {
  if (body.encoding.isNotEmpty || body.problem.isNotEmpty) return (null, Lack.unreadable);
  if (body.bytes.length >= editLimit) return (null, Lack.cut);
  if (looksBinary(body.bytes)) return (null, Lack.notText);
  try {
    final text = indentJson(utf8.decode(body.bytes));
    return text == null ? (null, Lack.notJson) : (Lines(text, json: true), null);
  } on FormatException {
    return (null, Lack.notText);
  }
}

Checked _inJson(Check check, Lines json) {
  final value = JsonPath.parse(check.at)!.select(json)?.$1;
  if (value == null) return Checked(check, held: false, lack: Lack.missing);
  if (value.startsWith(RegExp(r'[{\[]'))) {
    return check.how == CheckHow.exists
        ? Checked(check, held: true, found: _shown(value))
        : Checked(check, held: false, found: _shown(value), lack: Lack.notSimple);
  }
  return _compare(check, plainValue(value), number: !value.startsWith('"'));
}
