import 'dart:convert';
import 'dart:math';

import 'format.dart';

/// Reads the body of a GraphQL request and writes it as one would by hand: the
/// query, and the variables below it. Returns null if it is something else.
String? readGraphQL(String body) {
  // Nothing that long is written by hand, and most bodies are something else.
  if (body.length > 1000000 || !body.contains('"query"')) return null;
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  return _write(json);
}

/// Reads a GraphQL request that uploads files, by the fields of its form. The
/// variables are null where the files go, so those are named there.
String? readUpload(List<FormPart> form) {
  FormPart? field(String name) => form.where((f) => f.name == name && f.file == null).firstOrNull;
  final body = field('operations')?.value;
  if (body == null || body.length > 1000000 || !body.contains('"query"')) return null;
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  Object? map;
  try {
    map = jsonDecode(field('map')?.value ?? '');
  } on FormatException {
    // The query can be read without it.
  }
  if (map is Map) {
    final files = {
      for (final f in form)
        if (f.file case final file?) f.name: '<$file, ${formatSize(f.size)}>',
    };
    for (final MapEntry(:key, value: paths) in map.entries) {
      if (files[key] case final file? when paths is List) {
        for (final path in paths) {
          if (path is String) _put(json, path.split('.'), file);
        }
      }
    }
  }
  return _write(json);
}

/// Puts [value] where [path] leads, if there is nothing yet.
void _put(Object? json, List<String> path, String value) {
  var at = json;
  for (final (i, step) in path.indexed) {
    final Object? key = at is List ? int.tryParse(step) : step;
    if (at is List ? key is! int || key < 0 || key >= at.length : at is! Map || !at.containsKey(key)) return;
    final next = at is List ? at[key as int] : (at as Map)[key];
    if (i < path.length - 1) {
      at = next;
    } else if (next == null) {
      at is List ? at[key as int] = value : (at as Map)[key] = value;
    }
  }
}

String? _write(Object? json) {
  final out = <String>[];
  for (final call in json is List ? json : [json]) {
    if (call is! Map || call['query'] is! String) return null;
    final query = call['query'] as String;
    if (!_start.hasMatch(query)) return null;
    out.add(formatGraphQL(query));
    if (call['variables'] case final Map<Object?, Object?> variables when variables.isNotEmpty) {
      out.add('# variables\n${const JsonEncoder.withIndent('  ').convert(variables)}');
    }
  }
  return out.isEmpty ? null : out.join('\n\n');
}

final _start = RegExp(r'^(?:[\s,\ufeff]|#.*)*(?:\{|(?:query|mutation|subscription|fragment)\b[^{]*\{)');

// A variable of a file counts as a part of the word it stands in.
const _use = r'\{\{[^{}\n]*\}\}';
final _token = RegExp(
  '#[^\\n]*|\\.\\.\\.|\\\$?(?:[A-Za-z_]\\w*|$_use)(?:\\w+|$_use)*|-?\\d(?:[\\d.eE+-]+|$_use)*|[^\\s\\ufeff]',
);

/// Where the tokens of a query are, and those of JSON, which are the same as
/// far as anybody here cares. Strings may be very long, so none is looked for
/// with an expression. One that does not end is only a quote.
Iterable<(int start, int end)> graphqlTokens(String text) sync* {
  for (var at = 0; at < text.length;) {
    final m = _token.allMatches(text, at).firstOrNull;
    if (m == null) return;
    at = m.end;
    if (text.codeUnitAt(m.start) == 0x22) {
      if (text.startsWith('""', at)) {
        var end = text.indexOf('"""', at + 2);
        while (end > 0 && text.codeUnitAt(end - 1) == 0x5c) {
          end = text.indexOf('"""', end + 3);
        }
        // Without an end it may still be an empty string.
        at = end < 0 ? at + 1 : end + 3;
      } else {
        for (var end = at; end < text.length; end++) {
          final c = text.codeUnitAt(end);
          if (c == 0x0a) break;
          if (c == 0x5c) end++;
          if (c != 0x22) continue;
          at = end + 1;
          break;
        }
      }
    }
    yield (m.start, at);
  }
}

/// Breaks a query that was squeezed into one line into several. One that has
/// lines already stays as its author wrote it. If it is [exact], it means the
/// same to a server.
String formatGraphQL(String query, {bool exact = false}) {
  final text = query.replaceAll('\r\n', '\n').trimRight();
  if (text.startsWith('<')) return text; // the name of a file
  if (text.trimLeft().contains('\n') || text.contains('#')) {
    // Spaces count within a block string, and this may be sent.
    return exact && text.contains('"""') ? text : _outdent(text);
  }
  final out = StringBuffer();
  var depth = 0, round = 0, last = '';
  void line() => out.write('\n${'  ' * depth}');
  final word = RegExp(r'^(?:[$\w"-]|\{\{)');
  for (final (start, end) in graphqlTokens(text)) {
    final token = text.substring(start, end);
    if (round > 0) {
      // Arguments stay in one line.
      if (token == '(' || token == '[' || token == '{') {
        if (last == ',' || last == ':' || last == '=') out.write(' ');
        round++;
      } else if (token == ')' || token == ']' || token == '}') {
        round--;
      } else if (last == ',' ||
          last == ':' ||
          token == '=' ||
          last == '=' ||
          token == '@' ||
          (word.hasMatch(token) && (word.hasMatch(last) || const {')', ']', '}', '!'}.contains(last)))) {
        out.write(' ');
      }
      out.write(token);
    } else {
      switch (token) {
        case ',':
          continue;
        case '(':
          round++;
          out.write(token);
        case '{':
          if (out.isNotEmpty) depth == 0 && last == '}' ? out.write('\n\n') : out.write(' ');
          out.write(token);
          depth++;
        case '}':
          depth = max(0, depth - 1);
          line();
          out.write(token);
        case ':' || '!' || ']':
          out.write(token);
        case '@':
          out.write(' @');
        default:
          if (last == ':' || last == 'on ') {
            out.write(' ');
          } else if (last == '@' || (last == '...' && token != 'on')) {
            // belongs to what is before it
          } else if (last == '...') {
            out.write(' ');
          } else if (depth > 0) {
            line();
          } else if (last == '}') {
            out.write('\n\n');
          } else if (out.isNotEmpty) {
            out.write(' ');
          }
          out.write(token);
      }
    }
    // The type after "... on" stays with it, unlike a field after one called "on".
    last = last == '...' && token == 'on' ? 'on ' : token;
  }
  return '$out';
}

/// Takes away the indentation that all lines share, as in a template of code.
String _outdent(String text) {
  final lines = [for (final line in text.split('\n')) line.trimRight()];
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  int indent(String line) => line.length - line.trimLeft().length;
  // The first one often stands behind the quote.
  final common = lines.skip(1).where((l) => l.isNotEmpty).map(indent).fold(1000, min);
  return [
    for (final (i, line) in lines.indexed) line.substring(min(i == 0 ? indent(line) : common, line.length)),
  ].join('\n');
}

const _keywords = {'query', 'mutation', 'subscription', 'fragment', 'on'};
const _values = {'true', 'false', 'null'};

/// Splits one line of [readGraphQL] for colouring. The names of fields have no
/// part.
List<(CodePart?, String)> graphqlParts(String line) {
  final out = <(CodePart?, String)>[];
  var at = 0;
  for (final (start, end) in graphqlTokens(line)) {
    if (start > at) out.add((null, line.substring(at, start)));
    final token = line.substring(start, end);
    at = end;
    out.add((
      switch (token[0]) {
        '"' => line.startsWith(':', at) ? CodePart.name : CodePart.text,
        '#' => CodePart.mark,
        r'$' when token.length > 1 => CodePart.value,
        _ when _keywords.contains(token) && !line.startsWith(':', at) => CodePart.word,
        _ when _values.contains(token) || RegExp(r'^-?\d').hasMatch(token) => CodePart.value,
        _ when RegExp(r'^\w').hasMatch(token) => null,
        _ => CodePart.mark,
      },
      token,
    ));
  }
  if (at < line.length) out.add((null, line.substring(at)));
  return out;
}
