import 'dart:convert';

import 'format.dart';
import 'graphql.dart';
import 'http_file.dart' show MissingVariables, NotStorable;
import 'request_parts.dart';

/// How the JetBrains editors write a GraphQL request into a .http file: below
/// it is the query, and then the variables as JSON. What goes out is a POST.
const graphqlMethod = 'GRAPHQL';

/// The variables are no JSON object, maybe only because of the values of those
/// [names] that stand in it.
class BadVariables implements Exception {
  const BadVariables([this.names = const []]);
  final List<String> names;
}

final _use = RegExp(r'\{\{[^{}\n]*\}\}');
final _onlyUse = RegExp(r'^\{\{[^{}\n]*\}\}$');

/// The tokens that belong to no block and no brackets, each with the end of the
/// one before it, and whether all blocks were closed. Comments are left out.
bool _outside(String text, bool Function(int before, int start, int end) visit) {
  var depth = 0, before = 0;
  for (final (start, end) in graphqlTokens(text)) {
    final c = text.codeUnitAt(start);
    if (c == 0x23) continue;
    if (depth == 0 && !visit(before, start, end)) return true;
    before = end;
    if (end - start > 1) continue;
    if (c == 0x7b || c == 0x28 || c == 0x5b) depth++;
    if (depth > 0 && (c == 0x7d || c == 0x29 || c == 0x5d)) depth--;
  }
  return depth == 0;
}

final _quoted = RegExp(r'\s*"');
final _object = RegExp(r'\s*(?:\}|\{\{)');
final _gap = RegExp(r'\n[ \t\r]*\n[ \t]*$');

/// The query in the body of a request, and the variables that follow it. No
/// selection begins with a quote, so an object can be told from one. Other
/// variables have an empty line before them, or a block.
(String query, String variables) splitGraphQL(String body) {
  bool apart(int before, int start) => _gap.hasMatch(body.substring(before, start));
  bool object(int start, int end) => end == start + 1 && body.codeUnitAt(start) == 0x7b;
  var at = -1;
  final closed = _outside(body, (before, start, end) {
    if (object(start, end)) {
      if (_quoted.matchAsPrefix(body, end) != null ||
          before > 0 &&
              _object.matchAsPrefix(body, end) != null &&
              (body.codeUnitAt(before - 1) == 0x7d && !body.startsWith('}}', before - 2) || apart(before, start))) {
        at = start;
      }
    } else if (before > 0 &&
        body.startsWith('{{', start) &&
        body.substring(end).trim().isEmpty &&
        _onlyUse.hasMatch(body.substring(start, end)) &&
        apart(before, start)) {
      at = start;
    }
    return at < 0;
  });
  if (at < 0 && !closed) {
    // The query is not finished yet.
    var before = 0;
    for (final (start, end) in graphqlTokens(body)) {
      if (object(start, end) && _quoted.matchAsPrefix(body, end) != null && apart(before, start)) {
        at = start;
        break;
      }
      before = end;
    }
  }
  if (at < 0) return (body.trimRight(), '');
  return (body.substring(0, at).trimRight(), body.substring(at).trim());
}

/// The opposite of [splitGraphQL].
String joinGraphQL(String query, String variables) {
  final q = _lines(query).trimRight(), v = _lines(variables).trim();
  return [q, v].where((s) => s.isNotEmpty).join('\n\n');
}

String _lines(String s) => s.replaceAll('\r\n', '\n');

/// Whether a file would tell them apart in another place.
bool misreadGraphQL(String query, String variables) =>
    splitGraphQL(joinGraphQL(query, variables)) != (_lines(query).trimRight(), _lines(variables).trim());

/// Fails if a file cannot hold them.
void checkGraphQL(String query, String variables) {
  if (!misreadGraphQL(query, variables)) return;
  final v = variables.trim();
  throw v.isEmpty || v.startsWith('{') ? NotStorable() : const BadVariables();
}

/// What a server has to be told if a query has a name, and what to call the
/// request. It is empty if there are several to choose from.
String operationOf(String query) {
  final all = <String>[];
  var next = false;
  _outside(query, (before, start, end) {
    final token = end - start > 100 ? '' : query.substring(start, end);
    if (next && _name.hasMatch(token)) all.last = token;
    final first = before == 0 || query.codeUnitAt(before - 1) == 0x7d;
    next = first && const {'query', 'mutation', 'subscription'}.contains(token);
    if (next || first && token == '{') all.add('');
    return true;
  });
  return all.length == 1 ? all.single : '';
}

final _name = RegExp(r'^[A-Za-z_]\w*$');

/// The body that goes out. Variables stay as they are written, since a number
/// may be longer than one here can be.
String _json(String query, String variables, {String gap = '', String space = ''}) {
  final name = operationOf(query);
  return '{$gap${['"query":$space${jsonEncode(query)}', if (variables.isNotEmpty) '"variables":$space$variables', if (name.isNotEmpty) '"operationName":$space"$name"'].join(',$gap')}${gap.isEmpty ? '' : '\n'}}';
}

/// Puts values into a query or into JSON. Within a string, a quote or the end
/// of a line would end it.
String _fill(String text, String Function(String) fill) {
  final out = StringBuffer();
  var at = 0;
  for (final (start, end) in graphqlTokens(text)) {
    if (end - start < 2 || text.codeUnitAt(start) != 0x22) continue;
    out.write(fill(text.substring(at, start)));
    final string = text.substring(start, end), block = string.startsWith('"""');
    out.write(
      string.replaceAllMapped(_use, (m) {
        final use = m[0]!, value = fill(use);
        if (value == use) return use;
        if (block) return value.replaceAll('"""', r'\"""');
        final json = jsonEncode(value);
        return json.substring(1, json.length - 1);
      }),
    );
    at = end;
  }
  out.write(fill(text.substring(at)));
  return '$out';
}

/// The names that stand outside of strings and comments.
Set<String> _names(String text) => {
  for (final (start, end) in graphqlTokens(text))
    if (text.codeUnitAt(start) != 0x22 && text.codeUnitAt(start) != 0x23)
      for (final m in _use.allMatches(text.substring(start, end))) m[0]!.substring(2, m[0]!.length - 2).trim(),
};

/// The headers and the body as they go out. [fill] puts values into a text, but
/// not into a query that is [literal].
({String headers, String body}) graphqlToSend(
  String headers,
  String query,
  String variables, {
  String Function(String)? fill,
  bool literal = false,
}) {
  fill ??= (s) => s;
  final text = _lines(query).trimRight(),
      q = literal ? text : _fill(text, fill),
      v = _fill(_lines(variables).trim(), fill);
  // Within a string a name may be meant literally, but nowhere else.
  final open = _names(q);
  if (v.isNotEmpty) {
    Object? read;
    try {
      read = jsonDecode(v);
    } on FormatException {
      open.addAll(_names(v));
    }
    if (open.isEmpty && read is! Map) throw BadVariables(_names(variables).toList());
  }
  if (open.isNotEmpty) throw MissingVariables(open.toList());
  final fields = headerPairs(headers);
  return (
    headers: headerOf(fields, 'Content-Type').isEmpty
        ? headerLines([...fields, const Pair('Content-Type', 'application/json')])
        : headers,
    body: _json(q, v),
  );
}

/// The same body to go on with as JSON.
String graphqlAsJson(String query, String variables) =>
    _json(_lines(query).trimRight(), _lines(variables).trim().replaceAll('\n', '\n  '), gap: '\n  ', space: ' ');

// Not in any text that somebody types.
const _mark = '\ue5a7';
final _marked = RegExp('"$_mark(\\d+)$_mark"');

/// The text with a string in place of each word that has a variable in it, so
/// that it can be read as JSON, and what puts them back.
(String, String Function(String))? _asJson(String text) {
  if (text.contains(_mark)) return null;
  final out = StringBuffer(), words = <String>[];
  var at = 0;
  for (final (start, end) in graphqlTokens(text)) {
    final c = text.codeUnitAt(start);
    if (c == 0x22 || c == 0x23 || end - start < 4) continue;
    final word = text.substring(start, end);
    if (!_use.hasMatch(word)) continue;
    out.write('${text.substring(at, start)}"$_mark${words.length}$_mark"');
    words.add(word);
    at = end;
  }
  out.write(text.substring(at));
  return ('$out', (s) => s.replaceAllMapped(_marked, (m) => words[int.parse(m[1]!)]));
}

/// Lays out JSON in which variables may stand for values, or returns null.
String? indentWithNames(String text) {
  if (_asJson(text) case (final json, final back)?) {
    if (indentJson(json) case final laid?) return back(laid);
  }
  return null;
}

/// The query and the variables in a JSON body, or null if it is something else.
/// What a query in a file has no place for is in [left].
({String query, String variables, List<String> left})? graphqlFromJson(String body) {
  if (!body.contains('"query"')) return null;
  final (plain, back) = _asJson(body) ?? ('', (s) => s);
  final text = indentJson(plain);
  if (text == null) return null;
  final json = jsonDecode(text);
  if (json is! Map<String, dynamic>) return null;
  final given = json['query'];
  if (given is! String || given.trim().isEmpty || given.contains(_mark)) return null;
  final query = formatGraphQL(given, exact: true), values = json['variables'];
  final all = values is String && values.startsWith(_mark);
  if (values != null && values is! Map && !all) return null;
  final variables = values is Map && values.isEmpty ? '' : back(_field(text, 'variables', values));
  if (misreadGraphQL(query, variables)) return null;
  final name = json['operationName'];
  return (
    query: query,
    variables: variables,
    left: [
      if (name is String && name.isNotEmpty && name != operationOf(query)) 'operationName',
      for (final MapEntry(:key, :value) in json.entries)
        if (value != null && !const {'query', 'variables', 'operationName'}.contains(key))
          back('"$key"').replaceAll('"', ''),
    ],
  );
}

/// The [value] of a field in what [indentJson] wrote, as it was written.
String _field(String text, String name, Object? value) {
  if (value == null) return '';
  if (value is String) return jsonEncode(value);
  final lines = text.split('\n'), start = '  ${jsonEncode(name)}: ';
  final from = lines.lastIndexWhere((l) => l.startsWith(start));
  if (from < 0) return '';
  final to = lines.indexWhere((l) => l.startsWith('  }'), from + 1);
  return [
    lines[from].substring(start.length),
    for (final l in lines.sublist(from + 1, to)) l.substring(2),
    '}',
  ].join('\n');
}
